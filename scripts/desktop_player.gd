extends CharacterBody3D
## Игрок без шлема: на ПК — мышь + клавиатура, на телефоне — сенсорный HUD (touch_hud.gd).

const Grab := preload("res://scripts/grab.gd")
const ArPhone := preload("res://scripts/ar_phone.gd")
const PhoneVR := preload("res://scripts/phone_vr.gd")
const Tools := preload("res://scripts/tools.gd")
const Weapons := preload("res://scripts/weapons.gd")
const Builder := preload("res://scripts/builder.gd")
const Missions := preload("res://scripts/missions.gd")

const SPEED := 4.5
const SPRINT := 8.0
const JUMP := 4.5
const GRAVITY := 9.8
const MOUSE_SENS := 0.0025
const REACH := 12.0

var sandbox
var camera: Camera3D
var held: RigidBody3D
var hold_dist := 2.0
var hold_rot := Basis()
var tools := Tools.new()
var weapons: Weapons
var _air_speed := 0.0 ## скорость падения перед приземлением
var _air_from := 0.0 ## высота, с которой оторвались от пола
var _air_top := 0.0
var _step_t := 0.6
var fire_held := false ## спуск зажат (ЛКМ / кнопка): автомат стреляет, пока держат
## Предмет группы "props" под прицелом в пределах REACH (читает hud.gd).
var aim_target: RigidBody3D
var _rotating := false

## Сенсорный режим: мышь игнорируется, ввод приходит из touch_hud.gd.
var touch_mode := false
var touch_move := Vector2.ZERO
var gyro_enabled := false
var _want_jump := false

## AR на телефоне (ar_phone.gd): камера на фоне, взгляд по датчикам, ходьба выключена.
## В VR-режиме здесь тот же ArPhone, но без фона камеры — только как источник ориентации.
var ar: ArPhone

## «VR в телефоне» (phone_vr.gd): стереопара для картонной гарнитуры.
## Управление — взгляд-курсор: смотришь на предмет GAZE_TIME — хват; на пустоту — бросок.
signal vr_changed(on: bool)
const GAZE_TIME := 1.2
const GAZE_GRACE := 0.6 ## пауза после действия, чтобы бросок не начинался сразу за хватом
const GAZE_STEADY := 0.17 ## ~10°: насколько можно увести взгляд, не сбрасывая таймер на пустоту
const GAZE_COLOR := Color(1.0, 0.9, 0.3)
var vr: PhoneVR
var _gaze_target: RigidBody3D
var _gaze_t := 0.0
var _gaze_dir := Vector3.FORWARD
var _hl_mesh: MeshInstance3D
var _hl_mat: StandardMaterial3D

## Режим стройки (B): мастерская машин из блоков (builder.gd); B / «В путь» — собрать и сесть.
var builder: Node3D
var my_vehicle: VehicleBody3D ## последняя собранная машина: при новом входе в мастерскую убирается
var _chase := false ## камера сзади машины
var boost_held := false ## сенсорная кнопка «Ускор.» (ПК — Shift)
const CHASE_CAM := Vector3(0, 2.4, 5.5) ## камера за машиной, пока сидим на ядре

## Старый режим «призрака» предметов (place_ghost) остался для совместимости.
const GRID := 0.25
const GHOST_OK := Color(0.2, 1.0, 0.35, 0.4)
const GHOST_BAD := Color(1.0, 0.2, 0.2, 0.4)
## Поездка на сиденье (seat.gd): игрок без коллизии следует за сиденьем.
var riding: RigidBody3D
var _col: CollisionShape3D

## Здоровье (бой с боссом, boss.gd): урон — красная виньетка, 0 — «ПОТРАЧЕНО» и респаун.
signal respawned
const HP_MAX := 100.0
const RESPAWN := Vector3(0, 0.1, 3)
var hp := HP_MAX
var dead := false
var _knock := Vector3.ZERO
var _hurt_layer: CanvasLayer
var _vignette: TextureRect
var _wasted: Label

var build_mode := false
var _ghost: MeshInstance3D
var _ghost_mat: StandardMaterial3D
var _ghost_kind := ""
var _ghost_size := Vector3.ONE ## габариты в локальных осях (для подъёма по нормали)
var _ghost_shape: Shape3D ## слегка уменьшенная форма — касание соседей не считается пересечением
var _ghost_query := PhysicsShapeQueryParameters3D.new()
var _ghost_steps := 0 ## поворот призрака шагами по 90°
var _ghost_valid := false


## Окно потеряло фокус (Alt+Tab, свернули, другое окно сверху), закрывается или игру выключают —
## сразу отпускаем мышь: иначе Windows может оставить курсор запертым в прямоугольнике окна.
## Вернуться — щелчок по окну игры (захват снова включает _unhandled_input).
func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_WM_WINDOW_FOCUS_OUT, NOTIFICATION_WM_CLOSE_REQUEST, \
				NOTIFICATION_APPLICATION_PAUSED, NOTIFICATION_EXIT_TREE:
			fire_held = false
			_rotating = false
			if Input.mouse_mode != Input.MOUSE_MODE_VISIBLE:
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _ready() -> void:
	add_to_group("player")
	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.7
	col.shape = cap
	col.position.y = 0.85
	add_child(col)
	_col = col
	camera = Camera3D.new()
	camera.position.y = 1.6
	camera.fov = 75.0
	add_child(camera)
	camera.add_to_group("camera_shake") # тряска от взрывов (fx.gd); в AR/VR снимается
	camera.current = true
	weapons = Weapons.new()
	weapons.name = "Weapons"
	add_child(weapons)
	weapons.set_view_parent(camera)
	if not touch_mode:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if touch_mode or build_mode: # в мастерской ввод ловит builder.gd
		return
	if vr != null:
		# в VR обычный ввод выключен: тап/клик и выход ловит phone_vr.gd, мышь на ПК — только взгляд
		if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			look(event.relative * MOUSE_SENS)
		return
	if _settings_open():
		# панель настроек открыта: клики мимо неё не захватывают мышь и не хватают предметы
		release()
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if _rotating and held != null and is_instance_valid(held):
			var r: Vector2 = event.relative * MOUSE_SENS
			hold_rot = Basis(Vector3.UP, r.x) * Basis(Vector3.RIGHT, r.y) * hold_rot
		else:
			var s = sandbox.settings
			var k: float = s.get_value("mouse_sensitivity") if s else 1.0
			look(event.relative * MOUSE_SENS * k)
	elif event is InputEventMouseButton and event.pressed:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
			return
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				use_tool()
			MOUSE_BUTTON_RIGHT:
				if is_instance_valid(held):
					throw_held()
				else:
					push()
			MOUSE_BUTTON_MIDDLE:
				if held != null and is_instance_valid(held):
					if Input.is_physical_key_pressed(KEY_SHIFT):
						hold_rot = Basis(Vector3.UP, PI / 4.0) * hold_rot
					else:
						_rotating = true
			MOUSE_BUTTON_WHEEL_UP:
				if build_mode and Input.is_physical_key_pressed(KEY_ALT):
					_ghost_steps = wrapi(_ghost_steps + 1, 0, 4)
				elif is_instance_valid(held):
					hold_dist = minf(hold_dist + 0.25, 8.0)
				else:
					sandbox.cycle_kind(1)
			MOUSE_BUTTON_WHEEL_DOWN:
				if build_mode and Input.is_physical_key_pressed(KEY_ALT):
					_ghost_steps = wrapi(_ghost_steps - 1, 0, 4)
				elif is_instance_valid(held):
					hold_dist = maxf(hold_dist - 0.25, 0.8)
				else:
					sandbox.cycle_kind(-1)
	elif event is InputEventMouseButton and not event.pressed and event.button_index == MOUSE_BUTTON_MIDDLE:
		_rotating = false
	elif event is InputEventMouseButton and not event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		fire_held = false
		release()
	elif event is InputEventKey and event.pressed and not event.echo:
		var code: Key = event.physical_keycode
		if code == KEY_Z and event.ctrl_pressed: # Ctrl+Z — отмена (просто Z — замедление)
			release()
			sandbox.undo()
			return
		if code >= KEY_1 and code <= KEY_9:
			sandbox.select_kind(code - KEY_1)
			return
		match code:
			KEY_E:
				if build_mode:
					place_ghost(not Input.is_physical_key_pressed(KEY_SHIFT))
				else:
					spawn_selected()
			KEY_B:
				toggle_build_mode()
			KEY_Q:
				delete_target()
			KEY_F:
				toggle_freeze()
			KEY_T:
				build_wall()
			KEY_Y:
				build_dominoes()
			KEY_R:
				clear_all()
			KEY_G:
				sandbox.toggle_gravity()
			KEY_Z:
				sandbox.toggle_slowmo()
			KEY_V:
				set_ar_mode(ar == null)
			KEY_K:
				sandbox.save_scene()
			KEY_L:
				release()
				sandbox.load_scene()
			KEY_X:
				cycle_tool()
			KEY_N:
				cycle_weapon()
			KEY_M:
				sandbox.net.toggle_panel()
			KEY_C:
				unjoin_target()
			KEY_P:
				reset_pins()
			KEY_ESCAPE:
				tools.cancel()
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _physics_process(delta: float) -> void:
	if held != null and not is_instance_valid(held):
		held = null # взорвался или удалён прямо в руке
	# в AR и VR-телефоне тряска камеры недопустима (рассинхрон с реальным миром, укачивание)
	var shake_ok := ar == null and vr == null
	if shake_ok != camera.is_in_group("camera_shake"):
		if shake_ok:
			camera.add_to_group("camera_shake")
		else:
			camera.remove_from_group("camera_shake")
			camera.h_offset = 0.0
			camera.v_offset = 0.0
	# прицел нужен только hud.gd (ПК); в сенсорном режиме не тратим луч каждый кадр
	aim_target = null if touch_mode or vr != null else _target_prop()
	if vr != null:
		_update_gaze(delta / Engine.time_scale) # таймер взгляда — в реальном времени
	if build_mode:
		velocity = Vector3.ZERO
		return
	weapons.show_tool(tools.tool)
	if fire_held:
		if not tools.is_weapon() or (not touch_mode and not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)):
			fire_held = false
		elif Weapons.is_auto(tools.tool):
			fire_weapon()
	# пока открыта панель настроек, клавиши (Пробел на кнопке, WASD) не двигают игрока
	var keys := not touch_mode and vr == null and not _settings_open()
	if dead:
		velocity = Vector3.ZERO
		return
	# упал за край пола (он 80×80 м) или улетел на сиденье и спрыгнул — возвращаем на старт
	if global_position.y < -30.0:
		if riding != null:
			stand_up()
		release()
		_knock = Vector3.ZERO
		velocity = Vector3.ZERO
		global_position = RESPAWN
		if sandbox and sandbox.memes:
			sandbox.memes.play("dump") # «случилось неожиданное…»
		return
	if riding != null:
		_ride(keys)
		if is_instance_valid(held):
			var t := Transform3D(camera.global_basis * hold_rot, camera.global_position - camera.global_basis.z * hold_dist)
			_drive_held(t, delta)
		return
	if not is_on_floor():
		if _air_speed <= 0.0 and _air_top <= _air_from:
			_air_from = global_position.y
		_air_top = maxf(_air_top, global_position.y)
		velocity.y -= GRAVITY * delta
		_air_speed = -velocity.y
		# упал за край пола и летит в бездну (пол на высоте 0) — крик
		if global_position.y < -2.0 and velocity.y < -3.0 and sandbox and sandbox.memes:
			sandbox.memes.play("scream")
	elif _air_top > _air_from + 1.0:
		Missions.report(get_tree(), "player_height", _air_top - _air_from)
		_air_top = global_position.y
		_air_from = global_position.y
	if is_on_floor():
		_air_top = global_position.y
		_air_from = global_position.y
	if is_on_floor() and _air_speed > 0.0:
		if _air_speed > 5.0:
			_sfx("land", global_position, clampf(_air_speed / 12.0, 0.3, 1.0)) # приземление
		_air_speed = 0.0
	if not is_on_floor():
		pass
	elif _want_jump or (keys and Input.is_physical_key_pressed(KEY_SPACE)):
		velocity.y = JUMP
	_want_jump = false

	if gyro_enabled and ar == null:
		# Godot отдаёт гироскоп в координатах экрана: y — вверх, x — вправо
		var gy := Input.get_gyroscope()
		look(Vector2(-gy.y, -gy.x) * delta / Engine.time_scale) # гироскоп — в реальном времени

	# в AR телефон не знает, где он в комнате, поэтому ходить нельзя
	var input := touch_move if ar == null else Vector2.ZERO
	if keys and ar == null:
		if Input.is_physical_key_pressed(KEY_W): input.y += 1
		if Input.is_physical_key_pressed(KEY_S): input.y -= 1
		if Input.is_physical_key_pressed(KEY_D): input.x += 1
		if Input.is_physical_key_pressed(KEY_A): input.x -= 1
	var dir := (-global_basis.z * input.y + global_basis.x * input.x).limit_length(1.0)
	var sp := SPRINT if Input.is_physical_key_pressed(KEY_SHIFT) else SPEED
	velocity.x = dir.x * sp + _knock.x
	velocity.z = dir.z * sp + _knock.z
	_knock = _knock.move_toward(Vector3.ZERO, 14.0 * delta)
	move_and_slide()
	# шаги: чем быстрее идём, тем чаще
	if is_on_floor() and riding == null:
		var hs := Vector2(velocity.x, velocity.z).length()
		if hs > 1.0:
			_step_t -= delta * hs
			if _step_t <= 0.0:
				_step_t = 2.2 # метров между шагами
				_sfx("step", global_position, clampf(hs / SPRINT, 0.25, 0.6))
		else:
			_step_t = 0.6

	# игрок расталкивает предметы, в которые упирается
	for i in get_slide_collision_count():
		var c := get_slide_collision(i)
		var b := c.get_collider() as RigidBody3D
		if b and b != held:
			b.apply_central_impulse(-c.get_normal() * 0.3)

	if held:
		if not is_instance_valid(held):
			held = null
			return
		var target := Transform3D(camera.global_basis * hold_rot, camera.global_position - camera.global_basis.z * hold_dist)
		_drive_held(target, delta)


# --- Действия (их зовут и клавиатура, и сенсорный HUD) ---

## amount в радианах: x — поворот влево/вправо, y — вверх/вниз.
func look(amount: Vector2) -> void:
	if ar:
		ar.manual_look(amount)
		return
	rotate_y(-amount.x)
	camera.rotation.x = clampf(camera.rotation.x - amount.y, -1.5, 1.5)


## Урон (зовёт boss.gd). knock — отброс, м/с.
func take_damage(amount: float, knock := Vector3.ZERO) -> void:
	if dead or amount <= 0.0:
		return
	if riding != null:
		stand_up()
	hp = maxf(hp - amount, 0.0)
	_knock = Vector3(knock.x, 0.0, knock.z)
	if knock.y > 0.0:
		velocity.y = knock.y
	_flash_hurt(clampf(amount / 30.0, 0.4, 1.0))
	if hp > 0.0 and hp < 30.0 and sandbox and sandbox.memes:
		sandbox.memes.play("regret") # «Ох, зря я туда полез»
	if hp <= 0.0:
		_die()


func _ensure_hurt_ui() -> void:
	if _hurt_layer:
		return
	_hurt_layer = CanvasLayer.new()
	_hurt_layer.layer = 90
	add_child(_hurt_layer)
	var g := Gradient.new()
	g.set_color(0, Color(0.8, 0, 0, 0.0))
	g.set_color(1, Color(0.8, 0, 0, 0.85))
	g.set_offset(0, 0.45)
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 128
	gt.height = 128
	_vignette = TextureRect.new()
	_vignette.texture = gt
	_vignette.stretch_mode = TextureRect.STRETCH_SCALE
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vignette.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_vignette.modulate.a = 0.0
	_hurt_layer.add_child(_vignette)
	_wasted = Label.new()
	_wasted.text = "ПОТРАЧЕНО"
	_wasted.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_wasted.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_wasted.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_wasted.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wasted.add_theme_font_size_override("font_size", 88)
	_wasted.add_theme_constant_override("outline_size", 16)
	_wasted.add_theme_color_override("font_outline_color", Color.BLACK)
	_wasted.add_theme_color_override("font_color", Color(0.9, 0.1, 0.1))
	_wasted.visible = false
	_hurt_layer.add_child(_wasted)


func _flash_hurt(k: float) -> void:
	_ensure_hurt_ui()
	_vignette.modulate.a = k
	var tw := _vignette.create_tween().set_ignore_time_scale(true)
	tw.tween_property(_vignette, "modulate:a", 0.0, 0.6)


func _die() -> void:
	dead = true
	fire_held = false
	release()
	if sandbox and sandbox.memes:
		sandbox.memes.play("tututu")
	_ensure_hurt_ui()
	_wasted.visible = true
	_vignette.modulate.a = 1.0
	get_tree().create_timer(2.0, true, false, true).timeout.connect(_respawn)


func _respawn() -> void:
	if not is_inside_tree():
		return
	dead = false
	hp = HP_MAX
	_knock = Vector3.ZERO
	velocity = Vector3.ZERO
	global_position = RESPAWN
	if _wasted:
		_wasted.visible = false
		_flash_hurt(0.5)
	respawned.emit()


func jump() -> void:
	_want_jump = true


func grab() -> void:
	var b := _target_prop()
	if b == null or b.is_in_group("boss"): # босса в руки не взять: рывок хвата засчитывался как урон
		return
	var nc := _net_client()
	if nc:
		if nc.id_of(b) == 0:
			return # предмет только у нас (обломок) — хост о нём не знает
		nc.req_body("grab", b)
		held = b
		hold_dist = clampf(camera.global_position.distance_to(b.global_position), 0.8, 8.0)
		hold_rot = camera.global_basis.orthonormalized().inverse() * b.global_basis.orthonormalized()
		return
	b.freeze = false
	held = b
	hold_dist = clampf(camera.global_position.distance_to(b.global_position), 0.8, 8.0)
	hold_rot = camera.global_basis.orthonormalized().inverse() * b.global_basis.orthonormalized()
	b.add_collision_exception_with(self)
	var sfx := get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("grab", b.global_position, 0.6)


## Основное действие: хват или текущий инструмент (сварка, верёвка, мотор).
func use_tool() -> void:
	if tools.tool == Tools.GRAB:
		grab()
	elif tools.is_weapon():
		fire_held = true
		fire_weapon()
	elif _net_client():
		_net_client().req_tool(tools.tool, _ray(), camera.global_position)
		_sfx("tool", camera.global_position - camera.global_basis.z, 0.6)
	else:
		_sfx("tool", camera.global_position - camera.global_basis.z, 0.6)
		sandbox.status_changed.emit(tools.click(_ray(), camera.global_position))


func cycle_tool() -> void:
	release()
	fire_held = false
	sandbox.status_changed.emit(tools.cycle_tool())


## Следующее оружие (ПК: N; телефон: «Оружие» в «Ещё»).
func cycle_weapon() -> void:
	release()
	fire_held = false
	if not tools.is_weapon() and sandbox.memes:
		sandbox.memes.play("fuss") # «Хочешь поскандалить?»
	sandbox.status_changed.emit(tools.cycle_weapon())
	if tools.tool == Tools.SNIPER and sandbox.memes:
		sandbox.memes.play("camper") # «Читы — бан, кемперство — бан»


## Выстрел из выбранного оружия по направлению взгляда (темп стрельбы считает weapons.gd).
func fire_weapon() -> void:
	if dead or not tools.is_weapon():
		return
	var ex: Array[RID] = [get_rid()]
	var kick := weapons.trigger(tools.tool, camera.global_position, -camera.global_basis.z, ex)
	if kick > 0.0 and ar == null and vr == null:
		look(Vector2(randf_range(-0.4, 0.4) * kick, -kick)) # отдача: ствол уводит вверх


## Тянуть предмет в руке к цели: сам (одиночная игра, хост) или через хоста (клиент).
func _drive_held(target: Transform3D, delta: float) -> void:
	var nc := _net_client()
	if nc:
		nc.send_hold(target)
	else:
		Grab.drive(held, target, delta)


## Сеть (net.gd), если мы клиент; иначе null. Клиент не меняет предметы сам, а просит хоста.
func _net_client() -> Node:
	var n = sandbox.get("net") if sandbox else null
	return n if n and n.is_client() else null


func unjoin_target() -> void:
	if _net_client():
		var uh := _ray()
		if not uh.is_empty():
			_net_client().req_body("unjoin", uh["collider"])
		return
	sandbox.status_changed.emit(tools.unjoin_click(_ray()))


func release() -> void:
	if held and _net_client():
		_net_client().req_simple("release")
	elif held and is_instance_valid(held):
		held.remove_collision_exception_with(self)
	held = null
	_rotating = false


func throw_held() -> void:
	if held == null or not is_instance_valid(held):
		held = null
		return
	var b := held
	if _net_client():
		_net_client().req_simple("throw", -camera.global_basis.z * 15.0)
		held = null
		_rotating = false
		return
	release()
	b.linear_velocity = -camera.global_basis.z * 15.0


func push() -> void:
	var hit := _ray()
	if hit.is_empty():
		return
	var b := hit["collider"] as RigidBody3D
	if b and _net_client():
		_net_client().req_body("push", b, -camera.global_basis.z * 8.0, hit["position"])
	elif b and b.has_method("toggle"): # двигатель: толчок включает/выключает
		# пульт: переключается рычаг под лучом (toggle_at), остальным точка не нужна
		sandbox.status_changed.emit(b.toggle_at(hit["position"]) if b.has_method("toggle_at") else b.toggle())
	elif b:
		b.sleeping = false
		b.apply_impulse(-camera.global_basis.z * 8.0, hit["position"] - b.global_position)


## Сесть на сиденье или встать с него (вызывает seat.gd при толчке).
func sit(seat: RigidBody3D) -> String:
	if riding == seat:
		# ПКМ в полёте часто попадает в своё же сиденье — не высаживаем, встать только Пробелом
		return "Вы уже сидите — Пробел или «Прыжок», чтобы встать"
	if riding != null:
		stand_up()
	if is_instance_valid(held) and held == seat:
		release()
	riding = seat
	seat.set("occupied", true)
	_col.disabled = true # иначе конструкция упрётся в «бесконечно тяжёлого» игрока и не взлетит
	velocity = Vector3.ZERO
	return "Сели — Пробел или «Прыжок», чтобы встать"


func stand_up() -> void:
	if riding == null:
		return
	var inherit := Vector3.ZERO
	if is_instance_valid(riding):
		riding.set("occupied", false)
		inherit = riding.linear_velocity
		global_position = riding.global_position + Vector3.UP * 0.6
	if is_instance_valid(riding) and riding.has_method("drive"):
		riding.drive(0.0, 0.0, false)
	riding = null
	_col.disabled = false
	if _chase: # выходим из машины — взгляд снова от глаз, ровно
		_chase = false
		camera.rotation.x = 0.0
	camera.position = Vector3(0, 1.6, 0)
	weapons.visible = true
	velocity = inherit # спрыгнули с летящей ракеты — летим по инерции


## Пока сидим: стоим на сиденье, смотрим свободно, Пробел — встать.
func _ride(keys: bool) -> void:
	if not is_instance_valid(riding) or not riding.is_inside_tree():
		riding = null
		_col.disabled = false
		return
	if _want_jump or (keys and Input.is_physical_key_pressed(KEY_SPACE)):
		_want_jump = false
		stand_up()
		velocity.y += JUMP * 0.5
		return
	# глаза ~1.1 м над сиденьем: тело опускаем на 0.5 м (камера стоит на 1.6 м)
	global_position = riding.call("rider_point") + Vector3.DOWN * 0.5
	if riding.has_method("drive"): # машина из мастерской: WASD / стик рулят, камера — сзади
		var inp := touch_move
		if keys:
			if Input.is_physical_key_pressed(KEY_W): inp.y += 1
			if Input.is_physical_key_pressed(KEY_S): inp.y -= 1
			if Input.is_physical_key_pressed(KEY_D): inp.x += 1
			if Input.is_physical_key_pressed(KEY_A): inp.x -= 1
		riding.drive(inp.x, inp.y, boost_held or (keys and Input.is_physical_key_pressed(KEY_SHIFT)))
		# камера летает вокруг машины: мышь/свайп по вертикали поднимает её, а не задирает в небо
		if not _chase:
			_chase = true
			weapons.visible = false
			camera.rotation.x = -0.3
		camera.position = Vector3(0, CHASE_CAM.y * 0.5, 0) + Basis(Vector3.RIGHT, camera.rotation.x) * Vector3(0, 0, CHASE_CAM.z)
		camera.position.y = maxf(camera.position.y, 0.3)
	velocity = Vector3.ZERO


func spawn_selected() -> void:
	var pos := camera.global_position - camera.global_basis.z * 2.0
	var hit := _ray()
	if not hit.is_empty() and camera.global_position.distance_to(hit["position"]) < 2.0:
		pos = hit["position"] + hit["normal"] * 0.3
	var f := _flat_forward()
	sandbox.spawn(sandbox.current_kind(), pos, Basis(Vector3.UP, atan2(-f.x, -f.z)))


func delete_target() -> void:
	var b: Node3D = held if is_instance_valid(held) else null
	if b == null:
		# не только RigidBody3D: вентилятор, магнит и опора качелей — StaticBody3D в группе "props"
		var hit := _ray()
		var n := (hit["collider"] as Node3D) if not hit.is_empty() else null
		if n and n.is_in_group("props"):
			b = n
	if b and _net_client():
		release()
		_net_client().req_body("delete", b)
	elif b and not b.is_in_group("boss"): # босс не удаляется кнопкой — только победой или «Очистить»
		release()
		if sandbox.memes and (b.has_meta("contraption_part") or str(b.get_meta("contraption", "")) == "ragdoll"):
			sandbox.memes.play("rip")
		_sfx("delete", b.global_position, 0.7)
		sandbox.history.record_removed(sandbox.History.snapshot_of([b]))
		b.remove_from_group("props")
		b.queue_free()


## Короткий звук действия (sfx.gd), если звуки есть.
func _sfx(sound: String, pos: Vector3, volume := 1.0) -> void:
	if sandbox and sandbox.sfx:
		sandbox.sfx.play(sound, pos, volume)


func toggle_freeze() -> void:
	var b := held if is_instance_valid(held) else _target_prop()
	if b and _net_client():
		release()
		_net_client().req_body("freeze", b)
	elif b and not b.is_in_group("boss"): # замороженный босс не получал урона
		_sfx("freeze", b.global_position, 0.7)
		release()
		b.freeze = not b.freeze


func build_wall() -> void:
	sandbox.build_wall(_floor_ahead(2.5), _flat_forward())


func build_dominoes() -> void:
	sandbox.build_dominoes(_floor_ahead(1.5), _flat_forward())


func reset_pins() -> void:
	var ch = sandbox.get("challenges")
	if ch != null and ch.has_method("reset_pins"):
		release()
		ch.reset_pins()


func clear_all() -> void:
	release()
	sandbox.clear_all()


func set_ar_mode(on: bool) -> void:
	if vr != null or on == (ar != null):
		return # в VR ar занят под ориентацию — AR не включаем и не выключаем
	release()
	stand_up() # в AR кнопка прыжка скрыта — с сиденья было бы не встать
	if on:
		ar = ArPhone.new()
		ar.camera = camera
		ar.yaw_offset = rotation.y
		add_child(ar)
		rotation = Vector3.ZERO
		camera.position.y = ar.height
		touch_move = Vector2.ZERO
		if not touch_mode: # на ПК сообщения AR (камера, разрешение) — в строку состояния
			ar.info.connect(func(t: String) -> void: sandbox.status_changed.emit(t))
	else:
		_drop_orientation()
	gyro_enabled = false # в AR взгляд и так по датчикам; после выхода — как было до входа (выкл)
	sandbox.set_ar(on, true)
	sandbox.status_changed.emit("AR: %s" % ("вкл" if on else "выкл"))


## Убирает источник ориентации (AR или VR) и возвращает обычный взгляд.
func _drop_orientation() -> void:
	rotation.y = ar.yaw_offset
	# убираем из дерева сразу: иначе его _process в этом же кадре снова повернёт камеру
	# (с креном телефона), а камера выключится только при удалении
	ar.camera = null
	remove_child(ar)
	ar.queue_free()
	ar = null
	camera.basis = Basis()
	camera.position.y = 1.6


## «VR в телефоне»: стереопара + взгляд по датчикам (ar_phone.gd без фона камеры), ходьбы нет.
func set_vr_mode(on: bool) -> void:
	if on == (vr != null):
		return
	release()
	stand_up()
	if on:
		if ar != null:
			set_ar_mode(false)
		if build_mode:
			toggle_build_mode()
		ar = ArPhone.new()
		ar.use_camera_feed = false
		ar.camera = camera
		ar.yaw_offset = rotation.y
		add_child(ar)
		rotation = Vector3.ZERO
		touch_move = Vector2.ZERO
		vr = PhoneVR.new()
		vr.source = camera
		vr.touch_mode = touch_mode
		# отложенно: выход приходит из ввода/уведомления самого phone_vr
		vr.exit_requested.connect(set_vr_mode.bind(false), CONNECT_DEFERRED)
		add_child(vr)
		if not touch_mode:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	else:
		_set_highlight(null)
		remove_child(vr)
		vr.queue_free()
		vr = null
		_drop_orientation()
	gyro_enabled = false
	_gaze_target = null
	_gaze_t = 0.0
	_gaze_dir = -camera.global_basis.z
	vr_changed.emit(on)
	sandbox.status_changed.emit("VR: %s" % ("вкл" if on else "выкл"))


## Действие VR (тап по экрану или истёкший взгляд-таймер): в руке — бросок, иначе — хват.
func vr_action() -> void:
	if is_instance_valid(held):
		throw_held()
	else:
		grab()
	_gaze_target = null
	_gaze_t = -GAZE_GRACE
	_gaze_dir = -camera.global_basis.z


func _update_gaze(dt: float) -> void:
	var fwd := -camera.global_basis.z
	var holding := is_instance_valid(held)
	var target: RigidBody3D = null
	var valid := false
	if holding:
		# бросок — по взгляду на пустоту (не на другой предмет), удерживаемому примерно в одной точке
		var hit := _ray(true)
		var over_prop := not hit.is_empty() and hit["collider"] is RigidBody3D \
				and (hit["collider"] as RigidBody3D).is_in_group("props")
		valid = not over_prop
		if not valid or fwd.angle_to(_gaze_dir) > GAZE_STEADY:
			_gaze_dir = fwd
			_gaze_t = minf(_gaze_t, 0.0)
	else:
		target = _target_prop()
		valid = target != null
		# хват — только при устойчивом взгляде: поворот головы вдоль длинного предмета
		# (доска, стена) не должен накапливать таймер на одном и том же теле
		if target != _gaze_target or fwd.angle_to(_gaze_dir) > GAZE_STEADY:
			_gaze_target = target
			_gaze_dir = fwd
			_gaze_t = minf(_gaze_t, 0.0)
	if valid:
		_gaze_t += dt
	var progress := clampf(_gaze_t / GAZE_TIME, 0.0, 1.0) if valid else 0.0
	_set_highlight(target, progress)
	vr.set_gaze(progress, valid)
	if valid and _gaze_t >= GAZE_TIME:
		vr_action()


## Подсветка предмета под взглядом (material_overlay поверх меша «Mesh»); ярче по мере таймера.
func _set_highlight(b: RigidBody3D, progress := 0.0) -> void:
	var mi: MeshInstance3D = null
	if b and is_instance_valid(b):
		mi = b.get_node_or_null("Mesh") as MeshInstance3D
	if mi != _hl_mesh:
		if is_instance_valid(_hl_mesh):
			_hl_mesh.material_overlay = null
		_hl_mesh = mi
		if mi:
			if _hl_mat == null:
				_hl_mat = StandardMaterial3D.new()
				_hl_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
				_hl_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				_hl_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			mi.material_overlay = _hl_mat
	if _hl_mat:
		_hl_mat.albedo_color = Color(GAZE_COLOR, 0.15 + 0.35 * progress)


## Высота телефона над полом в AR: стоя ~1.3 м, над столом ~0.4 м.
func change_ar_height(delta_m: float) -> void:
	if ar:
		ar.height = clampf(ar.height + delta_m, 0.1, 2.5)
		camera.position.y = ar.height


# --- Режим стройки ---

func toggle_build_mode(launch := true) -> void:
	if not build_mode:
		if vr != null or ar != null:
			sandbox.status_changed.emit("Мастерская — без AR/VR")
			return
		release()
		stand_up()
		tools.cancel()
		fire_held = false
		# прошлая машина уходит в мастерскую (как разборка): строим на её месте
		var at := Transform3D(Basis(Vector3.UP, atan2(-_flat_forward().x, -_flat_forward().z)), _floor_ahead(4.0))
		if is_instance_valid(my_vehicle) and my_vehicle.is_inside_tree():
			at = Transform3D(Basis(Vector3.UP, my_vehicle.global_rotation.y), Vector3(my_vehicle.global_position.x, 0.0, my_vehicle.global_position.z))
			for it: Variant in my_vehicle.get_meta("items", []): # приваренные предметы — тоже в мастерскую
				if is_instance_valid(it):
					(it as Node).remove_from_group("props")
					(it as Node).queue_free()
			my_vehicle.remove_from_group("props")
			my_vehicle.queue_free()
		my_vehicle = null
		at.origin.y = _ground_y(at.origin)
		build_mode = true
		builder = Builder.new()
		builder.setup(self, sandbox, at, touch_mode)
		sandbox.add_child(builder)
		sandbox.status_changed.emit("Мастерская: строим машину")
		return
	build_mode = false
	var v: VehicleBody3D = builder.launch() if launch and is_instance_valid(builder) else null
	if is_instance_valid(builder):
		builder.save()
		builder.queue_free()
	builder = null
	camera.current = true
	if not touch_mode:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if v:
		my_vehicle = v
		global_position = v.global_position + Vector3.UP
		sit(v)
		sandbox.status_changed.emit("В путь! W/S — газ, A/D — руль, Shift — ускорители, Пробел — выйти")
	else:
		sandbox.status_changed.emit("Мастерская закрыта")


## Высота пола под точкой (луч вниз по миру), иначе 0.
func _ground_y(p: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 3.0, p + Vector3.DOWN * 5.0)
	q.exclude = [get_rid()]
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty() or (hit["collider"] as Node).is_in_group("props"):
		return 0.0
	return (hit["position"] as Vector3).y


## Ставит предмет на место призрака; frozen — заморозить (F по-прежнему размораживает).
func place_ghost(frozen: bool) -> void:
	if _ghost == null or not _ghost.visible or not _ghost_valid:
		return
	if _net_client():
		_net_client().req_spawn(sandbox.current_kind(), _ghost.global_position, _ghost.global_basis, frozen)
		return
	var b: RigidBody3D = sandbox.spawn(sandbox.current_kind(), _ghost.global_position, _ghost.global_basis)
	if b and is_instance_valid(b):
		b.freeze = frozen


func _update_ghost() -> void:
	var kind: String = sandbox.current_kind()
	if kind != _ghost_kind:
		_rebuild_ghost(kind)
	var hit := _ray(true) # не ставим призрак на предмет в руке
	if hit.is_empty():
		_ghost.visible = false
		_ghost_valid = false
		return
	var n: Vector3 = hit["normal"]
	var rot := Basis(Vector3.UP, _ghost_steps * PI * 0.5)
	# половина габарита вдоль нормали (в локальных осях призрака)
	var ln := rot.inverse() * n
	var half := (absf(ln.x) * _ghost_size.x + absf(ln.y) * _ghost_size.y + absf(ln.z) * _ghost_size.z) * 0.5
	var pos: Vector3 = hit["position"] + n * half
	# сетка по X/Z — только по осям, вдоль которых нет нормали (иначе уедет в стену)
	if absf(n.x) < 0.5:
		pos.x = snappedf(pos.x, GRID)
	if absf(n.z) < 0.5:
		pos.z = snappedf(pos.z, GRID)
	var xf := Transform3D(rot, pos)
	_ghost.global_transform = xf
	_ghost.visible = true

	_ghost_query.shape = _ghost_shape
	_ghost_query.transform = xf
	var excl: Array[RID] = [get_rid()]
	var fl = sandbox.get("floor_mesh")
	if fl != null and is_instance_valid(fl) and fl.get_parent() is CollisionObject3D:
		excl.append((fl.get_parent() as CollisionObject3D).get_rid())
	_ghost_query.exclude = excl
	_ghost_valid = get_world_3d().direct_space_state.intersect_shape(_ghost_query, 1).is_empty()
	_ghost_mat.albedo_color = GHOST_OK if _ghost_valid else GHOST_BAD


## Меш и форма призрака — только при смене вида; материал создаётся один раз.
func _rebuild_ghost(kind: String) -> void:
	_ghost_kind = kind
	if _ghost_mat == null:
		_ghost_mat = StandardMaterial3D.new()
		_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_ghost_mat.albedo_color = GHOST_OK
	if _ghost == null:
		_ghost = MeshInstance3D.new()
		_ghost.top_level = true
		_ghost.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ghost.material_override = _ghost_mat
		add_child(_ghost)
	const SHRINK := 0.02
	match kind:
		"ball", "bouncy", "bomb":
			var r := 0.15 if kind == "ball" else 0.12
			var sm := SphereMesh.new()
			sm.radius = r
			sm.height = r * 2.0
			var ss := SphereShape3D.new()
			ss.radius = r - SHRINK
			_ghost.mesh = sm
			_ghost_shape = ss
			_ghost_size = Vector3.ONE * r * 2.0
		"cylinder":
			var cm := CylinderMesh.new()
			cm.top_radius = 0.12
			cm.bottom_radius = 0.12
			cm.height = 0.4
			var cs := CylinderShape3D.new()
			cs.radius = 0.12 - SHRINK
			cs.height = 0.4 - SHRINK * 2.0
			_ghost.mesh = cm
			_ghost_shape = cs
			_ghost_size = Vector3(0.24, 0.4, 0.24)
		_:
			var size := Vector3(0.4, 0.4, 0.4) # конструкции, вентилятор, ломкий ящик, гиря
			match kind:
				"box":
					size = Vector3(0.3, 0.3, 0.3)
				"plank":
					size = Vector3(1.2, 0.05, 0.25)
				"domino":
					size = Vector3(0.22, 0.45, 0.05)
			var bm := BoxMesh.new()
			bm.size = size
			var bs := BoxShape3D.new()
			bs.size = (size - Vector3.ONE * SHRINK * 2.0).max(Vector3.ONE * 0.01)
			_ghost.mesh = bm
			_ghost_shape = bs
			_ghost_size = size


# --- Вспомогательное ---

func _settings_open() -> bool:
	for p in get_tree().get_nodes_in_group("settings_panel"):
		if (p as Control).is_visible_in_tree():
			return true
	return false


func _ray(skip_held := false) -> Dictionary:
	var from := camera.global_position
	var q := PhysicsRayQueryParameters3D.create(from, from - camera.global_basis.z * REACH)
	var excl: Array[RID] = [get_rid()]
	if skip_held and held != null and is_instance_valid(held):
		excl.append(held.get_rid())
	q.exclude = excl
	return get_world_3d().direct_space_state.intersect_ray(q)


func _target_prop() -> RigidBody3D:
	var hit := _ray()
	if hit.is_empty():
		return null
	var b := hit["collider"] as RigidBody3D
	return b if b and b.is_in_group("props") else null


func _flat_forward() -> Vector3:
	var f := -camera.global_basis.z
	var flat := Vector3(f.x, 0, f.z)
	if flat.length_squared() < 1e-6: # в AR телефон смотрит строго вниз/вверх — берём «верх» камеры
		var u := camera.global_basis.y
		flat = Vector3(u.x, 0, u.z) * (1.0 if f.y < 0.0 else -1.0)
		if flat.length_squared() < 1e-6:
			return Vector3.FORWARD
	return flat.normalized()


func _floor_ahead(dist: float) -> Vector3:
	var p := global_position + _flat_forward() * dist
	return Vector3(p.x, global_position.y, p.z)

extends XROrigin3D
## Игрок в VR/AR (шлем на Android через OpenXR): две руки, хват, спавн, движение стиком.
##
## Правая рука: курок — создать предмет, A — следующий предмет, B — стена, стик — поворот,
##              клик стика — замедление.
## Правый стик вверх/вниз — инструмент левой руки (хват/сварка/верёвка/мотор).
## Левая рука:  курок — толкнуть лучом или применить инструмент, grip+курок — снять связи, X — гравитация, Y — очистить, стик — ходьба,
##              клик стика — AR (passthrough), меню — домино.
## Обе: grip — схватить (рядом или лучом издалека).

const Grab := preload("res://scripts/grab.gd")
const XRMenu := preload("res://scripts/xr_menu.gd")
const XRHands := preload("res://scripts/xr_hands.gd")
const Tools := preload("res://scripts/tools.gd")
const Weapons := preload("res://scripts/weapons.gd")

const GRAB_RADIUS := 0.12
const LASER_LENGTH := 6.0
const MOVE_SPEED := 2.0
const SNAP_ANGLE := 0.5236 # 30°
const LASER_IDLE_LENGTH := 0.3 # тусклый короткий луч, когда ни во что не целимся
const HOVER_COLOR := Color(1.0, 0.95, 0.7)
const HOVER_ENERGY := 0.35 # лёгкая подсветка (у tools.gd — 1.5, так их можно отличить)
const IMPACT_DV := 2.0 # м/с за кадр: расхождение скорости удерживаемого тела с ожидаемой = удар
const IMPACT_COOLDOWN := 0.12
## Предмет застрял (приварен к миру/тяжёлому, верёвка натянута, упёрся в стену) и отстаёт от руки
## дальше BREAK_DIST дольше BREAK_TIME — выпускаем, иначе Grab.drive бесконечно воюет с джоинтом.
const BREAK_DIST := 0.6
const BREAK_TIME := 0.25
## Поза модели контроллера относительно aim_pose: рукоять уходит вниз-назад, верх — к «прицелу».
const MODEL_OFFSET := Vector3(0.0, -0.025, 0.045)
const MODEL_TILT_DEG := -40.0

var sandbox
var camera: XRCamera3D
var left: XRController3D
var right: XRController3D
var info: Label3D
var menu: XRMenu
var held := {} # XRController3D -> RigidBody3D
var held_rel := {} # XRController3D -> Transform3D (предмет относительно руки)
var grip_down := {}
var trigger_down := {}
var snap_ready := true
var tool_ready := true
var tools := Tools.new()
var weapons: Weapons
var passthrough := false

## Визуал и состояние рук (ключ — XRController3D)
var _lasers := {} # -> MeshInstance3D
var _dots := {} # -> MeshInstance3D (точка попадания луча)
var _laser_dim := {} # -> StandardMaterial3D
var _laser_bright := {} # -> StandardMaterial3D
var _hits := {} # -> Dictionary: результат луча этого кадра (один raycast на руку)
var _expect_v := {} # -> Vector3: скорость, заданная удерживаемому телу в прошлом кадре
var _impact_cd := {} # -> float
var _hover_mats := {} # StandardMaterial3D -> true: материалы с нашей подсветкой
var _near_q: PhysicsShapeQueryParameters3D # сфера GRAB_RADIUS для _nearest_prop
var _ray_q: PhysicsRayQueryParameters3D # один объект запроса луча на все кадры (без аллокаций)
var _hands: Array[XRController3D] = []
var _want := {} # переиспользуемый набор для _update_hover
var _strain := {} # XRController3D -> float: сколько удерживаемый предмет отстаёт от руки
var hands: XRHands # трекинг рук (щипок); один предмет не держат одновременно рука и контроллер


func _ready() -> void:
	camera = XRCamera3D.new()
	add_child(camera)
	left = _make_hand("left_hand", Color(0.3, 0.6, 1.0))
	right = _make_hand("right_hand", Color(1.0, 0.5, 0.3))
	_hands = [left, right]
	weapons = Weapons.new()
	weapons.name = "Weapons"
	add_child(weapons)
	weapons.set_view_parent(left) # оружие — в левой руке (там же инструменты)

	info = Label3D.new()
	info.pixel_size = 0.0007
	info.font_size = 32
	info.outline_size = 8
	info.position = Vector3(0, 0.16, 0.05)
	info.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	left.add_child(info)
	sandbox.status_changed.connect(func(t: String) -> void: info.text = t.replace(" | ", "\n"))

	menu = XRMenu.new()
	menu.setup(sandbox, left, right, camera, _toggle_passthrough)

	# трекинг рук: щипок = хват, щипок левой в воздухе = создать предмет (без контроллеров)
	hands = XRHands.new()
	add_child(hands)
	hands.setup(sandbox, self)


## Отпустить предмет, если его держит контроллер (его взяла отслеживаемая рука xr_hands).
func release_body(b: Node) -> void:
	for c in held.keys():
		if is_instance_valid(held[c]) and held[c] == b:
			_release(c)


func _make_hand(tracker: String, color: Color) -> XRController3D:
	var c := XRController3D.new()
	c.tracker = tracker
	c.pose = &"aim_pose" # луч и спавн — по направлению «прицела», а не рукояти
	add_child(c)

	_make_controller_model(c, color)

	# луч: меш длиной 1 м, длина задаётся scale.z (материалы создаются один раз)
	var laser := MeshInstance3D.new()
	var lb := BoxMesh.new()
	lb.size = Vector3(0.004, 0.004, 1.0)
	laser.mesh = lb
	laser.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var dim := _unshaded(Color(color, 0.18))
	var bright := _unshaded(Color(color.lightened(0.4), 0.8))
	laser.material_override = dim
	c.add_child(laser)
	_set_laser_length(laser, LASER_IDLE_LENGTH)

	var dot := MeshInstance3D.new()
	var ds := SphereMesh.new()
	ds.radius = 0.008
	ds.height = 0.016
	ds.radial_segments = 8
	ds.rings = 4
	dot.mesh = ds
	dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	dot.material_override = _unshaded(Color(color.lightened(0.6), 0.95))
	dot.visible = false
	c.add_child(dot)

	_lasers[c] = laser
	_dots[c] = dot
	_laser_dim[c] = dim
	_laser_bright[c] = bright

	c.button_pressed.connect(_on_button.bind(c))
	return c


## Низкополигональная модель контроллера: рукоять-капсула, «голова» с кнопками и кольцо трекинга.
## Pose = aim_pose (-Z — направление луча), поэтому модель наклонена вниз и сдвинута назад.
func _make_controller_model(c: XRController3D, color: Color) -> void:
	var pivot := Node3D.new()
	pivot.name = "Model"
	pivot.position = MODEL_OFFSET
	pivot.rotation_degrees = Vector3(MODEL_TILT_DEG, 0.0, 0.0)
	c.add_child(pivot)

	var body_mat := StandardMaterial3D.new()
	body_mat.albedo_color = color
	body_mat.roughness = 0.6
	var dark_mat := StandardMaterial3D.new()
	dark_mat.albedo_color = color.darkened(0.55)
	dark_mat.roughness = 0.8

	# рукоять ~12 см вдоль локальной Y пивота
	var grip := MeshInstance3D.new()
	var cap := CapsuleMesh.new()
	cap.radius = 0.018
	cap.height = 0.12
	cap.radial_segments = 10
	cap.rings = 2
	grip.mesh = cap
	grip.material_override = body_mat
	pivot.add_child(grip)

	# «голова» с кнопками на верхнем конце рукояти
	var head := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.024
	cyl.bottom_radius = 0.02
	cyl.height = 0.014
	cyl.radial_segments = 10
	cyl.rings = 1
	head.mesh = cyl
	head.position = Vector3(0.0, 0.058, 0.0)
	head.material_override = dark_mat
	pivot.add_child(head)

	# кольцо трекинга над рукоятью, наклонено к «прицелу»
	var ring := MeshInstance3D.new()
	var tor := TorusMesh.new()
	tor.inner_radius = 0.034
	tor.outer_radius = 0.042
	tor.rings = 16
	tor.ring_segments = 4
	ring.mesh = tor
	ring.position = Vector3(0.0, 0.062, -0.012)
	ring.rotation_degrees = Vector3(55.0, 0.0, 0.0)
	ring.material_override = dark_mat
	pivot.add_child(ring)


func _unshaded(col: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = col
	return m


func _set_laser_length(laser: MeshInstance3D, length: float) -> void:
	var l := maxf(length, 0.01)
	laser.scale = Vector3(1.0, 1.0, l)
	laser.position = Vector3(0.0, 0.0, -l / 2.0)


func _on_button(button: String, c: XRController3D) -> void:
	var is_right := c == right
	match button:
		"ax_button":
			if is_right:
				sandbox.cycle_kind()
			else:
				sandbox.toggle_gravity()
		"by_button":
			if is_right:
				sandbox.build_wall(_floor_ahead(1.5), _flat_forward())
			else:
				_release(left)
				_release(right)
				sandbox.clear_all()
		"primary_click":
			if is_right:
				sandbox.toggle_slowmo()
			else:
				_toggle_passthrough()
		"menu_button":
			sandbox.build_dominoes(_floor_ahead(1.0), _flat_forward())


func _physics_process(delta: float) -> void:
	weapons.show_tool(tools.tool)
	# один луч на руку за кадр — его используют хват, толчок, инструменты, лазер и подсветка
	_hits[left] = _ray_from(left)
	_hits[right] = _ray_from(right)
	_update_hand(left, delta)
	_update_hand(right, delta)
	_locomotion(delta)
	_update_laser(left)
	_update_laser(right)
	_update_hover()


## Выстрел из оружия в левой руке по направлению контроллера.
func _fire(c: XRController3D) -> void:
	_clear_hover()
	var ex: Array[RID] = []
	for h in held.values():
		if is_instance_valid(h):
			ex.append((h as RigidBody3D).get_rid())
	var kick := weapons.trigger(tools.tool, c.global_position, -c.global_basis.z, ex)
	if kick > 0.0:
		c.trigger_haptic_pulse("haptic", 0.0, clampf(kick * 12.0, 0.3, 1.0), 0.06, 0.0)


func _update_hand(c: XRController3D, delta: float) -> void:
	# grip и курок читаем как аналог — так работает на любых контроллерах
	var g := c.get_float(&"grip")
	if g > 0.7 and not grip_down.get(c, false):
		grip_down[c] = true
		_grab(c)
	elif g < 0.4 and grip_down.get(c, false):
		grip_down[c] = false
		_release(c)

	var t := c.get_float(&"trigger")
	if t > 0.7 and not trigger_down.get(c, false):
		trigger_down[c] = true
		if c == right:
			# пока открыто меню на запястье, курок не спавнит; в занятой руке — тоже:
			# новый предмет появился бы внутри удерживаемого и разбросал бы оба
			if not menu.visible and not held.has(c):
				_spawn_from(c)
		elif grip_down.get(c, false):
			# grip + курок — снять связи. Grip по предмету сначала хватает его, поэтому
			# отсоединяем то, что в руке; с пустой рукой — то, на что смотрит луч
			_clear_hover() # чтобы не путать подсветку инструментов с нашей
			var hb: Variant = held.get(c)
			if is_instance_valid(hb):
				var cut := tools.unjoin(hb)
				info.text = "Связей снято: %d" % cut if cut > 0 else "У предмета нет связей"
			else:
				info.text = tools.unjoin_click(_hit_of(c))
		elif tools.tool == Tools.GRAB:
			_push(c)
		elif tools.is_weapon():
			_fire(c)
		else:
			_clear_hover()
			info.text = tools.click(_hit_of(c), c.global_position)
	elif t < 0.4:
		trigger_down[c] = false
	elif c == left and trigger_down.get(c, false) and Weapons.is_auto(tools.tool) and not grip_down.get(c, false):
		_fire(c) # автомат: огонь, пока курок зажат

	var cd: float = _impact_cd.get(c, 0.0)
	if cd > 0.0:
		_impact_cd[c] = cd - delta

	if held.has(c):
		var hv = held[c] # без типа: предмет мог взорваться/удалиться прямо в руке
		if not is_instance_valid(hv):
			_release(c)
		else:
			var hb := hv as RigidBody3D
			var target: Transform3D = c.global_transform * held_rel[c]
			if hb.global_position.distance_squared_to(target.origin) > BREAK_DIST * BREAK_DIST:
				var s: float = _strain.get(c, 0.0) + delta
				_strain[c] = s
				if s > BREAK_TIME:
					_release(c)
					c.trigger_haptic_pulse("haptic", 0.0, 0.6, 0.1, 0.0)
					return
			elif _strain.has(c):
				_strain.erase(c)
			_check_impact(c, hb)
			Grab.drive(hb, target, delta)
			_expect_v[c] = hb.linear_velocity


## Удар удерживаемого предмета: физика за шаг сильно изменила скорость, которую задал Grab.drive.
func _check_impact(c: XRController3D, b: RigidBody3D) -> void:
	if not _expect_v.has(c):
		return
	var ev: Vector3 = _expect_v[c]
	var dv := (b.linear_velocity - ev).length()
	var cd: float = _impact_cd.get(c, 0.0)
	if dv > IMPACT_DV and cd <= 0.0:
		var amp := clampf((dv - IMPACT_DV) / 8.0 + 0.15, 0.15, 1.0)
		c.trigger_haptic_pulse("haptic", 0.0, amp, 0.04 + amp * 0.04, 0.0)
		_impact_cd[c] = IMPACT_COOLDOWN


func _grab(c: XRController3D) -> void:
	var b := _nearest_prop(c.global_position)
	if b == null:
		b = _hit_prop(_hit_of(c))
	if b == null or not b.is_in_group("props") or b.is_in_group("boss"):
		return
	for other in held.keys():
		if is_instance_valid(held[other]) and held[other] == b:
			_release(other)
	if hands != null:
		hands.release_body(b)
	b.freeze = false
	held[c] = b
	held_rel[c] = c.global_transform.affine_inverse() * b.global_transform
	_expect_v.erase(c)
	c.trigger_haptic_pulse("haptic", 0.0, 0.4, 0.08, 0.0)
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("grab", b.global_position, 0.6)


func _release(c: XRController3D) -> void:
	held.erase(c)
	held_rel.erase(c)
	_expect_v.erase(c)
	_strain.erase(c)


## Результат луча этого кадра (если кадр ещё не считался — пускаем луч сейчас).
func _hit_of(c: XRController3D) -> Dictionary:
	if not _hits.has(c):
		_hits[c] = _ray_from(c)
	var h: Dictionary = _hits[c]
	return h


## Предмет группы "props" из результата луча (или null).
func _hit_prop(hit: Dictionary) -> RigidBody3D:
	if hit.is_empty():
		return null
	var o: Object = hit.get("collider")
	if not is_instance_valid(o):
		return null
	var b := o as RigidBody3D
	return b if b and b.is_in_group("props") else null


# --- Лазер и подсветка ---

func _update_laser(c: XRController3D) -> void:
	var laser: MeshInstance3D = _lasers[c]
	var dot: MeshInstance3D = _dots[c]
	var hit := _hit_of(c)
	var b := _hit_prop(hit)
	var hv = held.get(c) # без типа: удерживаемое тело могло быть удалено
	if b != null and is_instance_valid(hv) and hv == b:
		b = null # луч упирается в собственный предмет в руке — показываем обычный луч
	if b != null:
		var p: Vector3 = hit["position"]
		_set_laser_length(laser, c.global_position.distance_to(p))
		if laser.material_override != _laser_bright[c]: # сеттер шлёт команду в RenderingServer
			laser.material_override = _laser_bright[c]
		dot.visible = true
		dot.global_position = p
	else:
		_set_laser_length(laser, LASER_IDLE_LENGTH)
		if laser.material_override != _laser_dim[c]:
			laser.material_override = _laser_dim[c]
		dot.visible = false


## Предмет под рукой: ближайший в GRAB_RADIUS, иначе по лучу. Для занятой руки — ничего.
func _hover_target(c: XRController3D) -> RigidBody3D:
	if held.has(c):
		return null
	var b := _nearest_prop(c.global_position)
	if b == null:
		b = _hit_prop(_hit_of(c))
	return b


func _update_hover() -> void:
	# без аллокаций в кадре: набор и список рук переиспользуются, .keys() — только когда есть что снять
	var want := _want
	want.clear()
	for c in _hands:
		var m := _mesh_material(_hover_target(c))
		if m != null:
			want[m] = true
	var stale := false
	for m in _hover_mats:
		if not want.has(m):
			stale = true
			break
	if stale:
		for m in _hover_mats.keys():
			if not want.has(m):
				_unhover(m as StandardMaterial3D)
	for m in want.keys():
		if _hover_mats.has(m):
			continue
		var sm := m as StandardMaterial3D
		if sm.emission_enabled:
			continue # уже светится (подсветка tools.gd, бомба и т.п.) — не трогаем
		sm.emission_enabled = true
		sm.emission = HOVER_COLOR
		sm.emission_energy_multiplier = HOVER_ENERGY
		_hover_mats[sm] = true


func _unhover(m: StandardMaterial3D) -> void:
	_hover_mats.erase(m)
	if m == null:
		return
	# снимаем, только если это всё ещё наша подсветка
	if m.emission_enabled and m.emission == HOVER_COLOR and is_equal_approx(m.emission_energy_multiplier, HOVER_ENERGY):
		m.emission_enabled = false


func _clear_hover() -> void:
	for m in _hover_mats.keys():
		_unhover(m as StandardMaterial3D)


func _mesh_material(b: RigidBody3D) -> StandardMaterial3D:
	if b == null:
		return null
	var mi := b.get_node_or_null("Mesh") as MeshInstance3D
	if mi == null:
		return null
	return mi.material_override as StandardMaterial3D


func _nearest_prop(pos: Vector3) -> RigidBody3D:
	# зовётся каждый кадр для подсветки обеих рук — параметры запроса создаём один раз
	if _near_q == null:
		_near_q = PhysicsShapeQueryParameters3D.new()
		var s := SphereShape3D.new()
		s.radius = GRAB_RADIUS
		_near_q.shape = s
	var q := _near_q
	q.transform = Transform3D(Basis(), pos)
	var best: RigidBody3D = null
	var best_d := INF
	for hit in get_world_3d().direct_space_state.intersect_shape(q, 16):
		var b := hit["collider"] as RigidBody3D
		if b and b.is_in_group("props"):
			var d := b.global_position.distance_to(pos)
			if d < best_d:
				best = b
				best_d = d
	return best


func _ray_from(c: XRController3D) -> Dictionary:
	var from := c.global_position
	if _ray_q == null:
		_ray_q = PhysicsRayQueryParameters3D.new()
	_ray_q.from = from
	_ray_q.to = from - c.global_basis.z * LASER_LENGTH
	return get_world_3d().direct_space_state.intersect_ray(_ray_q)


func _push(c: XRController3D) -> void:
	var hit := _hit_of(c)
	if hit.is_empty():
		return
	var o: Object = hit.get("collider")
	if not is_instance_valid(o):
		return
	var b := o as RigidBody3D
	if b and b.has_method("toggle"): # двигатель: толчок включает/выключает
		info.text = b.toggle_at(hit["position"]) if b.has_method("toggle_at") else b.toggle()
		c.trigger_haptic_pulse("haptic", 0.0, 0.3, 0.05, 0.0)
	elif b:
		b.sleeping = false
		b.apply_impulse(-c.global_basis.z * 6.0, hit["position"] - b.global_position)
		c.trigger_haptic_pulse("haptic", 0.0, 0.3, 0.05, 0.0)


func _spawn_from(c: XRController3D) -> void:
	var pos := c.global_position - c.global_basis.z * 0.25
	sandbox.spawn(sandbox.current_kind(), pos, c.global_basis.orthonormalized())
	c.trigger_haptic_pulse("haptic", 0.0, 0.15, 0.04, 0.0)


func _locomotion(delta: float) -> void:
	# ходьба и поворот — в реальном времени: в замедлении delta физики в 4 раза меньше
	var rdelta := delta / maxf(Engine.time_scale, 0.01)
	var mv := left.get_vector2(&"primary")
	if mv.length() > 0.15:
		var fwd := _flat_forward()
		var rgt := fwd.cross(Vector3.UP)
		global_position += (fwd * mv.y + rgt * mv.x) * float(_setting("xr_move_speed", MOVE_SPEED)) * rdelta

	# правый стик вверх/вниз — смена инструмента левой руки, вбок — поворот.
	# Срабатывает только преобладающая ось: по диагонали иначе одновременно и поворот, и смена инструмента.
	var rs := right.get_vector2(&"primary")
	var tool_axis := rs.y
	var turn := rs.x
	var vertical := absf(tool_axis) > absf(turn)
	if vertical and absf(tool_axis) > 0.7 and tool_ready:
		tool_ready = false
		_clear_hover()
		info.text = tools.cycle_tool(1 if tool_axis > 0.0 else -1)
	elif absf(tool_axis) < 0.3:
		tool_ready = true

	if vertical and absf(tool_axis) > 0.5:
		turn = 0.0
	var pivot := camera.global_position
	if bool(_setting("xr_smooth_turn", false)):
		if absf(turn) > 0.2: # плавный поворот ~90°/с
			global_transform = global_transform.translated(-pivot).rotated(Vector3.UP, -turn * 1.6 * rdelta).translated(pivot)
	elif absf(turn) > 0.7 and snap_ready:
		snap_ready = false
		var angle := deg_to_rad(float(_setting("xr_snap_angle_deg", rad_to_deg(SNAP_ANGLE))))
		global_transform = global_transform.translated(-pivot).rotated(Vector3.UP, -signf(turn) * angle).translated(pivot)
	elif absf(turn) < 0.3:
		snap_ready = true


## Значение из settings.gd (или fallback, если модуля нет).
func _setting(key: String, fallback: Variant) -> Variant:
	var s = sandbox.settings if sandbox else null
	return s.get_value(key) if s and s.get_value(key) != null else fallback


func _toggle_passthrough() -> void:
	var xr := XRServer.primary_interface
	if xr == null:
		return
	var want := not passthrough
	var mode := XRInterface.XR_ENV_BLEND_MODE_ALPHA_BLEND if want else XRInterface.XR_ENV_BLEND_MODE_OPAQUE
	if want and not (mode in xr.get_supported_environment_blend_modes()):
		info.text = "AR (passthrough) не поддерживается"
		return
	if xr.set_environment_blend_mode(mode):
		passthrough = want
		get_viewport().transparent_bg = want
		sandbox.set_ar(want)
		# set_ar ставит BG_CLEAR_COLOR — это непрозрачный цвет очистки проекта (серый), и комнату
		# не видно. Нужен свой цвет фона с альфой 0 (выключение вернёт небо через set_ar(false)).
		if want and sandbox.env:
			sandbox.env.background_mode = Environment.BG_COLOR
			sandbox.env.background_color = Color(0, 0, 0, 0)


func _flat_forward() -> Vector3:
	var f := -camera.global_basis.z
	return Vector3(f.x, 0, f.z).normalized()


func _floor_ahead(dist: float) -> Vector3:
	var p := camera.global_position + _flat_forward() * dist
	return Vector3(p.x, global_position.y, p.z)

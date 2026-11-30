extends Node3D
## Трейлер: игра сама показывает себя ~50 секунд — облёт площадки, взрыв стены, домино, стрельба,
## песок, манекены, босс, титры. Своя камера, HUD скрыт, игрок стоит на месте.
##
## Посмотреть:  запустить игру с аргументом  -- --trailer
## Записать видео (нужен обычный запуск с видеокартой, не headless):
##   godot --path . --write-movie trailer.avi --fixed-fps 30 --resolution 1280x720 -- --trailer
## При записи игра сама закрывается в конце. Музыка — MUSIC (если файла нет, трейлер идёт без неё).

const Tools := preload("res://scripts/tools.gd")
const Weapons := preload("res://scripts/weapons.gd")

const MUSIC := "res://music/zurvyy_eternityfx_7_super_slowed.mp3"
const MUSIC_FROM := 20.0 # с какой секунды трека начинать

var main: Node3D
var cam: Camera3D
var _cam_fn := Callable()
var _shot_t := 0.0
var _title: Label
var _sub: Label
var _fade: ColorRect
var _layer: CanvasLayer
var _weapons: Weapons
var _fire_tool := -1
var _music: AudioStreamPlayer
var _hide_t := 0.0
var _cap_tw: Tween


func _ready() -> void:
	main = get_parent() as Node3D
	cam = Camera3D.new()
	cam.fov = 65.0
	add_child(cam)
	cam.make_current()
	_weapons = Weapons.new()
	add_child(_weapons)
	_weapons.set_view_parent(cam)
	_layer = CanvasLayer.new()
	_layer.layer = 100
	add_child(_layer)
	_fade = ColorRect.new()
	_fade.color = Color.BLACK
	_fade.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fade.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(_fade)
	_title = _label(84, 0.62)
	_sub = _label(34, 0.78)
	if ResourceLoader.exists(MUSIC):
		_music = AudioStreamPlayer.new()
		_music.stream = load(MUSIC)
		_music.volume_db = -5.0
		add_child(_music)
	_freeze_player()
	_run.call_deferred()


func _label(size: int, y: float) -> Label:
	var l := Label.new()
	l.set_anchors_preset(Control.PRESET_FULL_RECT)
	l.anchor_top = y - 0.12
	l.anchor_bottom = y + 0.12
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", Color(1, 0.95, 0.8))
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	l.add_theme_constant_override("outline_size", size / 5)
	l.modulate.a = 0.0
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(l)
	return l


## Игрок не участвует: не двигается, не получает ввод, бессмертен; его интерфейс скрыт.
func _freeze_player() -> void:
	var p := get_tree().get_first_node_in_group("player")
	if p:
		p.set_process_unhandled_input(false)
		p.set_process_input(false)
		p.set("hp", 1.0e9)
		p.global_position = Vector3(0, 0.1, 9)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _process(delta: float) -> void:
	var real := delta / maxf(Engine.time_scale, 0.01)
	_shot_t += real
	if _cam_fn.is_valid():
		_cam_fn.call(_shot_t)
	if not cam.current:
		cam.make_current()
	# чужие слои интерфейса (HUD, подсказки обучения, полоса босса, вспышка урона) в кадр не попадают
	_hide_t -= real
	if _hide_t <= 0.0:
		_hide_t = 0.1
		for n in get_tree().root.find_children("*", "CanvasLayer", true, false):
			if n != _layer and (n as CanvasLayer).visible:
				(n as CanvasLayer).visible = false
		if _music != null:
			for b in get_tree().get_nodes_in_group("boss"):
				for c in b.get_children():
					if c is AudioStreamPlayer:
						(c as AudioStreamPlayer).volume_db = -80.0 # в трейлере своя музыка


func _physics_process(_delta: float) -> void:
	_weapons.show_tool(_fire_tool)
	if _fire_tool >= 0:
		_weapons.trigger(_fire_tool, cam.global_position, -cam.global_basis.z)


# --- Вспомогательное для сцен ---

func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout


func _shot(fn: Callable) -> void:
	_shot_t = 0.0
	_cam_fn = fn
	fn.call(0.0)


func _look(from: Vector3, at: Vector3) -> void:
	cam.global_transform = Transform3D(Basis.looking_at(at - from, Vector3.UP), from)


func _caption(title: String, sub := "") -> void:
	_title.text = title
	_sub.text = sub
	if _cap_tw and _cap_tw.is_valid():
		_cap_tw.kill() # иначе незаконченное гашение прошлой надписи погасит и новую
	_cap_tw = create_tween().set_ignore_time_scale(true)
	_cap_tw.tween_property(_title, "modulate:a", 1.0, 0.25)
	_cap_tw.parallel().tween_property(_sub, "modulate:a", 1.0, 0.4)


func _caption_off() -> void:
	if _cap_tw and _cap_tw.is_valid():
		_cap_tw.kill()
	_cap_tw = create_tween().set_ignore_time_scale(true)
	_cap_tw.tween_property(_title, "modulate:a", 0.0, 0.3)
	_cap_tw.parallel().tween_property(_sub, "modulate:a", 0.0, 0.3)


func _fade_to(a: float, sec: float) -> void:
	var tw := create_tween().set_ignore_time_scale(true)
	tw.tween_property(_fade, "color:a", a, sec)
	await tw.finished


func _clear() -> void:
	for p in get_tree().get_nodes_in_group("props"):
		p.remove_from_group("props")
		p.queue_free()
	var fx := get_tree().get_first_node_in_group("fx")
	if fx:
		fx.clear_decals()


func _spawn(kind: String, pos: Vector3, rot := Basis()) -> RigidBody3D:
	return main.spawn(kind, pos, rot, false)


# --- Сценарий ---

func _run() -> void:
	await _wait(0.3)
	if _music and DisplayServer.get_name() != "headless": # без окна аудио-заглушка не освобождает потоки
		_music.play(MUSIC_FROM)

	# 1. Облёт площадки, название
	_shot(func(t: float) -> void:
		var a := 0.6 + t * 0.16
		_look(Vector3(sin(a) * 17.0, 6.5 - t * 0.35, cos(a) * 17.0), Vector3(0, 1.2, -3)))
	_fade_to(0.0, 1.2)
	await _wait(1.0)
	_caption("PHYSICS SANDBOX XR", "песочница с настоящей физикой")
	await _wait(4.0)
	_caption_off()

	# 2. Взрыв стены
	_shot(func(t: float) -> void:
		_look(Vector3(3.6 - t * 0.25, 1.5, 1.2 - t * 0.2), Vector3(0, 0.9, -3)))
	await _wait(0.7)
	for i in 3:
		var b := _spawn("bomb", Vector3(-0.5 + i * 0.5, 0.15, -2.55))
		if b:
			b.set("fuse", 0.9 + i * 0.12)
	_caption("ЛОМАЙ")
	await _wait(0.95)
	Engine.time_scale = 0.3
	await _wait(2.2)
	Engine.time_scale = 1.0
	await _wait(1.4)
	_caption_off()

	# 3. Домино
	_clear()
	await _wait(0.1)
	main.build_dominoes(Vector3(-5.5, 0, 4.5), Vector3(1, 0, -0.25))
	history_clear()
	_shot(func(t: float) -> void:
		# камера идёт вдоль ряда чуть медленнее волны падения и смотрит на его середину
		var x := -4.8 + t * 0.75
		_look(Vector3(x - 0.6, 1.1, 7.2 - t * 0.2), Vector3(x + 0.9, 0.25, 4.3 - (x + 5.5) * 0.25)))
	_caption("СТРОЙ")
	await _wait(0.6)
	var first := _nearest("domino", Vector3(-5.5, 0.2, 4.5))
	if first:
		first.apply_impulse(Vector3(2.2, 0, -0.55), Vector3(0, 0.2, 0))
	await _wait(4.2)
	_caption_off()

	# 4. Стрельба: АК по стеклу и ящикам, базука по стене
	_clear()
	await _wait(0.1)
	for i in 5:
		_spawn("pane", Vector3(-2.4 + i * 1.2, 0.6, -6.0))
		_spawn("bottle", Vector3(-2.0 + i * 1.0, 1.3, -7.2))
		_spawn("crate", Vector3(-2.0 + i * 1.0, 0.5, -7.2))
		_spawn("crate", Vector3(-2.0 + i * 1.0, 0.25, -7.2))
	main.build_wall(Vector3(4.6, 0, -5.2), Vector3(-0.6, 0, 1)) # мишень для базуки — на свободном месте справа
	history_clear()
	_shot(func(t: float) -> void:
		var sweep := clampf((t - 0.6) / 2.6, 0.0, 1.0)
		var aim := Vector3(-2.6 + sweep * 5.2, 0.75 + sin(t * 9.0) * 0.05, -6.5)
		if t > 3.6:
			aim = aim.lerp(Vector3(4.6, 0.8, -5.2), clampf((t - 3.6) / 0.6, 0.0, 1.0))
		_look(Vector3(0.3, 1.55, -0.6), aim))
	_fire_tool = Tools.GRAB # показать модель до выстрелов
	_weapons.show_tool(Tools.AK47)
	_caption("СТРЕЛЯЙ", "пистолет · АК-47 · дробовик · снайперка · базука · гранатомёт")
	await _wait(0.6)
	_fire_tool = Tools.AK47
	await _wait(2.7)
	_fire_tool = Tools.BAZOOKA
	_weapons.show_tool(Tools.BAZOOKA)
	await _wait(1.3)
	_weapons.trigger(Tools.BAZOOKA, cam.global_position, -cam.global_basis.z)
	_fire_tool = -1
	_weapons.show_tool(Tools.BAZOOKA)
	await _wait(0.35)
	Engine.time_scale = 0.35
	await _wait(1.6)
	Engine.time_scale = 1.0
	await _wait(0.8)
	_weapons.show_tool(-1)
	_caption_off()

	# 5. Песок
	_clear()
	await _wait(0.1)
	_spawn("car", Vector3(-3.0, 0.3, -1.0), Basis(Vector3.UP, 1.2))
	_spawn("box", Vector3(-3.6, 0.15, -2.2))
	_spawn("ball", Vector3(-2.4, 0.2, -2.3))
	_shot(func(t: float) -> void:
		_look(Vector3(-1.2 - t * 0.12, 0.7, 0.4), Vector3(-3.0, 0.45, -1.6)))
	_caption("ПЕСОК")
	for i in 7:
		_spawn("sand", Vector3(-3.0 + randf_range(-0.5, 0.5), 1.6, -1.6 + randf_range(-0.5, 0.5)))
		await _wait(0.45)
	await _wait(1.6)
	_caption_off()

	# 6. Манекены, машинки, шарики
	_clear()
	await _wait(0.1)
	_shot(func(t: float) -> void:
		_look(Vector3(5.0 - t * 0.3, 2.2, 5.5), Vector3(0.5, 1.4 - t * 0.1, 0)))
	_caption("30+ ПРЕДМЕТОВ", "манекены · машинки · электричество · вода · ткань")
	for i in 5:
		_spawn("ragdoll", Vector3(-1.5 + i * 0.9, 3.5 + i * 0.5, randf_range(-0.6, 0.6)))
		_spawn("balloon", Vector3(-2.0 + i, 0.6, 1.0))
		_spawn("bouncy", Vector3(-1.0 + i * 0.6, 5.0, randf_range(-1, 1)))
		await _wait(0.25)
	_spawn("car", Vector3(-4.0, 0.3, 0.3), Basis(Vector3.UP, -PI / 2.0))
	_spawn("car", Vector3(4.5, 0.3, -0.4), Basis(Vector3.UP, PI / 2.0))
	_spawn("seesaw", Vector3(0.5, 0.2, 1.8))
	await _wait(4.2)
	_caption_off()

	# 7. Босс
	_clear()
	await _wait(0.1)
	_shot(func(t: float) -> void:
		var a := -0.5 + t * 0.12
		_look(Vector3(sin(a) * 6.5, 1.7 + t * 0.08, -6.0 + cos(a) * 6.5), Vector3(0, 1.3, -6.0)))
	_spawn("ragdoll", Vector3(0, 0.2, -6.0))
	await _wait(0.5)
	_spawn("knight_kit", Vector3(0, 1.5, -6.0))
	await _wait(1.6)
	_caption("БОСС", "рыцарь-манекен: бой под музыку")
	await _wait(5.0)
	_caption_off()

	# 8. Титры
	_shot(func(t: float) -> void:
		var a := 0.2 + t * 0.14
		_look(Vector3(sin(a) * 18.0, 7.5 + t * 0.3, cos(a) * 18.0), Vector3(0, 1.2, -4)))
	_caption("PHYSICS SANDBOX XR", "ПК · VR · AR · телефон · игра по сети")
	await _wait(4.0)
	if _music:
		var tw := create_tween().set_ignore_time_scale(true)
		tw.tween_property(_music, "volume_db", -60.0, 1.4)
	await _fade_to(1.0, 1.4)
	await _wait(0.3)
	if OS.has_feature("movie") or OS.get_cmdline_user_args().has("--trailer-quit"):
		get_tree().quit()
	else:
		get_tree().reload_current_scene() # при обычном просмотре — по кругу


func history_clear() -> void:
	var h = main.get("history")
	if h:
		h.clear()


func _nearest(kind: String, at: Vector3) -> RigidBody3D:
	var best: RigidBody3D
	var best_d := INF
	for n in get_tree().get_nodes_in_group("props"):
		if n is RigidBody3D and str(n.get_meta("kind", "")) == kind:
			var d: float = (n as RigidBody3D).global_position.distance_squared_to(at)
			if d < best_d:
				best_d = d
				best = n
	return best

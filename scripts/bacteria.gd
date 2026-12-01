extends RigidBody3D
## Босс «Бактерия»: высокое (~3 м) тонкое чёрное существо с длинными руками, движется рывками и дёргается.
## Появляется из предмета «Бактерия». Под спокойный трек пользователя — а сама «антиспокойствие»:
## чем она ближе, тем сильнее трек плывёт, хрипит перегрузом и тонет в гуле; свет мигает.
## Пока на неё смотришь — ползёт медленно; отвернулся — бросается. Вблизи — удар когтями,
## на средней дистанции — прыжок-бросок, иногда исчезает и появляется у тебя за спиной.
## Урон — как рыцарю: брошенные/упавшие предметы, взрывы, оружие. Фаза 2 (≤50%) — быстрее, темнее.
## Без meta "kind": не сохраняется. Один босс на сцене (группа "boss").

const Materials := preload("res://scripts/materials.gd")
const Missions := preload("res://scripts/missions.gd")

const MUSIC := "res://music/7weeksAND3days.mp3"
const BOSS_NAME := "БАКТЕРИЯ"
const HP_MAX := 800.0
const MASS := 90.0
const HEIGHT := 3.0
const CREEP := 1.6 ## м/с, пока на неё смотрят
const RUSH := 8.0 ## м/с, когда отвернулся
const ACCEL := 30.0
const SWIPE_RANGE := 2.3
const SWIPE_DMG := 14.0
const LUNGE_MIN := 4.0
const LUNGE_MAX := 9.0
const LUNGE_SPEED := 15.0
const LUNGE_DMG := 22.0
const GLITCH_EVERY := Vector2(8.0, 14.0)
const GLITCH_DIST := 7.0 ## м за спиной игрока
const HIT_IMPULSE_MIN := 15.0
const HIT_SPEED_MIN := 2.5
const KICK_DV := 3.5
const FEAR_NEAR := 3.0 ## м — трек «сломан» полностью
const FEAR_FAR := 16.0 ## м — трек спокойный
const BUS := &"BacteriaMusic"
const BAR_W := 520.0

var hp := HP_MAX
var phase := 1
var _state := "intro"
var _t := 0.0
var _cd := 2.0
var _glitch_cd := 10.0
var _want := Vector3.ZERO
var _yaw_target := 0.0
var _last_vel := Vector3.ZERO
var _no_kick := 0.0 ## с — после телепорта скачок скорости не урон
var _hit_cd := {}
var _hit_done := false
var _lunge_dir := Vector3.ZERO
var _anim := 0.0
var _twitch_t := 0.0
var _fear := 0.0
var _survive := 0.0 ## с рядом с ней, ещё не отправленные в задания
var _main: Node
var _fx: Node
var _sfx: Node

var _rig: Node3D
var _joints := {} ## имя -> Node3D (шарнир)
var _rest := {} ## имя -> Basis покоя
var _twitch := {} ## имя -> Basis случайного дёрга
var _mat: StandardMaterial3D
var _eye_mat: StandardMaterial3D

var _music: AudioStreamPlayer
var _drone: AudioStreamPlayer
var _screech: AudioStreamPlayer3D
var _bus_idx := -1
var _dist_fx: AudioEffectDistortion
var _lp_fx: AudioEffectLowPassFilter

var _sun_energy := -1.0
var _amb_energy := -1.0
var _flicker := 0.0

var _ui: CanvasLayer
var _bar: ColorRect
var _bar_lag: ColorRect
var _php_bar: ColorRect
var _php_label: Label
var _big: Label
var _hint: Label

static var _screech_wav: AudioStreamWAV
static var _drone_wav: AudioStreamWAV
static var _static_wav: AudioStreamWAV


func _init() -> void:
	add_to_group("props")
	add_to_group("boss")
	name = "Bacteria"
	mass = MASS
	physics_material_override = Materials.physics(Materials.RUBBER)
	axis_lock_angular_x = true
	axis_lock_angular_z = true
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 8
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.1
	can_sleep = false
	var col := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.35
	cap.height = HEIGHT
	col.shape = cap
	col.position.y = HEIGHT * 0.5
	add_child(col)
	_build_visual()
	_build_sounds()


func _ready() -> void:
	_main = get_tree().current_scene
	_fx = get_tree().get_first_node_in_group("fx")
	_sfx = get_tree().get_first_node_in_group("sfx")
	var p = get_tree().get_first_node_in_group("player")
	if p and "hp" in p and "dead" in p and not p.dead:
		p.hp = p.HP_MAX if "HP_MAX" in p else 100.0
	if p and p.has_signal("respawned"):
		p.respawned.connect(_on_player_respawned)
	_face(_target_pos(), true)
	_remember_lights()
	_build_ui()
	_start_audio()
	_intro()


func _exit_tree() -> void:
	_restore_lights()
	_remove_bus()


# --- Внешний вид: «палочный» скелет из тонких капсул на шарнирах ---

func _build_visual() -> void:
	_mat = StandardMaterial3D.new()
	_mat.albedo_color = Color(0.015, 0.015, 0.018)
	_mat.roughness = 1.0
	_mat.rim_enabled = true # контур на свету — силуэт читается даже на тёмном
	_mat.rim = 0.6
	_mat.rim_tint = 0.2
	_eye_mat = StandardMaterial3D.new()
	_eye_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_eye_mat.albedo_color = Color(0.95, 0.95, 0.9)
	_rig = Node3D.new()
	_rig.name = "Rig"
	add_child(_rig)
	var hips := _joint("hips", _rig, Vector3(0, 1.45, 0))
	_limb(hips, Vector3(0, 0.5, 0), 0.09, 1.0) # туловище — вверх
	var chest := _joint("chest", hips, Vector3(0, 0.95, 0))
	_limb(chest, Vector3(0, 0.3, 0), 0.07, 0.25) # шея
	var head := _joint("head", chest, Vector3(0, 0.35, 0.03))
	var hm := _mesh_sphere(head, Vector3(0, 0.12, 0), Vector3(0.11, 0.17, 0.12))
	hm.rotation.x = -0.2
	for sx in [-0.04, 0.045]: # две тусклые точки — единственное, что «светится»
		var e := MeshInstance3D.new()
		var sm := SphereMesh.new()
		sm.radius = 0.012
		sm.height = 0.024
		sm.radial_segments = 6
		sm.rings = 3
		e.mesh = sm
		e.material_override = _eye_mat
		e.position = Vector3(sx, 0.15, -0.11)
		head.add_child(e)
	for side in [-1.0, 1.0]:
		var s := "l" if side < 0 else "r"
		# руки: очень длинные, почти до земли, с тремя длинными пальцами
		var sh := _joint("shoulder_" + s, chest, Vector3(0.2 * side, 0.22, 0))
		_limb(sh, Vector3(0, -0.6, 0), 0.04, 0.95)
		var el := _joint("elbow_" + s, sh, Vector3(0, -0.95, 0))
		_limb(el, Vector3(0, -0.5, 0), 0.035, 0.9)
		var wr := _joint("wrist_" + s, el, Vector3(0, -0.9, 0))
		for f in 3:
			var fj := _joint("finger_%s%d" % [s, f], wr, Vector3((f - 1) * 0.03, 0, 0))
			fj.rotation = Vector3(0.15 * (f - 1), 0, 0.25 * (f - 1))
			_limb(fj, Vector3(0, -0.14, 0), 0.012, 0.28)
		# ноги: длинные, тонкие, колени наружу
		var hp_j := _joint("hip_" + s, hips, Vector3(0.12 * side, 0, 0))
		_limb(hp_j, Vector3(0, -0.36, 0), 0.05, 0.75)
		var kn := _joint("knee_" + s, hp_j, Vector3(0, -0.72, 0))
		_limb(kn, Vector3(0, -0.36, 0), 0.04, 0.72)
	for k in _joints:
		_rest[k] = (_joints[k] as Node3D).basis
		_twitch[k] = Basis()


func _joint(n: String, parent: Node3D, pos: Vector3) -> Node3D:
	var j := Node3D.new()
	j.name = n
	j.position = pos
	parent.add_child(j)
	_joints[n] = j
	return j


func _limb(parent: Node3D, center: Vector3, r: float, length: float) -> void:
	var mi := MeshInstance3D.new()
	var cm := CapsuleMesh.new()
	cm.radius = r
	cm.height = maxf(length, r * 2.0)
	cm.radial_segments = 8
	cm.rings = 2
	mi.mesh = cm
	mi.material_override = _mat
	mi.position = center
	mi.layers = Materials.PROP_LAYERS
	parent.add_child(mi)


func _mesh_sphere(parent: Node3D, pos: Vector3, size: Vector3) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.5
	sm.height = 1.0
	sm.radial_segments = 12
	sm.rings = 6
	mi.mesh = sm
	mi.material_override = _mat
	mi.position = pos
	mi.scale = size * 2.0
	mi.layers = Materials.PROP_LAYERS
	parent.add_child(mi)
	return mi


## Поза: name -> поворот (Эйлер, рад) относительно покоя + случайный дёрг (глитч).
func _pose(p: Dictionary) -> void:
	for k in _joints:
		var e: Vector3 = p.get(k, Vector3.ZERO)
		(_joints[k] as Node3D).basis = _rest[k] * Basis.from_euler(e) * (_twitch[k] as Basis)


func _animate(delta: float) -> void:
	var speed := Vector2(linear_velocity.x, linear_velocity.z).length()
	_anim += delta * (1.5 + speed * 1.6)
	var s := sin(_anim)
	var c := cos(_anim)
	# дёрганье: каждые 0.05–0.25 с несколько суставов резко меняют угол (сильнее вблизи и во 2-й фазе)
	_twitch_t -= delta
	if _twitch_t <= 0.0:
		_twitch_t = randf_range(0.05, 0.25) / (1.0 + _fear + (0.5 if phase == 2 else 0.0))
		var amp := 0.15 + 0.5 * _fear + (0.3 if phase == 2 else 0.0)
		for k in _joints:
			_twitch[k] = Basis.from_euler(Vector3(randf_range(-amp, amp), randf_range(-amp, amp), randf_range(-amp, amp)) * 0.5) \
					if randf() < 0.35 else Basis()
	var crouch := 0.0
	var arm_fwd := 0.0
	match _state:
		"windup":
			crouch = 0.6
			arm_fwd = -1.2
		"lunge":
			crouch = 0.3
			arm_fwd = -1.6
		"swipe":
			arm_fwd = -2.2 * clampf(_t / 0.35, 0.0, 1.0)
		"dead":
			crouch = 0.4
	var hunch := 0.35 + (0.35 if phase == 2 else 0.0) + crouch * 0.5 # горбится вперёд
	var stride := clampf(speed / RUSH, 0.0, 1.0)
	_pose({
		"hips": Vector3(0, 0, 0),
		"chest": Vector3(-hunch, 0, 0),
		"head": Vector3(hunch * 0.6 + 0.3 * sin(_anim * 0.37), 0.4 * sin(_anim * 0.21), 0.35 * sin(_anim * 0.29)),
		"shoulder_l": Vector3(arm_fwd + s * 0.5 * stride, 0, -0.15),
		"shoulder_r": Vector3(arm_fwd - s * 0.5 * stride, 0, 0.15),
		"elbow_l": Vector3(-0.3 - 0.3 * stride, 0, 0),
		"elbow_r": Vector3(-0.3 - 0.3 * stride, 0, 0),
		"hip_l": Vector3(-s * 0.7 * stride - crouch, 0, 0.12),
		"hip_r": Vector3(s * 0.7 * stride - crouch, 0, -0.12),
		"knee_l": Vector3(maxf(c, 0.0) * 1.0 * stride + crouch * 1.6, 0, 0),
		"knee_r": Vector3(maxf(-c, 0.0) * 1.0 * stride + crouch * 1.6, 0, 0),
	})
	# ноги короче на присед: опускаем скелет, чтобы ступни оставались у пола
	_rig.position.y = -crouch * 0.45 - (0.12 if phase == 2 else 0.0)


# --- Звук: трек пользователя на своей шине (перегруз + фильтр), гул, визг, статика ---

func _build_sounds() -> void:
	if _screech_wav:
		return
	_screech_wav = _wav(_gen_screech(1.1))
	_drone_wav = _wav(_gen_drone(2.0), true)
	_static_wav = _wav(_gen_static(0.5))


static func _wav(a: PackedFloat32Array, loop := false) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(a.size() * 2)
	for i in a.size():
		data.encode_s16(i * 2, int(clampf(a[i], -1.0, 1.0) * 30000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = 22050
	w.data = data
	if loop:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_end = a.size()
	return w


## Визг: несколько расстроенных высоких тонов с дрожащим FM + шипящий шум, нарастание и обрыв.
static func _gen_screech(sec: float) -> PackedFloat32Array:
	var n := int(sec * 22050)
	var a := PackedFloat32Array()
	a.resize(n)
	var ph := [0.0, 0.0, 0.0]
	var fr := [1310.0, 1777.0, 2410.0]
	var lp := 0.0
	for i in n:
		var t := float(i) / n
		var env := minf(t * 8.0, 1.0) * (1.0 - t * t)
		var v := 0.0
		for k in 3:
			var wob: float = 1.0 + 0.04 * sin(TAU * (23.0 + k * 7.0) * i / 22050.0) + 0.1 * t
			ph[k] = fmod(ph[k] + fr[k] * wob / 22050.0, 1.0)
			v += (absf(ph[k] * 2.0 - 1.0) * 2.0 - 1.0) * 0.25
		var nz := randf() * 2.0 - 1.0
		lp += (nz - lp) * 0.4
		a[i] = (v + (nz - lp) * 0.5) * env
	return a


## Гул «неправильной» лампы: 50 Гц + гармоники, биения, низкий шум. Петля.
static func _gen_drone(sec: float) -> PackedFloat32Array:
	var n := int(sec * 22050)
	var a := PackedFloat32Array()
	a.resize(n)
	var lp := 0.0
	for i in n:
		var t := float(i) / 22050.0
		var v := sin(TAU * 50.0 * t) * 0.35 + sin(TAU * 100.0 * t) * 0.25 + sin(TAU * 151.0 * t) * 0.15 \
				+ sin(TAU * 49.0 * t) * 0.2
		lp += (randf() * 2.0 - 1.0 - lp) * 0.05
		a[i] = (v * (0.7 + 0.3 * sin(TAU * 0.5 * t)) + lp * 0.8) * 0.6
	return a


## Статика «глитча»: рваный белый шум кусками.
static func _gen_static(sec: float) -> PackedFloat32Array:
	var n := int(sec * 22050)
	var a := PackedFloat32Array()
	a.resize(n)
	var gate := 1.0
	for i in n:
		if i % 600 == 0:
			gate = 1.0 if randf() < 0.65 else 0.0
		a[i] = (randf() * 2.0 - 1.0) * 0.7 * gate * (1.0 - float(i) / n)
	return a


func _start_audio() -> void:
	var headless := DisplayServer.get_name() == "headless"
	_make_bus()
	_music = AudioStreamPlayer.new()
	if ResourceLoader.exists(MUSIC):
		_music.stream = load(MUSIC) as AudioStream
		if _music.stream is AudioStreamMP3:
			(_music.stream as AudioStreamMP3).loop = true
	_music.volume_db = -4.0
	if _bus_idx >= 0:
		_music.bus = BUS
	add_child(_music)
	_drone = AudioStreamPlayer.new()
	_drone.stream = _drone_wav
	_drone.volume_db = -60.0
	add_child(_drone)
	_screech = AudioStreamPlayer3D.new()
	_screech.unit_size = 6.0
	_screech.max_distance = 60.0
	_screech.position = Vector3(0, 2.6, 0)
	add_child(_screech)
	if not headless:
		if _music.stream:
			_music.play()
		_drone.play()


func _make_bus() -> void:
	if AudioServer.get_bus_index(BUS) >= 0:
		_bus_idx = AudioServer.get_bus_index(BUS)
		return
	_bus_idx = AudioServer.bus_count
	AudioServer.add_bus(_bus_idx)
	AudioServer.set_bus_name(_bus_idx, BUS)
	AudioServer.set_bus_send(_bus_idx, &"Master")
	_dist_fx = AudioEffectDistortion.new()
	_dist_fx.mode = AudioEffectDistortion.MODE_OVERDRIVE
	_dist_fx.drive = 0.0
	_dist_fx.post_gain = 0.0
	AudioServer.add_bus_effect(_bus_idx, _dist_fx)
	_lp_fx = AudioEffectLowPassFilter.new()
	_lp_fx.cutoff_hz = 20000.0
	AudioServer.add_bus_effect(_bus_idx, _lp_fx)


func _remove_bus() -> void:
	var i := AudioServer.get_bus_index(BUS)
	if i >= 0:
		AudioServer.remove_bus(i)
	_bus_idx = -1


## Страх 0..1: близость (и 2-я фаза) ломает трек — плывёт высота, перегруз, глухой фильтр, гул.
func _update_fear(delta: float) -> void:
	var d := global_position.distance_to(_target_pos())
	var want := clampf((FEAR_FAR - d) / (FEAR_FAR - FEAR_NEAR), 0.0, 1.0)
	if phase == 2:
		want = minf(want + 0.25, 1.0)
	if _state == "dead":
		want = 0.0
	_fear = move_toward(_fear, want, delta * 0.8)
	if _music:
		var wobble := sin(Time.get_ticks_msec() * 0.0021) * 0.05 + sin(Time.get_ticks_msec() * 0.0137) * 0.02
		_music.pitch_scale = maxf(1.0 - 0.28 * _fear + wobble * _fear, 0.5)
	if _dist_fx:
		_dist_fx.drive = 0.75 * _fear
		_dist_fx.post_gain = -6.0 * _fear
	if _lp_fx:
		_lp_fx.cutoff_hz = lerpf(20000.0, 900.0, _fear * 0.85)
	if _drone:
		_drone.volume_db = linear_to_db(maxf(_fear * 0.7, 0.0005))


func _screech_now(vol_db := 0.0) -> void:
	if _screech and DisplayServer.get_name() != "headless":
		_screech.stream = _screech_wav
		_screech.volume_db = vol_db
		_screech.pitch_scale = randf_range(0.85, 1.15)
		_screech.play()


func _static_now() -> void:
	if _screech and DisplayServer.get_name() != "headless":
		_screech.stream = _static_wav
		_screech.volume_db = -2.0
		_screech.pitch_scale = 1.0
		_screech.play()


# --- Свет: мигает при приближении и при «глитче» ---

func _remember_lights() -> void:
	if _main and "sun" in _main and _main.sun:
		_sun_energy = _main.sun.light_energy
	if _main and "env" in _main and _main.env:
		_amb_energy = _main.env.ambient_light_energy


func _restore_lights() -> void:
	if _sun_energy >= 0.0 and _main and is_instance_valid(_main.sun):
		_main.sun.light_energy = _sun_energy
	if _amb_energy >= 0.0 and _main and _main.env:
		_main.env.ambient_light_energy = _amb_energy


func _update_lights(delta: float) -> void:
	if _sun_energy < 0.0 or not is_instance_valid(_main.sun):
		return
	_flicker = maxf(_flicker - delta, 0.0)
	var base := _sun_energy * (0.55 if phase == 2 else 0.8) # стало темнее, как только она пришла
	var e := base
	if _flicker > 0.0 or randf() < _fear * 0.08:
		e = base * (0.05 if randf() < 0.5 else 1.1)
	_main.sun.light_energy = e
	if _amb_energy >= 0.0:
		_main.env.ambient_light_energy = _amb_energy * (e / maxf(_sun_energy, 0.01))


# --- UI ---

func _build_ui() -> void:
	_ui = CanvasLayer.new()
	_ui.layer = 40
	add_child(_ui)
	var top := Control.new()
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.set_anchors_preset(Control.PRESET_CENTER_TOP)
	top.offset_left = -BAR_W * 0.5
	top.offset_right = BAR_W * 0.5
	top.offset_top = 16.0
	top.offset_bottom = 90.0
	_ui.add_child(top)
	var title := _label(BOSS_NAME, 26, top)
	title.size = Vector2(BAR_W, 34)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_rect(Color(0, 0, 0, 0.6), Vector2(-3, 37), Vector2(BAR_W + 6, 24), top)
	_bar_lag = _rect(Color(1, 1, 1, 0.9), Vector2(0, 40), Vector2(BAR_W, 18), top)
	_bar = _rect(Color(0.75, 0.7, 0.2), Vector2(0, 40), Vector2(BAR_W, 18), top)
	_hint = _label("Не отводи от неё взгляд", 17, top)
	_hint.position = Vector2(0, 64)
	_hint.size = Vector2(BAR_W, 22)
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var bl := Control.new()
	bl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bl.set_anchors_preset(Control.PRESET_CENTER_BOTTOM) # по центру: слева внизу — подписи HUD
	bl.offset_left = -120.0
	bl.offset_right = 140.0
	bl.offset_top = -110.0
	bl.offset_bottom = -50.0
	_ui.add_child(bl)
	_php_label = _label("HP 100", 20, bl)
	_rect(Color(0, 0, 0, 0.6), Vector2(-2, 28), Vector2(244, 18), bl)
	_php_bar = _rect(Color(0.25, 0.9, 0.35), Vector2(0, 30), Vector2(240, 14), bl)
	_big = Label.new()
	_big.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_big.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_big.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_big.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_big.add_theme_font_size_override("font_size", 64)
	_big.add_theme_constant_override("outline_size", 14)
	_big.add_theme_color_override("font_outline_color", Color.BLACK)
	_big.modulate.a = 0.0
	_ui.add_child(_big)


func _label(text: String, size: int, parent: Control) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_constant_override("outline_size", 8)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	parent.add_child(l)
	return l


func _rect(c: Color, pos: Vector2, size: Vector2, parent: Control) -> ColorRect:
	var r := ColorRect.new()
	r.color = c
	r.position = pos
	r.size = size
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(r)
	return r


func _big_text(text: String, color: Color, hold: float) -> void:
	if _big == null:
		return
	_big.text = text
	_big.add_theme_color_override("font_color", color)
	var tw := _big.create_tween().set_ignore_time_scale(true)
	tw.tween_property(_big, "modulate:a", 1.0, 0.2)
	tw.tween_interval(hold)
	tw.tween_property(_big, "modulate:a", 0.0, 0.8)


func _update_ui(delta: float) -> void:
	if _bar == null:
		return
	var k := clampf(hp / HP_MAX, 0.0, 1.0)
	_bar.size.x = BAR_W * k
	_bar_lag.size.x = maxf(_bar.size.x, move_toward(_bar_lag.size.x, _bar.size.x, BAR_W * 0.5 * delta))
	# полоса «дрожит» вместе со страхом
	_bar.position.x = randf_range(-3.0, 3.0) * _fear
	var p = get_tree().get_first_node_in_group("player")
	if p and "hp" in p:
		var php: float = p.hp
		_php_label.text = "HP %d" % int(ceil(maxf(php, 0.0)))
		_php_bar.size.x = 240.0 * clampf(php / 100.0, 0.0, 1.0)
		_php_bar.color = Color(0.25, 0.9, 0.35) if php > 30.0 else Color(1.0, 0.3, 0.2)


# --- Игрок ---

func _target_pos() -> Vector3:
	var p = get_tree().get_first_node_in_group("player") if is_inside_tree() else null
	if p and p is Node3D:
		return (p as Node3D).global_position
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam:
		var c := cam.global_position
		return Vector3(c.x, maxf(c.y - 1.6, 0.0), c.z)
	return global_position + Vector3(0, 0, 5)


func _player_dead() -> bool:
	var p = get_tree().get_first_node_in_group("player")
	return p != null and bool(p.get("dead"))


func _hurt_player(amount: float, knock: Vector3) -> void:
	var p = get_tree().get_first_node_in_group("player")
	if p and p.has_method("take_damage"):
		p.take_damage(amount, knock)


## Смотрит ли игрок на неё (камера в её сторону, ±~35°).
func _watched() -> bool:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var to := (global_position + Vector3.UP * 1.8) - cam.global_position
	return (-cam.global_basis.z).dot(to.normalized()) > 0.82


func _on_player_respawned() -> void:
	if _state != "dead":
		_glitch_to(_target_pos() + Vector3(randf_range(-1, 1), 0, randf_range(-1, 1)).normalized() * 18.0)


# --- Урон ---

func take_damage(amount: float, _from := Vector3.ZERO) -> void:
	if _state == "dead" or _state == "intro" or _state == "glitch" or amount <= 0.0:
		return
	hp = maxf(hp - amount, 0.0)
	_flicker = 0.15
	if _sfx:
		_sfx.play("impact", global_position + Vector3.UP * 2.0, clampf(amount / 60.0, 0.3, 1.0))
	if _fx:
		_fx.burst("dust", global_position + Vector3.UP * 1.8, Vector3.UP, clampf(amount / 80.0, 0.3, 1.0), Color(0.05, 0.05, 0.05, 1.0))
	if amount > 25.0 and randf() < 0.5:
		_screech_now(-6.0)
	if phase == 1 and hp <= HP_MAX * 0.5:
		phase = 2
		_screech_now(3.0)
		_flicker = 1.2
		_big_text("ОНА ЗЛИТСЯ", Color(0.95, 0.9, 0.4), 0.8)
		_hint.text = "Беги. Не смотри на неё — она быстрее"
	if hp <= 0.0:
		_die()


func _integrate_forces(st: PhysicsDirectBodyState3D) -> void:
	var step := st.step
	var hit_any := false
	# упёрлась в игрока или стену на бегу — резкая остановка, а не удар по ней
	var blocked := false
	for i in st.get_contact_count():
		var oc = st.get_contact_collider_object(i)
		if not (oc is RigidBody3D) and absf(st.get_contact_local_normal(i).y) < 0.6:
			blocked = true
	if _state != "dead" and _state != "intro" and _state != "glitch":
		for i in st.get_contact_count():
			var o = st.get_contact_collider_object(i)
			if not (o is RigidBody3D) or o == self:
				continue
			var rb := o as RigidBody3D
			var imp := st.get_contact_impulse(i).length()
			if imp < HIT_IMPULSE_MIN or rb.mass < 0.5:
				continue
			# ранит только то, что само летит В неё: в стоящие предметы она врезается на бегу,
			# а те, что она толкает, летят от неё
			var toward := (global_position + Vector3.UP * 1.5 - rb.global_position).normalized()
			if rb.linear_velocity.dot(toward) < HIT_SPEED_MIN:
				continue
			var id := rb.get_instance_id()
			var now := Time.get_ticks_msec()
			if now - int(_hit_cd.get(id, -10000)) < 300:
				continue
			_hit_cd[id] = now
			hit_any = true
			take_damage.call_deferred(minf((imp - HIT_IMPULSE_MIN * 0.5) * 0.9, 150.0))
	var v := st.linear_velocity
	# толчок извне (взрыв, гравипушка). Свой прыжок, приземление и разгон рывка — не урон.
	_no_kick = maxf(_no_kick - step, 0.0)
	if not hit_any and not blocked and _no_kick <= 0.0 and not _state in ["dead", "lunge", "glitch"]:
		var dv := v - _last_vel
		var kick := Vector2(dv.x, dv.z).length()
		if _last_vel.y > -1.0: # не приземление
			kick += maxf(dv.y, 0.0)
		if kick > KICK_DV:
			take_damage.call_deferred(minf(kick * 12.0, 200.0))
	if _state != "dead":
		var h := Vector3(v.x, 0, v.z).move_toward(_want, ACCEL * step * (3.0 if _state == "lunge" else 1.0))
		v.x = h.x
		v.z = h.z
	st.linear_velocity = v
	var diff := wrapf(_yaw_target - rotation.y, -PI, PI)
	st.angular_velocity = Vector3(0, clampf(diff * 10.0, -9.0, 9.0), 0) if _state != "dead" else Vector3.ZERO
	_last_vel = v


func _face(p: Vector3, now := false) -> void:
	var d := p - global_position
	if Vector2(d.x, d.z).length() > 0.05:
		_yaw_target = atan2(-d.x, -d.z)
		if now:
			rotation.y = _yaw_target


# --- Поведение ---

func _intro() -> void:
	_state = "intro"
	_t = 0.0
	_flicker = 2.0
	_rig.visible = false
	_big_text("ОНО ЗДЕСЬ", Color(0.95, 0.9, 0.5), 1.2)
	var tw := create_tween()
	tw.tween_interval(1.0)
	tw.tween_callback(func() -> void:
		_rig.visible = true
		_static_now())
	tw.tween_interval(0.9)
	tw.tween_callback(func() -> void:
		_screech_now(0.0)
		_go("stalk"))


func _go(s: String) -> void:
	_state = s
	_t = 0.0
	_hit_done = false


func _physics_process(delta: float) -> void:
	_t += delta
	_animate(delta)
	_update_fear(delta)
	if _fear > 0.45 and _state != "dead" and _state != "intro" and not _player_dead():
		_survive += delta
		if _survive >= 1.0:
			Missions.report(get_tree(), "bacteria_time", _survive)
			_survive = 0.0
	_update_lights(delta)
	_update_ui(delta)
	if global_position.y < -20.0: # упала за край — возвращаем к игроку
		_glitch_to(_target_pos() + Vector3(12, 0, 0))
		return
	var tp := _target_pos()
	var to := tp - global_position
	to.y = 0.0
	var dist := to.length()
	var dir := to / maxf(dist, 0.001)
	match _state:
		"intro":
			_want = Vector3.ZERO
		"stalk":
			_face(tp)
			if _player_dead():
				_want = -dir * 1.0 # отходит, пока игрок «потрачен»
				return
			var watched := _watched()
			var sp := (CREEP if watched else RUSH) * (1.35 if phase == 2 else 1.0)
			_want = dir * sp if dist > SWIPE_RANGE * 0.8 else Vector3.ZERO
			_cd -= delta
			_glitch_cd -= delta
			if _glitch_cd <= 0.0 and (dist > 14.0 or randf() < 0.5):
				_glitch_cd = randf_range(GLITCH_EVERY.x, GLITCH_EVERY.y) * (0.65 if phase == 2 else 1.0)
				var cam := get_viewport().get_camera_3d()
				var back := -(-cam.global_basis.z if cam else -dir)
				back.y = 0.0
				_glitch_to(tp + back.normalized() * GLITCH_DIST)
				return
			if _cd <= 0.0:
				if dist < SWIPE_RANGE:
					_go("swipe")
				elif dist > LUNGE_MIN and dist < LUNGE_MAX:
					_go("windup")
		"windup":
			_face(tp)
			_want = Vector3.ZERO
			if _t < delta * 1.5:
				_screech_now(-3.0)
			if _t > (0.55 if phase == 2 else 0.75):
				_lunge_dir = dir
				_go("lunge")
				apply_central_impulse(Vector3.UP * mass * 3.5)
		"lunge":
			_want = _lunge_dir * LUNGE_SPEED
			if not _hit_done and dist < 1.6:
				_hit_done = true
				_hurt_player(LUNGE_DMG, _lunge_dir * 8.0 + Vector3.UP * 3.0)
			if _t > 0.55:
				_go("recover")
		"swipe":
			_face(tp)
			_want = dir * 1.0
			if not _hit_done and _t > 0.3:
				_hit_done = true
				if dist < SWIPE_RANGE + 0.4:
					_hurt_player(SWIPE_DMG, dir * 6.0 + Vector3.UP * 2.0)
					if _sfx:
						_sfx.play("impact", tp + Vector3.UP, 0.8)
			if _t > 0.6:
				_go("recover")
		"recover":
			_want = Vector3.ZERO
			if _t > (0.35 if phase == 2 else 0.6):
				_cd = randf_range(0.6, 1.4) * (0.6 if phase == 2 else 1.0)
				_go("stalk")
		"glitch":
			_want = Vector3.ZERO
		"dead":
			_want = Vector3.ZERO


## Исчезает со статикой и появляется в точке to (на полу), обычно у игрока за спиной.
func _glitch_to(to: Vector3) -> void:
	if _state == "dead":
		return
	_go("glitch")
	_no_kick = 1.0
	_static_now()
	_flicker = 0.6
	if _fx:
		_fx.burst("dust", global_position + Vector3.UP * 1.5, Vector3.UP, 0.6, Color(0.03, 0.03, 0.03, 1.0))
	_rig.visible = false
	var tw := create_tween()
	tw.tween_interval(0.45)
	tw.tween_callback(func() -> void:
		if _state == "dead":
			return
		var q := PhysicsRayQueryParameters3D.create(to + Vector3.UP * 6.0, to + Vector3.DOWN * 10.0)
		q.exclude = [get_rid()]
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		var p := to
		p.y = (hit["position"] as Vector3).y if not hit.is_empty() else 0.0
		global_position = p + Vector3.UP * 0.05
		linear_velocity = Vector3.ZERO
		_last_vel = Vector3.ZERO
		_no_kick = 0.4
		_face(_target_pos(), true)
		_rig.visible = true
		_static_now()
		_cd = 0.4
		_go("stalk"))


func _die() -> void:
	_go("dead")
	Missions.report(get_tree(), "boss_bacteria", 1)
	_hint.text = ""
	_screech_now(4.0)
	_flicker = 1.5
	_big_text("ПОБЕДА!", Color(1.0, 0.95, 0.5), 1.6)
	var mm = get_tree().get_first_node_in_group("memes")
	if mm:
		mm.play("powers")
	var tw := create_tween()
	if _music:
		tw.parallel().tween_property(_music, "volume_db", -40.0, 3.0)
	tw.parallel().tween_property(_rig, "scale", Vector3(1.4, 0.05, 1.4), 1.6).set_ease(Tween.EASE_IN)
	tw.tween_callback(func() -> void:
		if _fx:
			_fx.burst("dust", global_position + Vector3.UP * 0.5, Vector3.UP, 1.0, Color(0.02, 0.02, 0.02, 1.0))
		_rig.visible = false)
	tw.tween_interval(1.6)
	tw.tween_callback(func() -> void:
		remove_from_group("props")
		remove_from_group("boss")
		queue_free())


## Тесты: ход боя без ожидания.
func debug_state() -> String:
	return _state

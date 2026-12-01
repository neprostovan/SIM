extends RigidBody3D
## Босс «Рыцарь-манекен» (появляется из «Комплекта рыцаря» + манекена, knight_kit.gd).
## ~2.2 м, 150 кг, стоит прямо (оси X/Z залочены), поворачивается к игроку.
## Атаки с телеграфом (меч светится, круг на земле): удар мечом, рывок, прыжок-удар; фаза 2 (≤50% HP) —
## быстрее и «дождь ящиков». Бой идёт под трек пользователя один раз: трек кончился — «раны взяли своё».
## Без meta "kind": не сохраняется и не попадает в отмену. UI/музыка — дети босса, уходят вместе с ним.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Missions := preload("res://scripts/missions.gd")

const MUSIC := "res://music/credits_song_bossfight_remix.mp3"
const BOSS_NAME := "РЫЦАРЬ-МАНЕКЕН"
const HP_MAX := 1000.0
const MASS := 150.0
const WALK := 2.2
const ACCEL := 20.0
const TURN := 4.0
const SWING_RANGE := 2.6
const SWING_DMG := 20.0
const DASH_SPEED := 11.0
const DASH_DMG := 15.0
const SLAM_RADIUS := 5.0
const SLAM_HURT := 4.0
const SLAM_DMG := 25.0
const HIT_IMPULSE_MIN := 20.0 # Н·с — слабее удар предмета не ранит
const HIT_SPEED_MIN := 2.5 # м/с — медленные предметы не ранят
const KICK_DV := 3.5 # м/с — скачок скорости от взрыва/толчка
const SWORD_REST := 0.6
const SWORD_UP := 3.4
const SWORD_STRIKE := 1.4
const SWORD_SPIN := 1.57

# --- Ритм трека (офлайн-анализ: огибающая ~23 мс, автокорреляция онсетов 80–180 BPM) ---
const BPM := 89.1
const BEAT_OFFSET := 0.015 # с — первая доля; каждая 4-я от неё — сильная
const PERIOD := 60.0 / BPM
## громкие участки (энергия > 70-го перцентиля, ≥ 6 с) — «дропы»
const DROPS := [[33.11, 48.55], [101.54, 128.75], [145.03, 160.31], [169.85, 192.8], [194.7, 213.67]]
const DROP_SPEED := 1.25
const SPIN_TIME := 1.5
const SPIN_RADIUS := 2.8
const SPIN_DMG := 15.0
const WAVE_R := 3.5
const WAVE_DMG := 8.0
const SHAKE_NEAR := 20.0
const DMG_POOL := 6
const DMG_LIFE := 0.6
const BAR_COL := Color(0.85, 0.08, 0.06)
const BAR_HI := Color(1.0, 0.55, 0.45)

var home := Vector3.ZERO
var hp := HP_MAX
var phase := 1
## длина трека (с); <0 — взять из потока. Тесты ставят короткую.
var track_len := -1.0
var track_left := 0.0

var _state := "intro"
var _t := 0.0
var _cd := 1.0
var _want := Vector3.ZERO
var _yaw_target := 0.0
var _last_vel := Vector3.ZERO
var _hit_cd := {}
var _hit_player := false
var _dash_dir := Vector3.ZERO
var _jump_target := Vector3.ZERO
var _intro_active := false
var _flash_t := 0.0
var _rain_boxes: Array = []
var _main: Node
var _fx: Node
var _sfx: Node

var _visual: Node3D
var _pivot: Node3D
var _sword_area: Area3D
var _armor: StandardMaterial3D
var _trim: StandardMaterial3D
var _eye_mat: StandardMaterial3D
var _blade: StandardMaterial3D
var _ring: MeshInstance3D
var _ring_mat: StandardMaterial3D
var _sword_tw: Tween
var _music: AudioStreamPlayer

# UI
var _ui: CanvasLayer
var _bar: ColorRect
var _bar_lag: ColorRect
var _track_bar: ColorRect
var _track_label: Label
var _php_bar: ColorRect
var _php_label: Label
var _big: Label
var _label3d: Label3D
var _drop_label: Label
var _screen_flash: ColorRect
var _ui_sec := -1
var _ui_n := -1
var _ui_php := -1
const BAR_W := 520.0

# ритм
var _song := 0.0 ## позиция трека, с (с поправкой на задержку вывода)
var _latency := 0.0
var _beat_idx := -1
var _pulse := 0.0 ## 1 на доле → 0 к следующей
var _in_drop := false
var _hit_at := 0.0 ## момент удара текущей атаки (по сетке долей), с трека
var _spin_beat := -1
var _ring_follow := false
var _drop_t := 0.0
var _sflash_t := 0.0
var _arena_light: OmniLight3D
var _glow_tw: Tween
var _dmg_labels: Array[Label3D] = []
var _dmg_t := PackedFloat32Array()
var _dmg_next := 0
# переиспользуемые запросы к физике (без аллокаций в кадре)
var _q := PhysicsShapeQueryParameters3D.new()
var _q_sphere := SphereShape3D.new()
var _q_ray := PhysicsRayQueryParameters3D.new()


func _init() -> void:
	add_to_group("props")
	add_to_group("boss")
	name = "Boss"
	mass = MASS
	physics_material_override = Materials.physics(Materials.METAL)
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
	cap.radius = 0.45
	cap.height = 2.2
	col.shape = cap
	col.position.y = 1.1
	add_child(col)
	_build_visual()


func _ready() -> void:
	_main = get_tree().current_scene
	# новый бой — с полным здоровьем (иначе после победы на 5 HP следующий босс убивал одним ударом)
	var fresh = get_tree().get_first_node_in_group("player")
	if fresh and "hp" in fresh and "dead" in fresh and not fresh.dead:
		fresh.hp = fresh.HP_MAX if "HP_MAX" in fresh else 100.0
	_fx = get_tree().get_first_node_in_group("fx")
	_sfx = get_tree().get_first_node_in_group("sfx")
	var tp := _target_pos()
	var d := tp - global_position
	if Vector2(d.x, d.z).length() > 0.1:
		rotation.y = atan2(-d.x, -d.z)
	_yaw_target = rotation.y
	_build_ui()
	_build_beat_fx()
	var ex: Array[RID] = [get_rid()]
	_q.shape = _q_sphere
	_q.exclude = ex
	_q_ray.exclude = ex
	var p = get_tree().get_first_node_in_group("player")
	if p and p.has_signal("respawned"):
		p.respawned.connect(_on_player_respawned)
	_start_music()
	_intro()


func _exit_tree() -> void:
	if _intro_active:
		_intro_active = false
		_restore_time()


# --- Внешний вид ---

func _build_visual() -> void:
	_visual = Node3D.new()
	_visual.name = "Visual"
	add_child(_visual)
	# воронёная сталь: металл из Materials (текстура шероховатости — пятна/потёртости), чуть глаже
	# шаблона, плюс лёгкий рим-свет — силуэт читается на тёмной арене без отражений/проб
	_armor = Materials.material(Materials.METAL, Color(0.24, 0.25, 0.29))
	_armor.roughness = 0.8 # множитель к текстуре: 0.2–0.48
	_armor.metallic_specular = 0.6
	_armor.rim_enabled = true
	_armor.rim = 0.25
	_armor.rim_tint = 0.6
	_armor.emission_enabled = true # вспышка при уроне — яркостью, без пересборки шейдера
	_armor.emission = Color.WHITE
	_armor.emission_energy_multiplier = 0.0
	# латунная отделка: светлее и глаже брони, чтобы детали отделялись от корпуса
	_trim = Materials.material(Materials.METAL, Color(0.62, 0.47, 0.24))
	_trim.roughness = 0.7
	_trim.metallic_specular = 0.7
	_trim.emission_enabled = true
	_trim.emission = Color.WHITE
	_trim.emission_energy_multiplier = 0.0
	_eye_mat = StandardMaterial3D.new()
	_eye_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_eye_mat.albedo_color = Color(1.0, 0.1, 0.05)
	_eye_mat.emission_enabled = true
	_eye_mat.emission = Color(1.0, 0.05, 0.02)
	_eye_mat.emission_energy_multiplier = 3.0
	_blade = Materials.material(Materials.METAL, Color(0.74, 0.76, 0.82))
	_blade.roughness = 0.6 # полированный клинок
	_blade.metallic_specular = 0.75
	_blade.uv1_scale = Vector3(6.0, 1.0, 1.0) # шлифовочные риски вдоль клинка (он вытянут по v)
	_blade.emission_enabled = true
	_blade.emission = Color(1.0, 0.12, 0.05)
	_blade.emission_energy_multiplier = 0.0
	# ноги, таз, торс
	for s: float in [-1.0, 1.0]:
		_mesh(Meshes.capsule(0.13, 0.95), Vector3(s * 0.2, 0.5, 0), _armor)
		_mesh(Meshes.rounded_box(Vector3(0.24, 0.12, 0.36)), Vector3(s * 0.2, 0.06, -0.06), _trim) # сапог
		_mesh(Meshes.sphere(0.11), Vector3(s * 0.2, 0.55, -0.08), _trim) # наколенник
	_mesh(Meshes.rounded_box(Vector3(0.6, 0.3, 0.36)), Vector3(0, 1.05, 0), _armor)
	_mesh(Meshes.rounded_box(Vector3(0.78, 0.6, 0.44), 0.1), Vector3(0, 1.48, 0), _armor)
	_mesh(Meshes.rounded_box(Vector3(0.5, 0.06, 0.46)), Vector3(0, 1.22, 0), _trim) # пояс
	_mesh(Meshes.rounded_box(Vector3(0.08, 0.5, 0.05)), Vector3(0, 1.5, -0.22), _trim) # ребро нагрудника
	for s: float in [-1.0, 1.0]:
		_mesh(Meshes.sphere(0.2), Vector3(s * 0.48, 1.74, 0), _trim) # наплечники
	# левая рука висит
	_mesh(Meshes.capsule(0.11, 0.8), Vector3(-0.52, 1.35, 0), _armor)
	# шлем с красными глазами
	_mesh(Meshes.rounded_box(Vector3(0.36, 0.42, 0.4), 0.1), Vector3(0, 2.0, 0), _armor)
	_mesh(Meshes.rounded_box(Vector3(0.05, 0.16, 0.4)), Vector3(0, 2.25, 0), _trim) # гребень
	_mesh(Meshes.rounded_box(Vector3(0.3, 0.05, 0.03)), Vector3(0, 2.03, -0.2), _trim)
	for s: float in [-1.0, 1.0]:
		var eye := _mesh(Meshes.rounded_box(Vector3(0.09, 0.035, 0.02)), Vector3(s * 0.08, 2.03, -0.215), _eye_mat)
		eye.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# правая рука с мечом — на шарнире-плече
	_pivot = Node3D.new()
	_pivot.name = "SwordPivot"
	_pivot.position = Vector3(0.55, 1.72, 0)
	_pivot.rotation.x = SWORD_REST
	_visual.add_child(_pivot)
	_mesh(Meshes.capsule(0.11, 0.8), Vector3(0, -0.36, 0), _armor, _pivot)
	_mesh(Meshes.rounded_box(Vector3(0.32, 0.05, 0.08)), Vector3(0, -0.8, 0), _trim, _pivot) # гарда
	_mesh(Meshes.rounded_box(Vector3(0.11, 1.3, 0.03)), Vector3(0, -1.47, 0), _blade, _pivot)
	_sword_area = Area3D.new()
	_sword_area.monitorable = false
	_sword_area.position = Vector3(0, -1.3, 0)
	var ac := CollisionShape3D.new()
	var ab := BoxShape3D.new()
	ab.size = Vector3(0.6, 1.7, 0.6)
	ac.shape = ab
	_sword_area.add_child(ac)
	_pivot.add_child(_sword_area)
	# светящиеся акценты — материал глаз: он уже пульсирует на долю в _process, своих затрат в кадре нет.
	# Добавлены последними в _visual: порядок частей, разлетающихся при смерти (первые 16), не меняется.
	var core := _mesh(Meshes.sphere(0.045, 12, 6), Vector3(0, 1.56, -0.235), _eye_mat) # «сердце» на нагруднике
	core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var seam := _mesh(Meshes.rounded_box(Vector3(0.024, 0.02, 0.34)), Vector3(0, 2.326, 0), _eye_mat) # жила по верху гребня
	seam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# круг-предупреждение на земле (прыжок-удар, дождь ящиков)
	_ring_mat = StandardMaterial3D.new()
	_ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ring_mat.albedo_color = Color(1, 0.1, 0.05, 0.45)
	_ring_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_ring = MeshInstance3D.new()
	_ring.mesh = Meshes.torus(0.92, 1.0, 32, 4)
	_ring.material_override = _ring_mat
	_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ring.top_level = true
	_ring.visible = false
	add_child(_ring)


func _mesh(mesh: Mesh, pos: Vector3, mat: Material, parent: Node3D = null) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.layers = Materials.PROP_LAYERS
	(parent if parent else _visual).add_child(mi)
	return mi


func _show_ring(at: Vector3, radius: float) -> void:
	_ring.global_transform = Transform3D(Basis().scaled(Vector3(radius, 1.0, radius)), at + Vector3.UP * 0.03)
	_ring.visible = true


# --- UI ---

func _xr() -> bool:
	return get_viewport() != null and get_viewport().use_xr


func _build_ui() -> void:
	if _xr():
		_label3d = Label3D.new()
		_label3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		_label3d.no_depth_test = true
		_label3d.font_size = 48
		_label3d.pixel_size = 0.004
		_label3d.outline_size = 10
		_label3d.modulate = Color(1, 0.35, 0.3)
		_label3d.position = Vector3(0, 2.75, 0)
		add_child(_label3d)
		return
	_ui = CanvasLayer.new()
	_ui.layer = 40
	add_child(_ui)
	var top := Control.new()
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.set_anchors_preset(Control.PRESET_CENTER_TOP)
	top.offset_left = -BAR_W * 0.5
	top.offset_right = BAR_W * 0.5
	top.offset_top = 16.0
	top.offset_bottom = 110.0
	_ui.add_child(top)
	var title := _label(BOSS_NAME, 26, top)
	title.size = Vector2(BAR_W, 34)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var bg := _rect(Color(0, 0, 0, 0.6), Vector2(-3, 37), Vector2(BAR_W + 6, 24), top)
	bg.name = "Bg"
	_bar_lag = _rect(Color(1, 1, 1, 0.9), Vector2(0, 40), Vector2(BAR_W, 18), top)
	_bar = _rect(Color(0.85, 0.08, 0.06), Vector2(0, 40), Vector2(BAR_W, 18), top)
	_rect(Color(0, 0, 0, 0.5), Vector2(0, 66), Vector2(BAR_W, 5), top)
	_track_bar = _rect(Color(1.0, 0.75, 0.25, 0.9), Vector2(0, 66), Vector2(BAR_W, 5), top)
	_track_label = _label("", 15, top)
	_track_label.position = Vector2(0, 72)
	_track_label.size = Vector2(BAR_W, 20)
	_track_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# HP игрока — снизу слева
	var bl := Control.new()
	bl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bl.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	bl.offset_left = 20.0
	bl.offset_right = 280.0
	bl.offset_top = -70.0
	bl.offset_bottom = -10.0
	_ui.add_child(bl)
	_php_label = _label("HP 100", 20, bl)
	_rect(Color(0, 0, 0, 0.6), Vector2(-2, 28), Vector2(244, 18), bl)
	_php_bar = _rect(Color(0.25, 0.9, 0.35), Vector2(0, 30), Vector2(240, 14), bl)
	# крупная надпись по центру
	_big = Label.new()
	_big.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_big.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_big.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_big.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_big.add_theme_font_size_override("font_size", 64)
	_big.add_theme_constant_override("outline_size", 14)
	_big.add_theme_color_override("font_outline_color", Color.BLACK)
	_big.add_theme_color_override("font_color", Color(1, 0.25, 0.2))
	_big.modulate.a = 0.0
	_ui.add_child(_big)
	# дроп: вспышка экрана 0.1 с + «DROP!» 0.5 с (узлы заранее, в кадре — только видимость)
	_screen_flash = ColorRect.new()
	_screen_flash.color = Color(1, 0.9, 0.85, 0.55)
	_screen_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_screen_flash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_screen_flash.visible = false
	_ui.add_child(_screen_flash)
	_drop_label = Label.new()
	_drop_label.text = "DROP!"
	_drop_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_drop_label.offset_bottom = -260.0
	_drop_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_drop_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_drop_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_drop_label.add_theme_font_size_override("font_size", 110)
	_drop_label.add_theme_constant_override("outline_size", 18)
	_drop_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_drop_label.add_theme_color_override("font_color", Color(1, 0.85, 0.2))
	_drop_label.visible = false
	_ui.add_child(_drop_label)


## Свет арены + пул всплывающих чисел урона.
func _build_beat_fx() -> void:
	_arena_light = OmniLight3D.new()
	_arena_light.name = "ArenaPulse"
	_arena_light.light_color = Color(1.0, 0.12, 0.06)
	_arena_light.light_energy = 0.0
	_arena_light.omni_range = 22.0
	_arena_light.omni_attenuation = 0.7
	_arena_light.shadow_enabled = false
	_arena_light.top_level = true
	add_child(_arena_light)
	_arena_light.global_position = home + Vector3.UP * 7.0
	_dmg_t.resize(DMG_POOL)
	for i in DMG_POOL:
		_dmg_t[i] = 0.0
		var l := Label3D.new()
		l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		l.no_depth_test = true
		l.fixed_size = false
		l.font_size = 64
		l.pixel_size = 0.006
		l.outline_size = 14
		l.outline_modulate = Color.BLACK
		l.top_level = true
		l.visible = false
		add_child(l)
		_dmg_labels.append(l)


func _show_damage(amount: float) -> void:
	if amount < 1.0 or _dmg_labels.is_empty():
		return
	var i := _dmg_next
	_dmg_next = (i + 1) % DMG_POOL
	var l := _dmg_labels[i]
	l.text = str(int(round(amount)))
	l.modulate = Color(1.0, 0.9, 0.3) if amount < 50.0 else Color(1.0, 0.4, 0.15)
	l.global_position = global_position + Vector3(randf_range(-0.5, 0.5), 2.5, randf_range(-0.5, 0.5))
	l.visible = true
	_dmg_t[i] = DMG_LIFE


func _label(text: String, size: int, parent: Control) -> Label:
	var l := Label.new()
	l.text = text
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_constant_override("outline_size", 6)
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
		if _label3d:
			_label3d.text = text
		return
	_big.text = text
	_big.add_theme_color_override("font_color", color)
	var tw := _big.create_tween().set_ignore_time_scale(true)
	tw.tween_property(_big, "modulate:a", 1.0, 0.25)
	tw.tween_interval(hold)
	tw.tween_property(_big, "modulate:a", 0.0, 0.8)


func _update_ui(real_dt: float) -> void:
	var k := clampf(hp / HP_MAX, 0.0, 1.0)
	var tk := clampf(track_left / maxf(_track_total(), 0.01), 0.0, 1.0)
	var mm := int(track_left) / 60
	var ss := int(track_left) % 60
	var sec := int(track_left)
	if _label3d:
		if _state != "dead":
			var n := int(round(k * 20.0))
			if n != _ui_n or sec != _ui_sec: # строки — только когда что-то поменялось
				_ui_n = n
				_ui_sec = sec
				_label3d.text = "%s\n%s%s\n%d:%02d" % [BOSS_NAME, "█".repeat(n), "░".repeat(20 - n), mm, ss]
		return
	if _bar == null:
		return
	_bar.size.x = BAR_W * k
	_bar.color = BAR_COL.lerp(BAR_HI, _pulse * 0.6) # пульс на долю
	# белая полоса «догоняет» красную
	_bar_lag.size.x = maxf(_bar.size.x, move_toward(_bar_lag.size.x, _bar.size.x, BAR_W * 0.5 * real_dt))
	_track_bar.size.x = BAR_W * tk
	if sec != _ui_sec:
		_ui_sec = sec
		_track_label.text = "До конца трека: %d:%02d — продержись!" % [mm, ss]
	var p = get_tree().get_first_node_in_group("player")
	if p and "hp" in p:
		var php: float = p.hp
		var phi := int(ceil(maxf(php, 0.0)))
		if phi != _ui_php:
			_ui_php = phi
			_php_label.text = "HP %d" % phi
		_php_bar.size.x = 240.0 * clampf(php / 100.0, 0.0, 1.0)
		_php_bar.color = Color(0.25, 0.9, 0.35) if php > 30.0 else Color(1.0, 0.3, 0.2)


# --- Музыка и интро ---

func _track_total() -> float:
	if track_len > 0.0:
		return track_len
	if _music and _music.stream:
		return _music.stream.get_length()
	return 180.0


func _start_music() -> void:
	var stream: AudioStream = null
	if ResourceLoader.exists(MUSIC):
		stream = load(MUSIC) as AudioStream
	_music = AudioStreamPlayer.new()
	_music.volume_db = -3.0
	_music.stream = stream
	add_child(_music)
	track_left = _track_total()
	# headless: без звука (аудио-заглушка не освобождает потоки) — тикает таймер длины трека
	if stream and DisplayServer.get_name() != "headless":
		_music.finished.connect(_on_track_end)
		_music.play()
		_latency = AudioServer.get_output_latency()


func _restart_track() -> void:
	track_left = _track_total()
	_beat_idx = -1
	_in_drop = false
	if _music and _music.stream and DisplayServer.get_name() != "headless":
		_music.volume_db = -3.0
		_music.play(0.0)


func _on_track_end() -> void:
	if _state != "dead" and _state != "wounds":
		_begin_wounds()


# --- Ритм: позиция трека, доли, дропы ---

## Что сейчас слышно: позиция плеера + время с последнего микса − задержка вывода; без звука — свой таймер.
func _song_pos() -> float:
	if _music and _music.playing:
		return maxf(_music.get_playback_position() + AudioServer.get_time_since_last_mix() - _latency, 0.0)
	return _track_total() - track_left


func _next_beat(t: float) -> float:
	return BEAT_OFFSET + ceilf((t - BEAT_OFFSET) / PERIOD) * PERIOD


## Удар атаки — на ближайшую долю не раньше, чем через min_lead (телеграф); pre — сколько до доли длится сам замах.
func _schedule(min_lead: float, pre := 0.0) -> void:
	_hit_at = _next_beat(_song + min_lead) - pre


func _due() -> bool:
	return _song >= _hit_at or _t > 4.0 # запасной выход, если часы трека встали


func _drop_at(t: float) -> bool:
	for d in DROPS:
		if t >= d[0] and t < d[1]:
			return true
	return false


func _process(delta: float) -> void:
	var rdt := delta / maxf(Engine.time_scale, 0.01)
	_song = _song_pos()
	var ph := (_song - BEAT_OFFSET) / PERIOD
	var frac := ph - floorf(ph)
	_pulse = (1.0 - frac) * (1.0 - frac) * (1.0 - frac)
	if _state != "dead":
		var bi := int(floorf(ph))
		if bi < _beat_idx - 1:
			_beat_idx = bi - 1 # трек начался заново
		if bi > _beat_idx and bi >= 0:
			_beat_idx = bi
			_on_beat(bi)
	# свет арены: пульс на долю; в дропе — строб восьмыми
	if _arena_light:
		var e := 0.0
		if _state == "dead":
			e = 0.0
		elif _in_drop:
			e = 4.5 if fposmod(ph * 2.0, 1.0) < 0.3 else 0.25
		else:
			e = 0.3 + _pulse * 2.2
		if _state == "wounds":
			e *= 0.4
		_arena_light.light_energy = e
	# глаза и меч вспыхивают на долю (меч — только когда его не ведёт твин атаки)
	if _state != "dead":
		var eye := 9.0 if phase == 2 else 3.0
		_eye_mat.emission_energy_multiplier = eye * (1.0 + _pulse * (1.6 if _in_drop else 1.0))
		var busy := (_sword_tw != null and _sword_tw.is_running()) or (_glow_tw != null and _glow_tw.is_running())
		if not busy and _state == "chase":
			_blade.emission_energy_multiplier = (2.0 if phase == 2 else 0.0) + _pulse * 2.0
	# числа урона
	for i in DMG_POOL:
		if _dmg_t[i] <= 0.0:
			continue
		_dmg_t[i] -= rdt
		var l := _dmg_labels[i]
		if _dmg_t[i] <= 0.0:
			l.visible = false
			continue
		l.position.y += rdt * 1.6
		l.modulate.a = clampf(_dmg_t[i] / DMG_LIFE * 2.0, 0.0, 1.0)
	if _sflash_t > 0.0:
		_sflash_t -= rdt
		if _sflash_t <= 0.0 and _screen_flash:
			_screen_flash.visible = false
	if _drop_t > 0.0:
		_drop_t -= rdt
		if _drop_label:
			var s := 1.0 + maxf(_drop_t - 0.35, 0.0) * 2.0
			_drop_label.scale = Vector2(s, s)
			if _drop_t <= 0.0:
				_drop_label.visible = false


func _on_beat(b: int) -> void:
	var was := _in_drop
	_in_drop = _drop_at(BEAT_OFFSET + b * PERIOD + 0.01)
	if _in_drop and not was:
		_drop_start()
	if _state == "intro" or _state == "wounds" or _player_dead():
		return
	var strong := b % 4 == 0
	var to := _target_pos() - global_position
	if strong and _fx and to.length() < SHAKE_NEAR:
		_fx.shake(global_position, 0.22 if _in_drop else 0.12)
	if not _in_drop:
		return
	# «волны на бит»: за долю до сильной — кольцо-телеграф, на сильной — волна
	if b % 4 == 3 and (_state == "chase" or _state == "spin"):
		_ring_follow = true
		_show_ring(global_position, WAVE_R)
	elif strong and _state != "jump_air" and _state != "jump_windup" and _state != "rain_windup":
		_beat_wave()


func _drop_start() -> void:
	_sflash_t = 0.1
	_drop_t = 0.5
	if _screen_flash:
		_screen_flash.visible = true
	if _drop_label:
		_drop_label.pivot_offset = _drop_label.size * 0.5
		_drop_label.visible = true
	elif _label3d:
		_label3d.text = "DROP!"
	if _fx:
		_fx.burst("sparks", global_position + Vector3.UP * 2.0, Vector3.UP, 1.0)


func _beat_wave() -> void:
	if _ring_follow:
		_ring_follow = false
		_ring.visible = false
	var pos := global_position
	if _fx:
		_fx.wave(pos, WAVE_R)
		_fx.burst("dust", pos, Vector3.UP, 0.6, Color(0.5, 0.48, 0.45))
	if _sfx:
		_sfx.play("explosion", pos, 0.35)
	_knock_around(pos + Vector3.UP * 0.4, WAVE_R, 6.0)
	var to := _target_pos() - pos
	if to.length() < WAVE_R * 0.85 and to.y < 1.0:
		var f := Vector3(to.x, 0, to.z).normalized()
		_hurt_player(WAVE_DMG, f * 6.0 + Vector3.UP * 3.0)


## Расталкивает предметы от точки (волна, вертушка). Запрос — переиспользуемый.
func _knock_around(pos: Vector3, radius: float, power: float) -> void:
	_q_sphere.radius = radius
	_q.transform = Transform3D(Basis.IDENTITY, pos)
	for h in get_world_3d().direct_space_state.intersect_shape(_q, 48):
		var rb := h["collider"] as RigidBody3D
		if rb == null or rb.freeze or rb == self:
			continue
		var d := rb.global_position - pos
		d.y = 0.0
		var k := 1.0 - clampf(d.length() / radius, 0.0, 1.0)
		var out := d.normalized() if d.length_squared() > 0.0001 else -global_basis.z
		rb.sleeping = false
		rb.apply_central_impulse((out + Vector3.UP * 0.6).normalized() * power * (0.4 + 0.6 * k) * minf(rb.mass, 30.0))


func _restore_time() -> void:
	var slow: bool = _main != null and bool(_main.get("slowmo"))
	Engine.time_scale = 0.25 if slow else 1.0


func _intro() -> void:
	var intro_mm = get_tree().get_first_node_in_group("memes")
	if intro_mm:
		intro_mm.play("meat") # «Давай, мясо!»
	_state = "intro"
	_t = 0.0
	_intro_active = true
	Engine.time_scale = 0.3
	get_tree().create_timer(1.2, true, false, true).timeout.connect(func() -> void:
		if _intro_active:
			_intro_active = false
			_restore_time())
	var pos := global_position
	# молния: столб света с неба + вспышка
	var bolt := MeshInstance3D.new()
	bolt.mesh = Meshes.cylinder(0.08, 0.15, 30.0, 6)
	var bm := StandardMaterial3D.new()
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bm.albedo_color = Color(0.85, 0.9, 1.0, 1.0)
	bolt.material_override = bm
	bolt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	bolt.top_level = true
	add_child(bolt)
	bolt.global_position = pos + Vector3.UP * 15.0
	var light := OmniLight3D.new()
	light.light_color = Color(0.85, 0.9, 1.0)
	light.light_energy = 30.0
	light.omni_range = 20.0
	light.top_level = true
	add_child(light)
	light.global_position = pos + Vector3.UP * 3.0
	var tw := create_tween().set_ignore_time_scale(true).set_parallel(true)
	tw.tween_property(light, "light_energy", 0.0, 0.9)
	tw.tween_property(bm, "albedo_color:a", 0.0, 0.6)
	tw.chain().tween_callback(func() -> void:
		light.queue_free()
		bolt.queue_free())
	if _fx:
		_fx.burst("spawn", pos, Vector3.UP, 1.0)
		_fx.burst("sparks", pos + Vector3.UP * 2.0, Vector3.UP, 1.0)
		_fx.blast(pos, 3.0, _ex())
	if _sfx:
		_sfx.play("explosion", pos, 0.8)
	if _ui:
		var flash := ColorRect.new()
		flash.color = Color(1, 1, 1, 0.85)
		flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
		flash.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_ui.add_child(flash)
		var ftw := flash.create_tween().set_ignore_time_scale(true)
		ftw.tween_property(flash, "color:a", 0.0, 0.5)
		ftw.tween_callback(flash.queue_free)
	_big_text("БОСС: " + BOSS_NAME, Color(1, 0.25, 0.2), 1.4)


# --- Цель ---

func _target_pos() -> Vector3:
	var p = get_tree().get_first_node_in_group("player") if is_inside_tree() else null
	if p and p is Node3D:
		return (p as Node3D).global_position
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam:
		var c := cam.global_position
		return Vector3(c.x, maxf(c.y - 1.6, 0.0), c.z)
	return home + Vector3(0, 0, 3)


func _player_dead() -> bool:
	var p = get_tree().get_first_node_in_group("player")
	return p != null and bool(p.get("dead"))


func _hurt_player(amount: float, knock: Vector3) -> void:
	var p = get_tree().get_first_node_in_group("player")
	if p and p.has_method("take_damage"):
		p.take_damage(amount, knock)
		return
	# XR: мягкая красная вспышка сферой у камеры, без смерти
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var s := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.25
	sm.height = 0.5
	sm.radial_segments = 12
	sm.rings = 6
	s.mesh = sm
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_FRONT
	m.no_depth_test = true
	m.albedo_color = Color(1, 0, 0, 0.3)
	s.material_override = m
	s.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	cam.add_child(s)
	var tw := s.create_tween().set_ignore_time_scale(true)
	tw.tween_property(m, "albedo_color:a", 0.0, 0.45)
	tw.tween_callback(s.queue_free)


func _player_center() -> Vector3:
	return _target_pos() + Vector3.UP * 1.0


# --- Урон боссу ---

func take_damage(amount: float, _from := Vector3.ZERO) -> void:
	if _state == "dead" or _state == "intro" or amount <= 0.0:
		return
	_show_damage(minf(amount, hp))
	hp = maxf(hp - amount, 0.0)
	_flash_t = 0.1
	_armor.emission_energy_multiplier = 2.5
	_trim.emission_energy_multiplier = 2.5
	if _sfx:
		_sfx.play("metal", global_position + Vector3.UP * 1.2, clampf(amount / 60.0, 0.3, 1.0), 1.0)
	if _fx:
		_fx.burst("sparks", global_position + Vector3.UP * 1.3, Vector3.UP, clampf(amount / 80.0, 0.3, 1.0))
	if phase == 1 and hp <= HP_MAX * 0.5:
		_enter_phase2()
	if hp <= 0.0:
		Missions.report(get_tree(), "boss_knight", 1)
		_die("ПОБЕДА!", true)


func _enter_phase2() -> void:
	phase = 2
	var p2_mm = get_tree().get_first_node_in_group("memes")
	if p2_mm:
		p2_mm.play("serious") # «Настал серьёзный момент»
	_eye_mat.emission_energy_multiplier = 9.0
	_blade.emission_energy_multiplier = 2.0
	_big_text("ЯРОСТЬ!", Color(1, 0.3, 0.1), 0.6)
	if _fx:
		_fx.burst("explosion", global_position + Vector3.UP, Vector3.UP, 0.6)


func _integrate_forces(st: PhysicsDirectBodyState3D) -> void:
	var step := st.step
	var hit_any := false
	# удары предметов: импульс контакта выше порога, предмет быстрый и не лёгкий
	if _state != "dash" and _state != "dead":
		for i in st.get_contact_count():
			var o = st.get_contact_collider_object(i)
			if not (o is RigidBody3D) or o == self:
				continue
			var rb := o as RigidBody3D
			var imp := st.get_contact_impulse(i).length()
			if imp < HIT_IMPULSE_MIN or rb.mass < 0.5 or rb.linear_velocity.length() < HIT_SPEED_MIN and _last_vel.length() < 4.0:
				continue
			var id := rb.get_instance_id()
			var now := Time.get_ticks_msec()
			if now - int(_hit_cd.get(id, -10000)) < 300:
				continue
			_hit_cd[id] = now
			hit_any = true
			take_damage.call_deferred(minf((imp - HIT_IMPULSE_MIN * 0.5) * 0.8, 150.0))
	# скачок скорости (бомба/граната/гравипушка через fx-импульс или apply_impulse)
	var v := st.linear_velocity
	if not hit_any and _state != "dead" and _state != "dash" and _state != "jump_air":
		var dv := v - _last_vel
		var kick := Vector2(dv.x, dv.z).length()
		if _last_vel.y > -1.0:
			kick += maxf(dv.y, 0.0)
		if kick > KICK_DV:
			take_damage.call_deferred(minf(kick * 12.0, 200.0))
	# управление: горизонтальная скорость тянется к желаемой, внешние толчки гаснут не сразу
	if _state != "jump_air" and _state != "dead":
		var h := Vector3(v.x, 0, v.z).move_toward(_want, ACCEL * step * (3.0 if _state == "dash" else 1.0))
		v.x = h.x
		v.z = h.z
	st.linear_velocity = v
	var diff := wrapf(_yaw_target - rotation.y, -PI, PI)
	var turn := TURN * (1.4 if phase == 2 else 1.0)
	st.angular_velocity = Vector3(0, clampf(diff * 6.0, -turn, turn), 0) if _state != "dead" else Vector3.ZERO
	_last_vel = v


# --- Стейт-машина ---

func _speed_k() -> float:
	return (1.4 if phase == 2 else 1.0) * (DROP_SPEED if _in_drop else 1.0)


func _physics_process(delta: float) -> void:
	var real_dt := delta / maxf(Engine.time_scale, 0.01)
	if _flash_t > 0.0:
		_flash_t -= real_dt
		if _flash_t <= 0.0:
			_armor.emission_energy_multiplier = 0.0
			_trim.emission_energy_multiplier = 0.0
	# таймер трека: по позиции плеера, без звука — по реальному времени
	if _state != "dead" and _state != "wounds":
		if _music and _music.playing:
			track_left = maxf(_track_total() - _music.get_playback_position(), 0.0)
		elif not _player_dead():
			track_left = maxf(track_left - real_dt, 0.0)
			if track_left <= 0.0:
				_begin_wounds()
	_song = _song_pos()
	_update_ui(real_dt)
	_update_rain()
	if _ring_follow:
		_show_ring(global_position, WAVE_R)
	_t += delta
	var to := _target_pos() - global_position
	var flat := Vector3(to.x, 0, to.z)
	var dist := flat.length()
	var dir := flat / dist if dist > 0.01 else -global_basis.z
	if _player_dead() and _state != "dead" and _state != "wounds":
		_want = Vector3.ZERO
		return
	match _state:
		"intro":
			_want = Vector3.ZERO
			_face(dir)
			if _t > 1.2:
				_go("chase")
		"chase":
			_face(dir)
			_want = dir * WALK * _speed_k() if dist > 1.8 else Vector3.ZERO
			_cd -= delta
			if _cd <= 0.0:
				_pick_attack(dist)
		"swing_windup":
			_face(dir)
			_want = dir * 0.5 if dist > 1.6 else Vector3.ZERO
			if _due():
				_go("swing")
				_hit_player = false
				_tween_sword(SWORD_STRIKE, 0.14, 0.0)
		"swing":
			_want = Vector3.ZERO
			if _t < 0.25:
				_sword_hits()
			if _t > 0.25:
				_tween_sword(SWORD_REST, 0.4, 0.0 if phase == 1 else 2.0)
				_cooldown(1.0)
		"dash_windup":
			_face(dir)
			_want = Vector3.ZERO
			_visual.rotation.x = lerpf(_visual.rotation.x, 0.25, 0.1)
			if _due():
				_dash_dir = dir
				_hit_player = false
				_visual.rotation.x = -0.3
				_go("dash")
		"dash":
			_want = _dash_dir * DASH_SPEED * _speed_k()
			_dash_hits()
			if _t > 0.75:
				_visual.rotation.x = 0.0
				_cooldown(1.3)
		"jump_windup":
			_face(dir)
			_want = Vector3.ZERO
			_jump_target = _target_pos()
			_show_ring(_jump_target, SLAM_RADIUS)
			_visual.scale.y = lerpf(_visual.scale.y, 0.85, 0.15)
			# взлёт так, чтобы приземление пришлось ровно на долю _hit_at
			if _song >= _hit_at - 1.0 or _t > 4.0:
				_visual.scale.y = 1.0
				var air := clampf(_hit_at - _song, 0.6, 1.4)
				var hv := (_jump_target - global_position)
				hv.y = 0.0
				hv = hv.limit_length(9.0 * air)
				linear_velocity = hv / air + Vector3.UP * 9.8 * air * 0.5
				_last_vel = linear_velocity
				_want = hv / air
				_go("jump_air")
		"jump_air":
			_show_ring(_jump_target, SLAM_RADIUS)
			if _t > 0.35 and (_on_ground() or _t > 2.5):
				_slam()
				_cooldown(1.4)
		"rain_windup":
			_want = Vector3.ZERO
			_face(dir)
			_show_ring(_target_pos(), 3.5)
			if _due():
				_crate_rain()
				_tween_sword(SWORD_REST, 0.3, 2.0)
				_cooldown(1.5)
		"spin_windup":
			_face(dir)
			_want = Vector3.ZERO
			if _due():
				_go("spin")
				_hit_player = false
				_spin_beat = -1
		"spin": # «Вертушка»: крутится с мечом, на каждую долю — расталкивает всё вокруг
			_want = dir * WALK * 0.9 * _speed_k() if dist > 1.2 else Vector3.ZERO
			_visual.rotation.y = wrapf(_visual.rotation.y + delta * 16.0, -PI, PI)
			var sb := int(floorf((_song - BEAT_OFFSET) / PERIOD + 0.05))
			if sb != _spin_beat:
				_spin_beat = sb
				_knock_around(global_position + Vector3.UP, SPIN_RADIUS, 8.0)
				if _fx:
					_fx.burst("sparks", global_position + Vector3.UP * 1.3, Vector3.UP, 0.7)
				if _sfx:
					_sfx.play("metal", global_position + Vector3.UP * 1.3, 0.7, 1.0)
			if not _hit_player and dist < SPIN_RADIUS - 0.3 and absf(_player_center().y - global_position.y - 1.0) < 2.0:
				_hit_player = true
				_hurt_player(SPIN_DMG, dir * 7.0 + Vector3.UP * 3.0)
			if _t > SPIN_TIME:
				_visual.rotation.y = 0.0
				_tween_sword(SWORD_REST, 0.3, 0.0)
				_cooldown(1.0)
		"wounds":
			_want = dir * 0.4 * maxf(1.0 - _t / 2.0, 0.0)
			var k := clampf(_t / 3.0, 0.0, 1.0)
			_visual.rotation.z = sin(_t * 7.0) * 0.12 * (1.0 - k)
			_visual.rotation.x = k * 0.35
			_visual.position.y = -k * 0.55 # «падает на колени»
			if fmod(_t, 0.35) < delta and _fx:
				var wound := global_position + Vector3(randf_range(-0.3, 0.3), randf_range(0.9, 1.8), randf_range(-0.25, 0.25))
				_fx.burst("sparks", wound, Vector3.UP, 0.6)
				_fx.burst("dust", wound, Vector3.UP, 0.5, Color(0.15, 0.15, 0.15))
				if _sfx:
					_sfx.play("metal", wound, 0.5, 0.0)
			if _t > 3.2:
				_die("РАНЫ ВЗЯЛИ СВОЁ", false)
		"dead":
			_want = Vector3.ZERO


func _go(s: String) -> void:
	_state = s
	_t = 0.0


func _cooldown(sec: float) -> void:
	_ring.visible = false
	_cd = sec / _speed_k()
	_go("chase")


func _face(dir: Vector3) -> void:
	if dir.length_squared() > 0.0001:
		_yaw_target = atan2(-dir.x, -dir.z)


## Удар каждой атаки квантуется к сетке долей: телеграф не короче прежнего, удар — на ближайшую долю после него.
func _pick_attack(dist: float) -> void:
	var r := randf()
	if _ring_follow:
		_ring_follow = false
		_ring.visible = false
	if _in_drop and dist < 7.0 and r < 0.4:
		_go("spin_windup")
		_tween_sword(SWORD_SPIN, 0.35, 6.0)
		_schedule(0.4)
	elif phase == 2 and r < 0.22 and dist > 2.0:
		_go("rain_windup")
		_tween_sword(SWORD_UP, 0.5, 6.0)
		_schedule(0.9)
	elif dist < SWING_RANGE:
		_go("swing_windup")
		_tween_sword(SWORD_UP, 0.5 / _speed_k(), 6.0)
		_schedule(0.55 / _speed_k() + 0.1, 0.1) # меч долетает за ~0.1 с после конца замаха
	elif dist > 6.0 and r < 0.55:
		_go("dash_windup")
		_blade_glow(6.0, 0.5)
		_schedule(0.65 / _speed_k())
	elif dist < 11.0:
		_go("jump_windup")
		_blade_glow(4.0, 0.6)
		_schedule(0.8 / _speed_k() + 1.0) # 1.0 — примерно время полёта
	else:
		_go("dash_windup")
		_blade_glow(6.0, 0.5)
		_schedule(0.65 / _speed_k())


func _tween_sword(angle: float, time: float, glow: float) -> void:
	if _sword_tw and _sword_tw.is_valid():
		_sword_tw.kill()
	_sword_tw = create_tween().set_parallel(true)
	_sword_tw.tween_property(_pivot, "rotation:x", angle, time).set_trans(Tween.TRANS_BACK if angle == SWORD_STRIKE else Tween.TRANS_SINE)
	_sword_tw.tween_property(_blade, "emission_energy_multiplier", maxf(glow, 2.0 if phase == 2 else 0.0), time)


func _blade_glow(e: float, time: float) -> void:
	if _glow_tw and _glow_tw.is_valid():
		_glow_tw.kill()
	_glow_tw = create_tween()
	_glow_tw.tween_property(_blade, "emission_energy_multiplier", e, time)
	_glow_tw.tween_property(_blade, "emission_energy_multiplier", 2.0 if phase == 2 else 0.0, 0.6)


func _sword_hits() -> void:
	var fwd := -global_basis.z
	for b in _sword_area.get_overlapping_bodies():
		if b == self:
			continue
		if b is RigidBody3D and not (b as RigidBody3D).freeze:
			var rb := b as RigidBody3D
			var id := rb.get_instance_id()
			if Time.get_ticks_msec() - int(_hit_cd.get(-id, -10000)) > 400:
				_hit_cd[-id] = Time.get_ticks_msec()
				rb.apply_central_impulse((fwd + Vector3.UP * 0.4).normalized() * 9.0 * minf(rb.mass, 30.0))
	if _hit_player:
		return
	var pc := _player_center()
	var to := pc - global_position
	var flat := Vector3(to.x, 0, to.z)
	var in_area := false
	var p = get_tree().get_first_node_in_group("player")
	if p and p in _sword_area.get_overlapping_bodies():
		in_area = true
	# по высоте тоже: иначе меч доставал игрока на башне или в полёте, стоя прямо под ним
	var near_y := absf(to.y - 1.0) < 2.0
	if in_area or (near_y and flat.length() < SWING_RANGE and flat.normalized().dot(fwd) > 0.45):
		_hit_player = true
		_hurt_player(SWING_DMG, flat.normalized() * 7.0 + Vector3.UP * 3.0)
		if _sfx:
			_sfx.play("metal", pc, 1.0, 1.0)


func _dash_hits() -> void:
	_q_sphere.radius = 1.2
	_q.transform = Transform3D(Basis.IDENTITY, global_position + Vector3.UP * 0.9 + _dash_dir * 0.5)
	for h in get_world_3d().direct_space_state.intersect_shape(_q, 24):
		var rb := h["collider"] as RigidBody3D
		if rb == null or rb.freeze:
			continue
		var id := rb.get_instance_id()
		if Time.get_ticks_msec() - int(_hit_cd.get(-id, -10000)) < 500:
			continue
		_hit_cd[-id] = Time.get_ticks_msec()
		rb.sleeping = false
		rb.apply_central_impulse((_dash_dir * 9.0 + Vector3.UP * 4.0) * minf(rb.mass, 30.0))
	if not _hit_player:
		var to := _player_center() - (global_position + Vector3.UP)
		if to.length() < 1.5:
			_hit_player = true
			_hurt_player(DASH_DMG, _dash_dir * 9.0 + Vector3.UP * 3.5)


func _on_ground() -> bool:
	if linear_velocity.y > 0.5:
		return false
	_q_ray.from = global_position + Vector3.UP * 0.2
	_q_ray.to = global_position + Vector3.DOWN * 0.25
	return not get_world_3d().direct_space_state.intersect_ray(_q_ray).is_empty()


func _slam() -> void:
	_ring.visible = false
	var pos := global_position
	if _fx:
		_fx.blast(pos, SLAM_RADIUS, _ex())
		_fx.burst("explosion", pos, Vector3.UP, 0.7)
		_fx.burst("dust", pos, Vector3.UP, 1.0, Color(0.5, 0.48, 0.45))
	if _sfx:
		_sfx.play("explosion", pos, 1.0)
	_q_sphere.radius = SLAM_RADIUS
	_q.transform = Transform3D(Basis.IDENTITY, pos)
	for h in get_world_3d().direct_space_state.intersect_shape(_q, 96):
		var rb := h["collider"] as RigidBody3D
		if rb == null or rb.freeze:
			continue
		var d := rb.global_position - pos
		var k := 1.0 - clampf(d.length() / SLAM_RADIUS, 0.0, 1.0)
		var imp := (d.normalized() + Vector3.UP).normalized() * 10.0 * k * rb.mass
		if _fx:
			_fx.queue_impulse(rb, imp, d.length() / 40.0)
		else:
			rb.apply_central_impulse(imp)
	var to := _target_pos() - pos
	if to.length() <= SLAM_HURT:
		var f := Vector3(to.x, 0, to.z).normalized()
		_hurt_player(SLAM_DMG, f * 8.0 + Vector3.UP * 5.0)


func _crate_rain() -> void:
	_ring.visible = false
	if _main == null or not _main.has_method("spawn"):
		return
	var room: int = int(_main.get("max_props")) - get_tree().get_nodes_in_group("props").size() - 2
	var n := mini(randi_range(6, 10), room)
	var c := _target_pos()
	for i in n:
		var a := randf() * TAU
		var r := sqrt(randf()) * 3.5
		var p := c + Vector3(cos(a) * r, randf_range(8.0, 12.0), sin(a) * r)
		var box = _main.spawn("box", p, Basis(Vector3.UP, randf() * TAU), false)
		if box:
			_rain_boxes.append([box, 3.0])


func _update_rain() -> void:
	if _rain_boxes.is_empty():
		return
	var pc := _player_center()
	for i in range(_rain_boxes.size() - 1, -1, -1):
		var e: Array = _rain_boxes[i]
		e[1] -= get_physics_process_delta_time()
		var b = e[0]
		if not is_instance_valid(b) or e[1] <= 0.0:
			_rain_boxes.remove_at(i)
			continue
		var rb := b as RigidBody3D
		if rb.linear_velocity.length() > 4.0 and rb.global_position.distance_to(pc) < 0.9:
			_hurt_player(10.0, Vector3.UP * 2.0)
			_rain_boxes.remove_at(i)


# --- Респаун игрока: бой заново ---

func _on_player_respawned() -> void:
	if _state == "dead":
		return
	hp = HP_MAX
	phase = 1
	_eye_mat.emission_energy_multiplier = 3.0
	_blade.emission_energy_multiplier = 0.0
	_visual.transform = Transform3D.IDENTITY
	_pivot.rotation.x = SWORD_REST
	_ring.visible = false
	_ring_follow = false
	_in_drop = false
	_beat_idx = -1
	global_position = home
	linear_velocity = Vector3.ZERO
	_last_vel = Vector3.ZERO
	if _bar_lag:
		_bar_lag.size.x = BAR_W
	_restart_track()
	_cd = 2.0
	_go("intro")
	_big_text("РАУНД 2... или 20", Color(1, 0.25, 0.2), 0.8)


# --- Смерть ---

func _begin_wounds() -> void:
	if _state == "dead" or _state == "wounds":
		return
	_ring.visible = false
	_ring_follow = false
	_visual.rotation.y = 0.0
	_go("wounds")
	_big_text("Раны дают о себе знать...", Color(1, 0.6, 0.3), 1.2)


func _die(text: String, fade_music: bool) -> void:
	if _state == "dead":
		return
	_go("dead")
	_ring.visible = false
	_ring_follow = false
	hp = 0.0
	var pos := global_position
	# рассыпается на части-доспехи
	var parent := get_parent()
	var parts := 0
	for mi: MeshInstance3D in _all_meshes(_visual):
		if parts >= 16:
			break
		var aabb := mi.get_aabb()
		var rb := RigidBody3D.new()
		rb.add_to_group("props")
		Materials.setup_body(rb, Materials.METAL)
		rb.mass = 4.0
		var c := CollisionShape3D.new()
		var bs := BoxShape3D.new()
		bs.size = (aabb.size * 0.9).max(Vector3(0.05, 0.05, 0.05))
		c.shape = bs
		c.position = aabb.get_center()
		rb.add_child(c)
		var m := MeshInstance3D.new()
		m.mesh = mi.mesh
		m.material_override = mi.material_override
		m.layers = Materials.PROP_LAYERS
		rb.add_child(m)
		parent.add_child(rb)
		rb.global_transform = mi.global_transform
		var out := (rb.global_position - (pos + Vector3.UP)).normalized()
		rb.apply_central_impulse((out * 4.0 + Vector3.UP * 3.0) * rb.mass)
		if _sfx:
			_sfx.attach(rb, "metal")
		# по id, а не по ссылке: обломок могли удалить раньше («Очистить», лимит предметов),
		# а освобождённый захват лямбды — ошибка в логе
		var rb_id := rb.get_instance_id()
		get_tree().create_timer(10.0).timeout.connect(func() -> void:
			var part := instance_from_id(rb_id) as Node
			if part and not part.is_queued_for_deletion():
				part.remove_from_group("props")
				part.queue_free())
		parts += 1
	_visual.visible = false
	freeze = true
	collision_layer = 0
	collision_mask = 0
	if _fx:
		_fx.burst("explosion", pos + Vector3.UP, Vector3.UP, 1.0)
		_fx.blast(pos, 3.0, _ex())
	# салют
	for i in 7:
		get_tree().create_timer(0.3 + i * 0.35).timeout.connect(_firework.bind(pos, i))
	var mm = get_tree().get_first_node_in_group("memes")
	if mm:
		mm.play("sigma")
	_big_text(text, Color(1, 0.85, 0.2), 2.5)
	if _main and _main.has_signal("status_changed"):
		_main.status_changed.emit(text)
	if _music:
		var tw := create_tween()
		tw.tween_property(_music, "volume_db", -60.0, 3.0 if fade_music else 0.5)
	get_tree().create_timer(4.5).timeout.connect(func() -> void:
		if is_instance_valid(self):
			remove_from_group("props")
			queue_free())


func _firework(pos: Vector3, i: int) -> void:
	if not is_instance_valid(self) or not is_inside_tree():
		return
	var col := Color.from_hsv(randf(), 0.85, 1.0)
	var p := pos + Vector3(randf_range(-3, 3), randf_range(4.0, 7.0), randf_range(-3, 3))
	if _fx:
		_fx.burst("dust", p, Vector3.UP, 1.0, col)
		_fx.burst("sparks", p, Vector3.DOWN, 1.0)
		if i % 2 == 0:
			_fx.burst("spawn", p, Vector3.UP, 1.0)
	var l := OmniLight3D.new()
	l.light_color = col
	l.light_energy = 8.0
	l.omni_range = 10.0
	l.top_level = true
	add_child(l)
	l.global_position = p
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.6)
	tw.tween_callback(l.queue_free)
	if _sfx:
		_sfx.play("explosion", p, 0.35)


func _ex() -> Array[RID]:
	var a: Array[RID] = [get_rid()]
	return a


static func _all_meshes(n: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for c in n.get_children():
		if c is MeshInstance3D:
			out.append(c)
		out.append_array(_all_meshes(c))
	return out

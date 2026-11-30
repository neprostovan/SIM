extends RigidBody3D
## Экраны и камера: телевизор ("tv"), монитор ("monitor"), камера ("camera").
## setup(kind) зовут ДО add_child (как power_items.gd). Питание — провод от батареи (power.gd):
## экран — потребитель (set_powered), без тока чёрный с бликом и ничего не обновляет.
## ПКМ / толчок (toggle) — следующий канал:
##   1 «Помехи» — анимированный шум (шейдер) + тихое шипение (общий loop AudioStreamWAV);
##   2 «Настроечная таблица» — полосы + круг (шейдер), писк 1 кГц раз в 2 с;
##   3 «Камера» — вид предмета "camera", подключённого к экрану проводом (сосед по проводу):
##      SubViewport 256×144 / 15 Гц (телефон 192×108 / 10 Гц), кадр по UPDATE_ONCE; активных
##      камер-вьюпортов на всю сцену не больше MAX_CAMS, остальные — «НЕТ СИГНАЛА»;
##   4 «Видео» — *.ogv из user://videos и res://videos: VideoStreamPlayer в SubViewport (≤640×360);
##      каждый ПКМ — следующий файл, после последнего — снова «Помехи». Звук видео — 2D,
##      громкость по расстоянию до активной камеры. Нет файлов — подсказка с путём к папке.
## Камера ("camera") — не потребитель (проводит ток как обычный узел), объектив смотрит вдоль -Z.
## Номер канала не сохраняется (после загрузки — «Помехи»).

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const MAX_CAMS := 2
const RATE := 22050
const VIDEO_DIRS: Array[String] = ["user://videos", "res://videos"]
const VIDEO_MAX := Vector2i(640, 360)
const CHANNEL_NAMES: Array[String] = ["Помехи", "Настроечная таблица", "Камера", "Видео"]

const TV_BODY := Vector3(0.7, 0.45, 0.15)
const TV_SCREEN := Vector2(0.62, 0.62 * 9.0 / 16.0)
const MON_BODY := Vector3(0.5, 0.3, 0.03)
const MON_SCREEN := Vector2(0.47, 0.47 * 9.0 / 16.0)
const CAM_BODY := Vector3(0.1, 0.08, 0.14)

const NOISE_SHADER := """
shader_type spatial;
render_mode unshaded, fog_disabled;
// Помехи: крупное «зерно» 160×90, 24 кадра/с, бегущая полоса. Только ALU, без текстур.
float h(vec2 p) {
	p = fract(p * vec2(0.1031, 0.1030));
	p += dot(p, p.yx + 33.33);
	return fract((p.x + p.y) * p.x);
}
void fragment() {
	vec2 px = floor(UV * vec2(160.0, 90.0));
	float t = mod(floor(TIME * 24.0), 113.0);
	float n = h(px + vec2(t * 17.0, t * 31.0));
	float band = 0.8 + 0.2 * sin(UV.y * 30.0 - TIME * 6.0);
	ALBEDO = vec3(n * band * 1.4);
}
"""

const CARD_SHADER := """
shader_type spatial;
render_mode unshaded, fog_disabled;
// Настроечная таблица: 7 цветных полос, внизу шкала серого, по центру круг с перекрестьем.
const vec3 BARS[7] = vec3[7](vec3(0.75), vec3(0.75, 0.75, 0.0), vec3(0.0, 0.75, 0.75),
		vec3(0.0, 0.75, 0.0), vec3(0.75, 0.0, 0.75), vec3(0.75, 0.0, 0.0), vec3(0.0, 0.0, 0.75));
void fragment() {
	vec2 uv = UV;
	vec3 col;
	if (uv.y < 0.72) {
		col = BARS[clamp(int(uv.x * 7.0), 0, 6)];
	} else {
		col = vec3(floor(uv.x * 6.0) / 5.0);
	}
	vec2 p = (uv - 0.5) * vec2(16.0 / 9.0, 1.0);
	float d = length(p);
	float fw = fwidth(d) * 1.5 + 0.004;
	float ring = 1.0 - smoothstep(0.0, fw, abs(d - 0.36));
	float crs = (1.0 - step(fw, abs(p.x))) + (1.0 - step(fw, abs(p.y)));
	col = mix(col, vec3(1.0), clamp(ring + crs * step(d, 0.36), 0.0, 1.0));
	ALBEDO = col * 1.5;
}
"""

var kind := "tv"
var powered := false
var channel := 0

var _screen: MeshInstance3D
var _label: Label3D
var _audio: AudioStreamPlayer3D
var _t := 0.0 # таймер писка / проверок
var _check_t := 0.0
var _frame_t := 0.0

var _cam_src: Node3D
var _cam_vp: SubViewport
var _cam: Camera3D
var _cam_mat: StandardMaterial3D

var _video_files: Array[String] = []
var _video_idx := 0
var _vid_vp: SubViewport
var _vid: VideoStreamPlayer
var _vid_mat: StandardMaterial3D
var _vid_sized := false

static var _meshes := {}
static var _cam_users: Array[int] = [] # instance_id экранов с живым камерой-вьюпортом
static var _noise_mat: ShaderMaterial
static var _card_mat: ShaderMaterial
static var _off_mat: StandardMaterial3D
static var _blank_mat: StandardMaterial3D
static var _hiss: AudioStreamWAV
static var _beep: AudioStreamWAV


func setup(k: String) -> void:
	kind = k if k in ["tv", "monitor", "camera"] else "tv"
	add_to_group("props")
	set_meta("kind", kind)
	continuous_cd = true
	_shared_init()
	match kind:
		"camera":
			_build_camera()
		"monitor":
			_build_screen(MON_BODY, MON_SCREEN, 0.3)
			_build_monitor_stand()
		_:
			_build_screen(TV_BODY, TV_SCREEN, 0.2)
			_build_tv_stand()


func _ready() -> void:
	set_process(false)
	if kind != "camera":
		_apply()


func _exit_tree() -> void:
	_release_camera()


# --- построение ---

static func _shared_init() -> void:
	if _noise_mat != null:
		return
	_noise_mat = ShaderMaterial.new()
	_noise_mat.shader = Shader.new()
	_noise_mat.shader.code = NOISE_SHADER
	_card_mat = ShaderMaterial.new()
	_card_mat.shader = Shader.new()
	_card_mat.shader.code = CARD_SHADER
	# выключенный экран: почти чёрное стекло с бликом (отражения неба/зонда)
	_off_mat = StandardMaterial3D.new()
	_off_mat.albedo_color = Color(0.015, 0.016, 0.02)
	_off_mat.roughness = 0.08
	_off_mat.metallic_specular = 0.9
	_blank_mat = StandardMaterial3D.new()
	_blank_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_blank_mat.albedo_color = Color(0.05, 0.08, 0.3)
	_hiss = _make_hiss()
	_beep = _make_beep()


static func _make_hiss() -> AudioStreamWAV:
	var n := RATE # 1 с
	var data := PackedByteArray()
	data.resize(n * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var lp := 0.0
	for i in n:
		lp += (rng.randf_range(-1.0, 1.0) - lp) * 0.55 # мягче «белого» шума
		data.encode_s16(i * 2, int(lp * 9000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = n
	return w


static func _make_beep() -> AudioStreamWAV:
	var n := int(RATE * 0.25)
	var data := PackedByteArray()
	data.resize(n * 2)
	var fade := int(RATE * 0.005)
	for i in n:
		var env := minf(1.0, minf(float(i) / fade, float(n - 1 - i) / fade))
		data.encode_s16(i * 2, int(sin(TAU * 1000.0 * i / RATE) * env * 12000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.data = data
	return w


func _mesh(key: String, maker: Callable) -> Mesh:
	if not _meshes.has(key):
		_meshes[key] = maker.call()
	return _meshes[key]


func _add_mi(nm: String, m: Mesh, mat: Material, pos := Vector3.ZERO, range_base := Materials.RANGE_MEDIUM) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = nm
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = m
	mi.material_override = mat
	mi.position = pos
	Materials.lod(mi, range_base)
	add_child(mi)
	return mi


func _add_box_shape(size: Vector3, pos := Vector3.ZERO) -> void:
	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = size
	col.shape = bs
	col.position = pos
	add_child(col)


func _build_screen(body: Vector3, scr: Vector2, fill: float) -> void:
	Materials.setup_body(self, Materials.PLASTIC, body.x * body.y * body.z, fill)
	_add_mi("Mesh", _mesh(kind + "_body", func() -> Mesh: return Meshes.rounded_box(body)),
			Materials.material(Materials.PLASTIC, Color(0.1, 0.1, 0.11)))
	_screen = _add_mi("Screen", _mesh(kind + "_screen", func() -> Mesh:
			var q := QuadMesh.new()
			q.size = scr
			return q), _off_mat, Vector3(0, 0, body.z * 0.5 + 0.002))
	_screen.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_label = Label3D.new()
	_label.name = "ScreenText"
	_label.pixel_size = scr.x / 640.0
	_label.font_size = 40
	_label.outline_size = 8
	_label.modulate = Color(1, 1, 1)
	_label.double_sided = false
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_label.width = 600.0
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.position = Vector3(0, 0, body.z * 0.5 + 0.004)
	_label.visibility_range_end = Materials.RANGE_SMALL
	_label.visible = false
	add_child(_label)
	_add_box_shape(body)
	_audio = AudioStreamPlayer3D.new()
	_audio.name = "Audio"
	_audio.unit_size = 0.6
	_audio.max_distance = 10.0
	_audio.position = _screen.position
	add_child(_audio)


func _build_tv_stand() -> void:
	var y0 := -TV_BODY.y * 0.5
	var stand := Materials.shared_material(Materials.METAL, Color(0.2, 0.2, 0.22))
	_add_mi("Neck", _mesh("tv_neck", func() -> Mesh: return Meshes.rounded_box(Vector3(0.06, 0.12, 0.06))),
			stand, Vector3(0, y0 - 0.06, 0))
	_add_mi("Foot", _mesh("tv_foot", func() -> Mesh: return Meshes.rounded_box(Vector3(0.36, 0.02, 0.2))),
			stand, Vector3(0, y0 - 0.13, 0))
	_add_box_shape(Vector3(0.06, 0.12, 0.06), Vector3(0, y0 - 0.06, 0))
	_add_box_shape(Vector3(0.36, 0.02, 0.2), Vector3(0, y0 - 0.13, 0))


func _build_monitor_stand() -> void:
	var y0 := -MON_BODY.y * 0.5
	var stand := Materials.shared_material(Materials.METAL, Color(0.25, 0.25, 0.27))
	_add_mi("Neck", _mesh("mon_neck", func() -> Mesh: return Meshes.rounded_box(Vector3(0.03, 0.15, 0.03))),
			stand, Vector3(0, y0 - 0.06, -0.03))
	_add_mi("Foot", _mesh("mon_foot", func() -> Mesh: return Meshes.rounded_box(Vector3(0.2, 0.015, 0.14))),
			stand, Vector3(0, y0 - 0.1425, -0.03))
	_add_box_shape(Vector3(0.03, 0.15, 0.03), Vector3(0, y0 - 0.06, -0.03))
	_add_box_shape(Vector3(0.2, 0.015, 0.14), Vector3(0, y0 - 0.1425, -0.03))


func _build_camera() -> void:
	Materials.setup_body(self, Materials.PLASTIC, CAM_BODY.x * CAM_BODY.y * CAM_BODY.z, 0.5)
	_add_mi("Mesh", _mesh("cam_body", func() -> Mesh: return Meshes.rounded_box(CAM_BODY)),
			Materials.material(Materials.PLASTIC, Color(0.18, 0.18, 0.2)), Vector3.ZERO, Materials.RANGE_SMALL)
	# объектив вдоль -Z: цилиндр (ось Y) повёрнут на 90° вокруг X
	var lens := _add_mi("Lens", _mesh("cam_lens", func() -> Mesh: return Meshes.cylinder(0.03, 0.03, 0.05, 14, 1)),
			Materials.shared_material(Materials.METAL, Color(0.05, 0.05, 0.06)),
			Vector3(0, 0, -CAM_BODY.z * 0.5 - 0.02), Materials.RANGE_SMALL)
	lens.rotation = Vector3(PI * 0.5, 0, 0)
	var glass := StandardMaterial3D.new()
	glass.albedo_color = Color(0.1, 0.15, 0.3)
	glass.roughness = 0.05
	glass.metallic_specular = 1.0
	var g := _add_mi("Glass", _mesh("cam_glass", func() -> Mesh: return Meshes.cylinder(0.024, 0.024, 0.004, 14, 1)),
			glass, Vector3(0, 0, -CAM_BODY.z * 0.5 - 0.046), Materials.RANGE_SMALL)
	g.rotation = Vector3(PI * 0.5, 0, 0)
	var red := StandardMaterial3D.new()
	red.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	red.albedo_color = Color(1.0, 0.1, 0.05)
	var led := _add_mi("Led", _mesh("cam_led", func() -> Mesh: return Meshes.sphere(0.008, 8, 4)),
			red, Vector3(0.032, CAM_BODY.y * 0.5 - 0.015, -CAM_BODY.z * 0.5 - 0.002), Materials.RANGE_SMALL)
	led.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_add_box_shape(CAM_BODY + Vector3(0, 0, 0.05), Vector3(0, 0, -0.025))


# --- сеть и каналы ---

func set_powered(p: bool) -> void:
	if kind == "camera" or powered == p:
		return
	powered = p
	_apply()


func toggle() -> String:
	if kind == "camera":
		return "Камера: соедините проводом с телевизором/монитором, на нём — канал «Камера»"
	if channel == 3 and _video_idx + 1 < _video_files.size():
		_video_idx += 1
	else:
		channel = (channel + 1) % CHANNEL_NAMES.size()
		_video_idx = 0
	var s := get_tree().get_first_node_in_group("sfx")
	if s:
		s.play("grab", global_position, 0.5)
	_apply()
	var text := "Канал %d: %s" % [channel + 1, CHANNEL_NAMES[channel]]
	match channel:
		2:
			if _find_camera() == null:
				text += " — подключите камеру проводом"
		3:
			if _video_files.is_empty():
				text += " — положите .ogv в " + videos_dir()
			else:
				text += " — %s (%d/%d)" % [_video_files[_video_idx].get_file(), _video_idx + 1, _video_files.size()]
	if not powered:
		text += " (нет питания)"
	return text


## Путь к папке видео на диске (создаётся при первом обращении).
static func videos_dir() -> String:
	var dir := OS.get_user_data_dir().path_join("videos")
	if not DirAccess.dir_exists_absolute(dir):
		DirAccess.make_dir_recursive_absolute(dir)
	return dir


static func scan_videos() -> Array[String]:
	videos_dir()
	var out: Array[String] = []
	for d in VIDEO_DIRS:
		if not DirAccess.dir_exists_absolute(d):
			continue
		var files := DirAccess.get_files_at(d)
		files.sort()
		for f in files:
			f = f.trim_suffix(".remap").trim_suffix(".import")
			var p := d.path_join(f)
			if f.get_extension().to_lower() == "ogv" and not out.has(p):
				out.append(p)
	return out


func _apply() -> void:
	if _screen == null:
		return
	_label.visible = false
	if not powered or channel != 2:
		_release_camera()
		_cam_src = null
	if not powered or channel != 3:
		_free_video()
	if not powered:
		_screen.material_override = _off_mat
		_audio.stop()
		set_process(false)
		return
	_t = 0.0
	_check_t = 0.0
	match channel:
		0:
			_screen.material_override = _noise_mat
			_play(_hiss, -22.0)
		1:
			_screen.material_override = _card_mat
			_audio.stop()
		2:
			_audio.stop()
			if _cam_vp == null:
				_show_text("НЕТ СИГНАЛА")
		3:
			_audio.stop()
			_start_video()
	set_process(true)


func _play(stream: AudioStream, db: float) -> void:
	var vol := 1.0
	var st: Node = get_tree().get_first_node_in_group("settings") if is_inside_tree() else null
	if st:
		vol = float(st.get_value("sfx_volume"))
	if vol <= 0.001:
		_audio.stop()
		return
	_audio.volume_db = db + linear_to_db(vol)
	if _audio.stream != stream or not _audio.playing:
		_audio.stream = stream
		_audio.play()


func _show_text(t: String) -> void:
	_screen.material_override = _blank_mat
	_label.text = t
	_label.visible = true


func _process(delta: float) -> void:
	match channel:
		1:
			_t -= delta
			if _t <= 0.0:
				_t = 2.0
				_play(_beep, -16.0)
		2:
			_process_camera(delta)
		3:
			_process_video()


# --- канал «Камера» ---

## Первый предмет "camera", соединённый с экраном проводом напрямую.
func _find_camera() -> Node3D:
	var pw: Node = get_tree().get_first_node_in_group("power") if is_inside_tree() else null
	if pw == null:
		return null
	for w in pw.wires():
		var other: Variant = w.b if w.a == self else (w.a if w.b == self else null)
		if other != null and is_instance_valid(other) and not (other as Node).is_queued_for_deletion() \
				and str((other as Node).get_meta("kind", "")) == "camera":
			return other
	return null


static func _phone() -> bool:
	return Materials.small_shadow_off


func _process_camera(delta: float) -> void:
	_check_t -= delta
	if _check_t <= 0.0:
		_check_t = 0.5
		var src := _find_camera()
		# освобождённая камера сравнивается с null как равная — проверяем явно, иначе слот камеры
		# (их всего два) остаётся занятым после её удаления
		if src != _cam_src or (_cam_vp != null and not is_instance_valid(_cam_src)):
			_cam_src = src
			_release_camera()
		if src == null:
			_show_text("НЕТ СИГНАЛА\nподключите камеру проводом")
		elif _cam_vp == null:
			if _cam_users.size() < MAX_CAMS:
				_make_camera_vp()
			else:
				_show_text("НЕТ СИГНАЛА\n(не больше %d камер одновременно)" % MAX_CAMS)
	if _cam_vp == null or not is_instance_valid(_cam_src):
		return
	_frame_t -= delta
	if _frame_t <= 0.0:
		_frame_t = maxf(_frame_t + (0.1 if _phone() else 1.0 / 15.0), 0.0)
		_cam.global_transform = _cam_src.global_transform.orthonormalized().translated_local(Vector3(0, 0, -0.07))
		_cam_vp.render_target_update_mode = SubViewport.UPDATE_ONCE


func _make_camera_vp() -> void:
	_cam_users.append(get_instance_id())
	_cam_vp = SubViewport.new()
	_cam_vp.name = "CameraView"
	_cam_vp.size = Vector2i(192, 108) if _phone() else Vector2i(256, 144)
	_cam_vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	_cam_vp.msaa_3d = Viewport.MSAA_DISABLED
	_cam_vp.positional_shadow_atlas_size = 0
	_cam_vp.audio_listener_enable_3d = false
	_cam = Camera3D.new()
	_cam.near = 0.03
	_cam.far = 60.0
	_cam.fov = 60.0
	_cam_vp.add_child(_cam)
	add_child(_cam_vp)
	_cam.current = true
	if _cam_mat == null:
		_cam_mat = StandardMaterial3D.new()
		_cam_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_cam_mat.albedo_color = Color(1.3, 1.3, 1.3)
	_cam_mat.albedo_texture = _cam_vp.get_texture()
	_screen.material_override = _cam_mat
	_label.visible = false
	_frame_t = 0.0


func _release_camera() -> void:
	_cam_users.erase(get_instance_id())
	if _cam_vp:
		if _cam_mat:
			_cam_mat.albedo_texture = null
		_cam_vp.queue_free()
		_cam_vp = null
		_cam = null


# --- канал «Видео» ---

func _start_video() -> void:
	_video_files = scan_videos()
	if _video_files.is_empty():
		_free_video()
		_show_text("Положите .ogv в папку\nuser://videos")
		return
	_video_idx = clampi(_video_idx, 0, _video_files.size() - 1)
	_free_video()
	var path := _video_files[_video_idx]
	var stream: VideoStream
	if path.begins_with("res://"):
		stream = load(path) as VideoStream
	else:
		var th := VideoStreamTheora.new()
		th.file = path
		stream = th
	if stream == null:
		_show_text("Не удалось открыть\n" + path.get_file())
		return
	_vid_vp = SubViewport.new()
	_vid_vp.name = "VideoView"
	_vid_vp.size = VIDEO_MAX
	_vid_vp.disable_3d = true
	_vid_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vid = VideoStreamPlayer.new()
	_vid.stream = stream
	_vid.expand = true
	_vid.size = Vector2(VIDEO_MAX)
	_vid.volume_db = -80.0
	_vid.finished.connect(_vid.play) # по кругу
	_vid_vp.add_child(_vid)
	add_child(_vid_vp)
	_vid.play()
	_vid_sized = false
	if _vid_mat == null:
		_vid_mat = StandardMaterial3D.new()
		_vid_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_vid_mat.albedo_color = Color(1.3, 1.3, 1.3)
	_vid_mat.albedo_texture = _vid_vp.get_texture()
	_screen.material_override = _vid_mat
	_label.visible = false


func _free_video() -> void:
	if _vid_vp:
		if _vid_mat:
			_vid_mat.albedo_texture = null
		_vid.stop()
		_vid_vp.queue_free()
		_vid_vp = null
		_vid = null


func _process_video() -> void:
	if _vid == null:
		return
	if not _vid_sized:
		var tex := _vid.get_video_texture()
		if tex and tex.get_width() > 0:
			_vid_sized = true
			var sz := Vector2(tex.get_size())
			var k := minf(1.0, minf(VIDEO_MAX.x / sz.x, VIDEO_MAX.y / sz.y))
			var vs := Vector2i(maxi(int(sz.x * k), 16), maxi(int(sz.y * k), 16))
			_vid_vp.size = vs
			_vid.size = Vector2(vs)
	# звук видео 2D: тише с расстоянием до активной камеры игрока
	var cam := get_viewport().get_camera_3d()
	var vol := 1.0
	var st := get_tree().get_first_node_in_group("settings")
	if st:
		vol = float(st.get_value("sfx_volume"))
	var d := cam.global_position.distance_to(global_position) if cam else 2.0
	var g := clampf(1.5 / maxf(d, 1.5), 0.0, 1.0) * vol
	if d > 12.0:
		g = 0.0
	_vid.volume_db = linear_to_db(maxf(g, 0.0001))

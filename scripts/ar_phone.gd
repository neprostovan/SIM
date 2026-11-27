extends Node
## «Лёгкий» AR для телефона без ARCore:
## фон — задняя камера (CameraServer), ориентация — гироскоп + датчик гравитации.
## Позиция телефона не отслеживается (3DoF): пол виртуальный, на высоте `height` под камерой.

signal info(text: String)

const BG_SHADER := """
shader_type canvas_item;
uniform int mode = 0; // 0 — RGB, 1 — отдельные Y и CbCr
uniform sampler2D tex_rgb : filter_linear;
uniform sampler2D tex_y : filter_linear;
uniform sampler2D tex_cbcr : filter_linear;
uniform int rot = 0; // поворот кадра шагами по 90°
uniform bool mirror = false;
uniform vec2 screen_size = vec2(1280.0, 720.0);
uniform vec2 tex_size = vec2(1280.0, 720.0);

void fragment() {
	vec2 uv = UV - 0.5;
	// кадр заполняет экран целиком (лишнее обрезается)
	vec2 ts = (rot == 1 || rot == 3) ? tex_size.yx : tex_size;
	float sa = screen_size.x / screen_size.y;
	float ta = ts.x / ts.y;
	if (sa > ta) { uv.y *= ta / sa; } else { uv.x *= sa / ta; }
	if (rot == 1) { uv = vec2(uv.y, -uv.x); }
	else if (rot == 2) { uv = -uv; }
	else if (rot == 3) { uv = vec2(-uv.y, uv.x); }
	if (mirror) { uv.x = -uv.x; }
	uv += 0.5;
	vec3 c;
	if (mode == 1) {
		float y = texture(tex_y, uv).r;
		vec2 cbcr = texture(tex_cbcr, uv).rg - 0.5;
		c = vec3(y + 1.402 * cbcr.y, y - 0.344 * cbcr.x - 0.714 * cbcr.y, y + 1.772 * cbcr.x);
	} else {
		c = texture(tex_rgb, uv).rgb;
	}
	COLOR = vec4(c, 1.0);
}
"""

const TILT_CORRECTION := 0.02 # насколько быстро гравитация гасит дрейф гироскопа
const MAX_FEED_WIDTH := 1920

var camera: Camera3D
var height := 1.3
var yaw_offset := 0.0
var pitch_offset := 0.0 # только для ПК, где нет датчиков
var bg_rotation := 0
## false — только ориентация по датчикам (VR в телефоне): без фона камеры и без запроса разрешения.
var use_camera_feed := true

var _orientation := Basis()
var _sensors_ready := false
var _gravity_sign := 1.0
var _gyro_sign := 1.0
var _gyro_score := 0
var _gyro_decided := false
var _prev_gravity := Vector3.ZERO
var _last_usec := 0

var _feed: CameraFeed
var _bg_layer: CanvasLayer
var _bg_rect: ColorRect
var _bg_mat: ShaderMaterial
var _tex_rgb: CameraTexture
var _tex_y: CameraTexture
var _tex_cbcr: CameraTexture


func _ready() -> void:
	_last_usec = Time.get_ticks_usec()
	if not use_camera_feed:
		return
	_bg_layer = CanvasLayer.new()
	_bg_layer.layer = -1 # ниже 3D: Environment.BG_CANVAS рисует его фоном
	add_child(_bg_layer)
	_bg_rect = ColorRect.new()
	_bg_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bg_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_bg_rect.color = Color.BLACK
	_bg_layer.add_child(_bg_rect)
	var sh := Shader.new()
	sh.code = BG_SHADER
	_bg_mat = ShaderMaterial.new()
	_bg_mat.shader = sh

	_start.call_deferred() # чтобы HUD успел подписаться на info


func _start() -> void:
	if not is_inside_tree():
		return # AR выключили в том же кадре — камеру не включаем
	if OS.get_name() == "Android" and not OS.request_permission("android.permission.CAMERA"):
		get_tree().on_request_permissions_result.connect(_on_permission)
		info.emit("Разрешите доступ к камере")
		return
	_start_camera()


func _exit_tree() -> void:
	if not use_camera_feed:
		return # камеру не трогали — и мониторинг не выключаем
	# отписываемся до выключения мониторинга: camera_feeds_updated не должен снова выбрать камеру
	if CameraServer.camera_feeds_updated.is_connected(_pick_feed):
		CameraServer.camera_feeds_updated.disconnect(_pick_feed)
	var tree := get_tree()
	if tree and tree.on_request_permissions_result.is_connected(_on_permission):
		tree.on_request_permissions_result.disconnect(_on_permission)
	if _feed:
		if _feed.format_changed.is_connected(_setup_textures):
			_feed.format_changed.disconnect(_setup_textures)
		_feed.feed_is_active = false
		_feed = null
	CameraServer.monitoring_feeds = false


func _process(_delta: float) -> void:
	# реальное время, а не масштабированное (замедление не должно тормозить взгляд)
	var now := Time.get_ticks_usec()
	var dt := (now - _last_usec) / 1000000.0
	_last_usec = now
	_update_orientation(dt)
	if camera:
		camera.basis = Basis(Vector3.UP, yaw_offset) * _orientation * Basis(Vector3.RIGHT, pitch_offset)
	_update_background_size()


## Поворот пальцем: на телефоне подгоняет направление, на ПК заменяет датчики.
func manual_look(amount: Vector2) -> void:
	yaw_offset -= amount.x
	if not _sensors_ready:
		pitch_offset = clampf(pitch_offset - amount.y, -1.5, 1.5)


## Считать текущее направление телефона «вперёд».
func recenter() -> void:
	var f := -(_orientation.z)
	yaw_offset = -atan2(-f.x, -f.z)


func cycle_bg_rotation() -> void:
	if _bg_mat == null:
		return
	bg_rotation = (bg_rotation + 1) % 4
	_bg_mat.set_shader_parameter("rot", bg_rotation)


# --- Ориентация ---

func _update_orientation(dt: float) -> void:
	var g := Input.get_gravity()
	if g.length() < 0.5:
		return # датчиков нет (ПК)

	if not _sensors_ready:
		# Godot отдаёт гравитацию «вниз»; переворачиваем, только если явно смотрит вверх
		# у телефона, который держат вертикально (на случай нестандартных прошивок)
		if absf(g.y) < 0.3 * g.length():
			return # телефон лежит — ждём, пока поднимут
		_gravity_sign = -1.0 if g.y > 0.5 * g.length() else 1.0
		_sensors_ready = true
		_prev_gravity = g
		_align_to_gravity(g * _gravity_sign, 1.0)
		return

	var w := Input.get_gyroscope()
	_detect_gyro_sign(g, w, dt)
	if w.length() > 0.0001:
		_orientation = _orientation * Basis(w.normalized(), w.length() * dt * _gyro_sign)
	_align_to_gravity(g * _gravity_sign, TILT_CORRECTION)
	_orientation = _orientation.orthonormalized()


## Поворачивает оценку так, чтобы измеренная гравитация смотрела вниз мира.
func _align_to_gravity(g_device: Vector3, k: float) -> void:
	var v := (_orientation * g_device).normalized()
	var axis := v.cross(Vector3.DOWN)
	var s := axis.length()
	if s < 0.00001:
		return
	var angle := atan2(s, v.dot(Vector3.DOWN))
	_orientation = Basis(axis / s, angle * k) * _orientation


## Знак гироскопа на разных устройствах/версиях может отличаться — проверяем его сами:
## вектор гравитации в системе телефона должен меняться как g × ω.
func _detect_gyro_sign(g: Vector3, w: Vector3, dt: float) -> void:
	if _gyro_decided or dt <= 0.0:
		_prev_gravity = g
		return
	if w.length() > 0.6:
		var dg := (g - _prev_gravity) / dt
		var predicted := g.cross(w)
		var d := dg.dot(predicted)
		if absf(d) > 0.5:
			_gyro_score += 1 if d > 0.0 else -1
		if absi(_gyro_score) >= 20:
			_gyro_sign = 1.0 if _gyro_score > 0 else -1.0
			_gyro_decided = true
	_prev_gravity = g


# --- Камера ---

func _on_permission(permission: String, granted: bool) -> void:
	if permission != "android.permission.CAMERA" or not is_inside_tree():
		return
	if granted:
		_start_camera()
	else:
		info.emit("Без камеры AR не работает")


func _start_camera() -> void:
	if not CameraServer.camera_feeds_updated.is_connected(_pick_feed):
		CameraServer.camera_feeds_updated.connect(_pick_feed)
	CameraServer.monitoring_feeds = true
	_pick_feed()


func _pick_feed() -> void:
	if _feed or not is_inside_tree():
		return
	var best: CameraFeed = null
	for f in CameraServer.feeds():
		if f.get_position() == CameraFeed.FEED_BACK:
			best = f
			break
	if best == null and CameraServer.get_feed_count() > 0:
		best = CameraServer.get_feed(0)
	if best == null:
		info.emit("Камера не найдена")
		return
	_feed = best
	_select_format()
	_feed.format_changed.connect(_setup_textures)
	_feed.feed_is_active = true
	_setup_textures()
	_bg_mat.set_shader_parameter("mirror", _feed.get_position() == CameraFeed.FEED_FRONT)
	_bg_rect.material = _bg_mat
	info.emit("Камера: %s" % _feed.get_name())


## Выбираем самый крупный формат не шире MAX_FEED_WIDTH.
func _select_format() -> void:
	var formats := _feed.get_formats()
	var best_index := -1
	var best_w := 0
	for i in formats.size():
		var w: int = formats[i].get("width", 0)
		if w <= MAX_FEED_WIDTH and w > best_w:
			best_w = w
			best_index = i
	if best_index >= 0:
		_feed.set_format(best_index, {})


func _setup_textures() -> void:
	_tex_rgb = _make_tex(CameraServer.FEED_RGBA_IMAGE)
	_tex_y = _make_tex(CameraServer.FEED_Y_IMAGE)
	_tex_cbcr = _make_tex(CameraServer.FEED_CBCR_IMAGE)
	_bg_mat.set_shader_parameter("tex_rgb", _tex_rgb)
	_bg_mat.set_shader_parameter("tex_y", _tex_y)
	_bg_mat.set_shader_parameter("tex_cbcr", _tex_cbcr)


func _make_tex(which: CameraServer.FeedImage) -> CameraTexture:
	var t := CameraTexture.new()
	t.camera_feed_id = _feed.get_id()
	t.which_feed = which
	t.camera_is_active = true
	return t


func _update_background_size() -> void:
	if _feed == null:
		return
	var sep := _feed.get_datatype() == CameraFeed.FEED_YCBCR_SEP
	_bg_mat.set_shader_parameter("mode", 1 if sep else 0)
	var tex := _tex_y if sep else _tex_rgb
	if tex and tex.get_width() > 0:
		_bg_mat.set_shader_parameter("tex_size", Vector2(tex.get_size()))
	_bg_mat.set_shader_parameter("screen_size", _bg_rect.get_viewport_rect().size)

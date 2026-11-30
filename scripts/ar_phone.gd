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

## Постоянная времени, с которой гравитация гасит дрейф наклона гироскопа. В секундах, а не
## «доля за кадр»: иначе при 30 к/с поправка вдвое медленнее, чем при 60 (≈ прежние 0.02 на 60 к/с).
const TILT_TAU := 0.8
## Без гироскопа наклон ведёт сама гравитация: поправка быстрая, она же сглаживает шум датчика.
const TILT_TAU_NO_GYRO := 0.12
const ACCEL_TAU := 0.15 # сглаживание акселерометра, когда датчика гравитации нет
## Пауза между кадрами дольше этой — приложение сворачивали: гироскоп за это время
## интегрировать нельзя (взгляд улетит), наклон берём заново из гравитации.
const RESUME_GAP := 0.5
## cos угла между ожидаемой и измеренной гравитацией, меньше которого это уже не дрейф,
## а смена системы координат датчиков (экран перевернулся на 180°) — исправляем сразу.
const FLIP_DOT := 0.3
## Оценка смещения нуля гироскопа (оно и даёт медленный уход взгляда вбок):
## учимся, только когда телефон неподвижен STILL_TIME подряд.
const STILL_RATE := 0.02 # рад/с (~1.1°/с)
const STILL_TIME := 1.5
const STILL_TILT := 0.0175 # рад: гравитация за окно не ушла больше чем на 1°
const BIAS_MAX := 0.03 # больше — это не смещение нуля, а движение
const NO_GYRO_NOTICE := 3.0
const NO_FEED_NOTICE := 2.0
const CAMERA_PERMISSION := "android.permission.CAMERA"
const MAX_FEED_WIDTH := 1920

var camera: Camera3D
var height := 1.3
var yaw_offset := 0.0
var pitch_offset := 0.0 # только для ПК, где нет датчиков
var bg_rotation := 0
## false — только ориентация по датчикам (VR в телефоне): без фона камеры и без запроса разрешения.
var use_camera_feed := true
## Упреждение взгляда по угловой скорости, с: компенсирует задержку «датчик → экран».
## Работает только без фона камеры (VR): в AR кадр камеры сам запаздывает, и упреждение
## лишь увеличило бы расхождение предметов с фоном.
var predict_time := 0.016

var _orientation := Basis()
var _sensors_ready := false
var _gravity_sign := 1.0
var _gyro_sign := 1.0
var _gyro_score := 0
var _gyro_decided := false
var _prev_gravity := Vector3.ZERO
var _last_usec := 0
var _resync := false # после паузы приложения: наклон заново из гравитации
var _rate := Vector3.ZERO # угловая скорость в осях телефона (знак и смещение нуля уже учтены)
var _gyro_seen := false # гироскоп хоть раз отдал не ноль
var _no_gyro_t := 0.0
var _gyro_bias := Vector3.ZERO
var _still_t := 0.0
var _still_sum := Vector3.ZERO
var _still_n := 0
var _still_g := Vector3.ZERO
var _accel_lp := Vector3.ZERO
var _camera_started := false
var _no_feed_t := -1.0 # >= 0 — ждём появления камеры, потом сообщаем, что её нет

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
	if OS.get_name() == "Android" and not OS.request_permission(CAMERA_PERMISSION):
		if not get_tree().on_request_permissions_result.is_connected(_on_permission):
			get_tree().on_request_permissions_result.connect(_on_permission)
		info.emit("Разрешите доступ к камере")
		return
	_start_camera()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_RESUMED:
		_resync = true
		if use_camera_feed and is_inside_tree():
			_resume_camera.call_deferred()


## Возврат в приложение: камеру могли разрешить в настройках системы (после отказа «навсегда»
## ответ на запрос не приходит), а включённый поток система могла остановить.
func _resume_camera() -> void:
	if not is_inside_tree() or _bg_mat == null:
		return
	if _feed == null:
		if not _camera_started and OS.get_name() == "Android" \
				and CAMERA_PERMISSION in OS.get_granted_permissions():
			_start_camera()
	elif not _feed.feed_is_active:
		_feed.feed_is_active = true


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
	var gap := dt > RESUME_GAP
	if gap:
		_resync = true
	_update_orientation(dt)
	if camera:
		var view := _orientation
		if not use_camera_feed and predict_time > 0.0:
			var speed := _rate.length()
			if speed > 0.0001:
				view = view * Basis(_rate / speed, speed * predict_time)
		camera.basis = Basis(Vector3.UP, yaw_offset) * view * Basis(Vector3.RIGHT, pitch_offset)
	_update_background_size()
	if _no_feed_t >= 0.0 and not gap:
		# камеры на Android появляются в списке не сразу — «не найдена» говорим, только подождав
		_no_feed_t += dt
		if _feed != null:
			_no_feed_t = -1.0
		elif _no_feed_t >= NO_FEED_NOTICE:
			_no_feed_t = -1.0
			info.emit("Камера не найдена: фон чёрный")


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
	_rate = Vector3.ZERO
	var g := _read_gravity(dt)
	if g.length() < 0.5:
		return # датчиков нет (ПК) или они временно молчат — держим последнюю ориентацию

	if not _sensors_ready:
		# Godot отдаёт гравитацию «вниз»; переворачиваем, только если явно смотрит вверх
		# у телефона, который держат вертикально (на случай нестандартных прошивок)
		if absf(g.y) < 0.3 * g.length():
			return # телефон лежит — ждём, пока поднимут
		_gravity_sign = -1.0 if g.y > 0.5 * g.length() else 1.0
		_sensors_ready = true
		_resync = false
		_prev_gravity = g
		_align_to_gravity(g * _gravity_sign, 1.0)
		return

	var gs := g * _gravity_sign
	if _resync:
		# приложение было свёрнуто: что делал телефон, неизвестно. Направление «вперёд»
		# сохраняем, наклон берём из гравитации (и заодно проверяем переворот экрана).
		_resync = false
		_prev_gravity = g
		_reset_still(g)
		_snap_to_gravity(gs)
		return

	var w := Input.get_gyroscope()
	_detect_gyro_sign(g, w, dt)
	if not _gyro_seen:
		if w != Vector3.ZERO:
			_gyro_seen = true
		elif _no_gyro_t >= 0.0:
			_no_gyro_t += dt
			if _no_gyro_t >= NO_GYRO_NOTICE:
				_no_gyro_t = -1.0 # сообщаем один раз
				info.emit("Гироскопа нет: наклон по акселерометру, поворот — пальцем")
	if _gyro_seen:
		_learn_gyro_bias(g, w, dt)
		var rate := w - _gyro_bias
		var speed := rate.length()
		if speed > 0.0001:
			_orientation = _orientation * Basis(rate / speed, speed * dt * _gyro_sign)
			_rate = rate * _gyro_sign

	if (_orientation * gs).normalized().dot(Vector3.DOWN) < FLIP_DOT:
		_snap_to_gravity(gs)
	else:
		var tau := TILT_TAU if _gyro_seen else TILT_TAU_NO_GYRO
		_align_to_gravity(gs, 1.0 - exp(-dt / tau))
	_orientation = _orientation.orthonormalized()


## Гравитация в осях телефона. Отдельного датчика гравитации может не быть (обычно вместе
## с гироскопом) — тогда берём сглаженный акселерометр: в покое он показывает то же самое.
func _read_gravity(dt: float) -> Vector3:
	var g := Input.get_gravity()
	if g.length() >= 0.5:
		return g
	var a := Input.get_accelerometer()
	if a.length() < 0.5:
		return Vector3.ZERO
	if _accel_lp == Vector3.ZERO or _resync or dt <= 0.0:
		_accel_lp = a
	else:
		_accel_lp = _accel_lp.lerp(a, 1.0 - exp(-dt / ACCEL_TAU))
	return _accel_lp


## Большое расхождение с гравитацией — не дрейф. Обычная причина: экран перевернулся на 180°
## (ориентация «альбомная по датчику»), и Android стал отдавать датчики в новых осях экрана:
## X и Y сменили знак. Тогда доворачиваем оценку вокруг оси взгляда — направление взгляда
## не меняется, и картинка не «переваливается» секунду через бок. Иначе — просто выравниваем.
func _snap_to_gravity(g_device: Vector3) -> void:
	if (_orientation * g_device).normalized().dot(Vector3.DOWN) < FLIP_DOT:
		var flipped := _orientation * Basis(Vector3.BACK, PI)
		if (flipped * g_device).normalized().dot(Vector3.DOWN) > 0.8:
			_orientation = flipped
	_align_to_gravity(g_device, 1.0)
	_orientation = _orientation.orthonormalized()


## Смещение нуля гироскопа: пока телефон неподвижен (скорость мала и гравитация не уходит),
## среднее показание — это и есть смещение. Вычитаем его, и взгляд перестаёт медленно уплывать.
func _learn_gyro_bias(g: Vector3, w: Vector3, dt: float) -> void:
	if w.length() > STILL_RATE or _still_g == Vector3.ZERO \
			or g.normalized().angle_to(_still_g) > STILL_TILT:
		_reset_still(g)
		return
	_still_t += dt
	_still_sum += w
	_still_n += 1
	if _still_t >= STILL_TIME:
		# наполовину к новому среднему: одно неудачное окно (очень медленный поворот) не испортит оценку
		_gyro_bias = _gyro_bias.lerp(_still_sum / _still_n, 0.5).limit_length(BIAS_MAX)
		_reset_still(g)


func _reset_still(g: Vector3) -> void:
	_still_t = 0.0
	_still_sum = Vector3.ZERO
	_still_n = 0
	_still_g = g.normalized()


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
	if permission != CAMERA_PERMISSION or not is_inside_tree():
		return
	if granted:
		_start_camera()
	else:
		# взгляд по датчикам и сцена работают и без камеры — только фон остаётся чёрным;
		# после разрешения в настройках камера включится сама при возврате в приложение
		info.emit("Нет доступа к камере: фон чёрный. Разрешите камеру в настройках приложения")


func _start_camera() -> void:
	_camera_started = true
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
		if _no_feed_t < 0.0:
			_no_feed_t = 0.0 # сообщит _process, если камера так и не появится
		return
	_no_feed_t = -1.0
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

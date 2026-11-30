extends Node
## «VR в телефоне» (картонная гарнитура типа Cardboard): стереопара на одном экране.
## Две SubViewport (по половине экрана) видят тот же World3D, что и игрок; их камеры
## повторяют камеру игрока со сдвигом на половину IPD. Каждое изображение проходит
## простое бочкообразное искажение под линзы гарнитуры.
## Ориентацию камеры игрока задаёт ar_phone.gd (без фона камеры) — здесь её не трогаем.
## Ввод: тап — действие (player.vr_action), тап двумя пальцами / «Назад» Android — выход.

const IPD := 0.064
const EYE_FOV := 80.0
const DIVIDER_W := 6.0
const RETICLE_R := 14.0
## Расстояние между центрами линз гарнитуры, м (Cardboard и большинство клонов — 60–64 мм).
const LENS_SEPARATION := 0.062
const MAX_CENTER_SHIFT := 0.15 # предел сдвига центра картинки, доля ширины половины экрана
const GAZE_RANGE := 30.0
const GAZE_MIN_DIST := 0.4 # ближе прицел не сводим: сильное сведение глаз утомляет
const DEPTH_TAU := 0.15 # прицел меняет глубину плавно, а не скачком с предмета на предмет

const LENS_SHADER := """
shader_type canvas_item;
uniform bool enabled = true;
uniform float k1 = 0.22;
uniform float k2 = 0.05;
uniform float aspect = 1.0; // ширина / высота картинки одного глаза
uniform float center = 0.0; // где на половине экрана ось линзы (-1..1 по ширине, 0 — середина)

void fragment() {
	// центр кадра ставим под ось линзы, искажение считаем от неё же
	vec2 c = UV * 2.0 - 1.0;
	c.x -= center;
	if (enabled) {
		vec2 p = vec2(c.x * aspect, c.y);
		float r2 = dot(p, p);
		c *= 1.0 + k1 * r2 + k2 * r2 * r2;
	}
	vec2 uv = c * 0.5 + 0.5;
	if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) {
		COLOR = vec4(0.0, 0.0, 0.0, 1.0);
	} else {
		COLOR = vec4(texture(TEXTURE, uv).rgb, 1.0);
	}
}
"""

signal exit_requested

## Камера игрока, за которой следуют глаза.
var source: Camera3D
## Искажение линз (выключить — для гарнитур без линз или для отладки на ПК).
var lens_enabled := true:
	set(v):
		lens_enabled = v
		for m in _lens_mats:
			m.set_shader_parameter("enabled", v)
var k1 := 0.22:
	set(v):
		k1 = v
		for m in _lens_mats:
			m.set_shader_parameter("k1", v)
## Расстояние между центрами линз, м. Центр картинки каждого глаза ставится под свою линзу:
## на широком телефоне половины экрана шире, чем расстояние между линзами, и без сдвига
## глазам пришлось бы расходиться в стороны (двоение, усталость). 0 — не сдвигать.
var lens_separation := LENS_SEPARATION:
	set(v):
		lens_separation = v
		if is_inside_tree() and not _lens_mats.is_empty():
			_layout()
## На телефоне ввод идёт касаниями; на ПК (для проверки) — мышью.
var touch_mode := true

var _layer: CanvasLayer
var _views: Array[SubViewport] = []
var _eyes: Array[Camera3D] = []
var _rects: Array[TextureRect] = []
var _reticles: Array[Reticle] = []
var _divider: ColorRect
var _lens_mats: Array[ShaderMaterial] = [] # по материалу на глаз: центр линзы у них зеркальный
var _center_shift := 0.0 # сдвиг центра картинки к середине экрана, в единицах холста
var _half := Vector2.ONE
var _inv_depth := 0.0 # 1 / расстояние до того, на что смотрит прицел (0 — даль), сглаженное
var _inv_depth_target := 0.0
var _last_usec := 0
var _prev_disable_3d := false
var _prev_quit_on_back := true
var _touches := {}
var _multi := false


## Прицел-кольцо в центре глаза: заполняется по мере взгляда-таймера.
class Reticle extends Control:
	var progress := 0.0
	var active := false

	func _draw() -> void:
		var c := size / 2.0
		var col := Color(1.0, 0.85, 0.3, 0.95) if active else Color(1, 1, 1, 0.8)
		# тёмная подложка под кольцом и точкой: прицел читается и на небе, и на светлых предметах;
		# сглаживание — под линзами «лесенка» на тонком кольце видна особенно хорошо
		draw_arc(c, 14.0, 0.0, TAU, 40, Color(0, 0, 0, 0.55), 6.0, true)
		draw_arc(c, 14.0, 0.0, TAU, 40, col * Color(1, 1, 1, 0.45), 2.0, true)
		if progress > 0.0:
			draw_arc(c, 14.0, -PI / 2.0, -PI / 2.0 + TAU * progress, 40, col, 4.0, true)
		draw_circle(c, 4.5, Color(0, 0, 0, 0.55))
		draw_circle(c, 3.0, col)


func _ready() -> void:
	process_priority = 100 # после ar_phone.gd: камера игрока уже повёрнута в этом кадре
	var vp := get_viewport()
	_prev_disable_3d = vp.disable_3d
	_prev_quit_on_back = get_tree().quit_on_go_back
	get_tree().quit_on_go_back = false # «Назад» выходит из VR, а не из приложения

	_last_usec = Time.get_ticks_usec()
	var sh := Shader.new()
	sh.code = LENS_SHADER
	for i in 2:
		var m := ShaderMaterial.new()
		m.shader = sh
		m.set_shader_parameter("enabled", lens_enabled)
		m.set_shader_parameter("k1", k1)
		_lens_mats.append(m)

	_layer = CanvasLayer.new()
	_layer.layer = 50 # поверх всех HUD
	add_child(_layer)
	var bg := ColorRect.new()
	bg.color = Color.BLACK
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_layer.add_child(bg)

	var world := vp.find_world_3d()
	for i in 2:
		var sv := SubViewport.new()
		sv.own_world_3d = false
		sv.world_3d = world
		sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		sv.handle_input_locally = false
		sv.gui_disable_input = true
		add_child(sv)
		var cam := Camera3D.new()
		sv.add_child(cam)
		cam.current = true
		var rect := TextureRect.new()
		rect.texture = sv.get_texture()
		rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		rect.stretch_mode = TextureRect.STRETCH_SCALE
		rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		rect.material = _lens_mats[i]
		_layer.add_child(rect)
		var ret := Reticle.new()
		ret.mouse_filter = Control.MOUSE_FILTER_IGNORE
		ret.size = Vector2.ONE * (RETICLE_R * 2.0 + 8.0)
		_layer.add_child(ret)
		_views.append(sv)
		_eyes.append(cam)
		_rects.append(rect)
		_reticles.append(ret)

	_divider = ColorRect.new()
	_divider.color = Color.BLACK
	_divider.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(_divider)

	vp.disable_3d = true # основной вид закрыт стереопарой — не рисуем сцену третий раз
	vp.size_changed.connect(_layout)
	_layout()
	_follow()


func _exit_tree() -> void:
	var vp := get_viewport()
	if vp:
		vp.disable_3d = _prev_disable_3d
		if vp.size_changed.is_connected(_layout):
			vp.size_changed.disconnect(_layout)
	var tree := get_tree()
	if tree:
		tree.quit_on_go_back = _prev_quit_on_back


func _process(_delta: float) -> void:
	_follow()
	# реальное время: замедление игры не должно тормозить прицел
	var now := Time.get_ticks_usec()
	var dt := minf((now - _last_usec) / 1000000.0, 0.1)
	_last_usec = now
	if not is_equal_approx(_inv_depth, _inv_depth_target):
		_inv_depth = lerpf(_inv_depth, _inv_depth_target, 1.0 - exp(-dt / DEPTH_TAU))
		if absf(_inv_depth - _inv_depth_target) < 0.002:
			_inv_depth = _inv_depth_target
		_place_reticles()


## Глубина прицела: на каком расстоянии то, на что смотрит игрок. Прицел рисуется на этой же
## глубине (сведение глаз), иначе при взгляде на близкий предмет он двоится: глаза сведены
## на предмет, а прицел «висит» в бесконечности.
func _physics_process(_delta: float) -> void:
	_inv_depth_target = 0.0
	if source == null or not is_instance_valid(source) or not source.is_inside_tree():
		return
	var world := source.get_world_3d()
	if world == null:
		return
	var from := source.global_position
	var q := PhysicsRayQueryParameters3D.create(from, from - source.global_basis.z.normalized() * GAZE_RANGE)
	var body := get_parent() as CollisionObject3D
	if body:
		q.exclude = [body.get_rid()]
	var hit := world.direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		var hit_pos: Vector3 = hit["position"]
		_inv_depth_target = 1.0 / maxf(from.distance_to(hit_pos), GAZE_MIN_DIST)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		exit_requested.emit()
	elif what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_APPLICATION_PAUSED:
		# отпускания пальцев, пока приложение свёрнуто, не придут: иначе «залипший» палец
		# навсегда блокирует тапы (_touches никогда не опустеет)
		_touches.clear()
		_multi = false


func _input(event: InputEvent) -> void:
	if touch_mode:
		if event is InputEventScreenTouch:
			if event.pressed:
				_touches[event.index] = true
				if _touches.size() >= 2:
					_multi = true
			elif _touches.has(event.index): # палец, нажавший кнопку «VR», сюда не попадёт
				_touches.erase(event.index)
				if event.canceled: # жест перехвачен системой — это не тап
					if _touches.is_empty():
						_multi = false
				elif _touches.is_empty():
					# решаем по отпусканию: тап двумя пальцами не должен сначала сработать как одиночный
					var two := _multi
					_multi = false
					if two:
						exit_requested.emit()
					else:
						_tap()
			get_viewport().set_input_as_handled()
		elif event is InputEventScreenDrag:
			get_viewport().set_input_as_handled()
	else:
		if event is InputEventMouseButton and event.pressed:
			if event.button_index == MOUSE_BUTTON_LEFT:
				_tap()
			elif event.button_index == MOUSE_BUTTON_RIGHT:
				exit_requested.emit()
			get_viewport().set_input_as_handled()
		elif event is InputEventKey and event.pressed and not event.echo \
				and event.physical_keycode in [KEY_ESCAPE, KEY_BACKSPACE]:
			exit_requested.emit()
			get_viewport().set_input_as_handled()


## Состояние взгляда-таймера для прицела: progress 0..1, active — под взглядом есть цель.
func set_gaze(progress: float, active: bool) -> void:
	for r in _reticles:
		if not is_equal_approx(r.progress, progress) or r.active != active:
			r.progress = progress
			r.active = active
			r.queue_redraw()


func _tap() -> void:
	var p := get_parent()
	if p and p.has_method("vr_action"):
		p.vr_action()


func _follow() -> void:
	if source == null or not is_instance_valid(source):
		return
	var xf := source.global_transform.orthonormalized()
	for i in _eyes.size():
		var cam := _eyes[i]
		var side := -0.5 if i == 0 else 0.5
		cam.global_transform = xf * Transform3D(Basis(), Vector3(side * IPD, 0.0, 0.0))
		cam.near = source.near
		cam.far = source.far
		cam.cull_mask = source.cull_mask
		cam.environment = source.environment
		cam.attributes = source.attributes


func _layout() -> void:
	var screen := get_viewport().get_visible_rect().size
	var win := Vector2(get_tree().root.size)
	if win.x <= 0.0 or win.y <= 0.0:
		win = screen
	var half := Vector2(screen.x / 2.0, screen.y)
	# разрешение рендера — по реальным пикселям окна, а не по растянутым координатам
	var px := Vector2i(maxi(1, int(win.x / 2.0)), maxi(1, int(win.y)))
	var vp := get_viewport()
	for i in _views.size():
		var sv := _views[i]
		if sv.size != px: # смена размера пересоздаёт буферы — только при реальном изменении
			sv.size = px
		# качество — как у основного вьюпорта по профилю (quality.gd: MSAA, масштаб 3D);
		# у SubViewport свои значения по умолчанию (без MSAA, scale 1.0)
		sv.msaa_3d = vp.msaa_3d
		sv.screen_space_aa = vp.screen_space_aa
		sv.use_taa = vp.use_taa
		sv.use_debanding = vp.use_debanding
		sv.scaling_3d_mode = vp.scaling_3d_mode
		sv.scaling_3d_scale = vp.scaling_3d_scale
		sv.fsr_sharpness = vp.fsr_sharpness
		sv.texture_mipmap_bias = vp.texture_mipmap_bias
		sv.anisotropic_filtering_level = vp.anisotropic_filtering_level
		sv.mesh_lod_threshold = vp.mesh_lod_threshold
		_eyes[i].fov = EYE_FOV
		_rects[i].position = Vector2(half.x * i, 0.0)
		_rects[i].size = half
	_half = half
	_center_shift = _lens_center_shift(screen.x, win.x)
	for i in _lens_mats.size():
		_lens_mats[i].set_shader_parameter("aspect", half.x / maxf(half.y, 1.0))
		# левый глаз — центр правее середины своей половины, правый — левее
		var dir := 1.0 if i == 0 else -1.0
		_lens_mats[i].set_shader_parameter("center", dir * _center_shift * 2.0 / maxf(half.x, 1.0))
	_place_reticles()
	_divider.size = Vector2(DIVIDER_W, screen.y)
	_divider.position = Vector2(screen.x / 2.0 - DIVIDER_W / 2.0, 0.0)


## На сколько единиц холста сдвинуть центр картинки каждого глаза к середине экрана, чтобы
## центры оказались на расстоянии lens_separation. Физическую ширину экрана берём по DPI;
## Android отдаёт его округлённым, поэтому сдвиг ограничен, а на ПК (DPI монитора ни о чём
## не говорит) его нет вовсе.
func _lens_center_shift(screen_w: float, win_w: float) -> float:
	if lens_separation <= 0.0 or not OS.has_feature("mobile"):
		return 0.0
	var dpi := DisplayServer.screen_get_dpi()
	if dpi < 100 or win_w <= 0.0 or screen_w <= 0.0:
		return 0.0
	var width_m := win_w / float(dpi) * 0.0254
	var shift_m := (width_m / 2.0 - lens_separation) / 2.0
	var limit := screen_w / 2.0 * MAX_CENTER_SHIFT
	return clampf(shift_m * screen_w / width_m, -limit, limit)


## Прицелы: в центре своей картинки (под линзой) плюс сведение по глубине взгляда.
func _place_reticles() -> void:
	# точка прямо по курсу на расстоянии d видна каждому глазу смещённой к носу на угол
	# atan(IPD/2 / d); у центра кадра искажения линз нет, так что пересчёт в холст линейный
	var fov_k := tan(deg_to_rad(EYE_FOV) / 2.0)
	var converge := IPD / 2.0 * _inv_depth / fov_k * _half.y / 2.0
	for i in _reticles.size():
		var dir := 1.0 if i == 0 else -1.0
		var c := Vector2(_half.x * i + _half.x / 2.0 + dir * (_center_shift + converge), _half.y / 2.0)
		_reticles[i].position = c - _reticles[i].size / 2.0

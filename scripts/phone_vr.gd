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

const LENS_SHADER := """
shader_type canvas_item;
uniform bool enabled = true;
uniform float k1 = 0.22;
uniform float k2 = 0.05;
uniform float aspect = 1.0; // ширина / высота картинки одного глаза

void fragment() {
	vec2 uv = UV;
	if (enabled) {
		vec2 c = uv * 2.0 - 1.0;
		vec2 p = vec2(c.x * aspect, c.y);
		float r2 = dot(p, p);
		c *= 1.0 + k1 * r2 + k2 * r2 * r2;
		uv = c * 0.5 + 0.5;
	}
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
		if _lens_mat:
			_lens_mat.set_shader_parameter("enabled", v)
var k1 := 0.22:
	set(v):
		k1 = v
		if _lens_mat:
			_lens_mat.set_shader_parameter("k1", v)
## На телефоне ввод идёт касаниями; на ПК (для проверки) — мышью.
var touch_mode := true

var _layer: CanvasLayer
var _views: Array[SubViewport] = []
var _eyes: Array[Camera3D] = []
var _rects: Array[TextureRect] = []
var _reticles: Array[Reticle] = []
var _divider: ColorRect
var _lens_mat: ShaderMaterial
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
		var col := Color(1.0, 0.85, 0.3, 0.95) if active else Color(1, 1, 1, 0.6)
		draw_arc(c, 14.0, 0.0, TAU, 32, Color(0, 0, 0, 0.5), 5.0)
		draw_arc(c, 14.0, 0.0, TAU, 32, col * Color(1, 1, 1, 0.4), 2.0)
		if progress > 0.0:
			draw_arc(c, 14.0, -PI / 2.0, -PI / 2.0 + TAU * progress, 32, col, 4.0)
		draw_circle(c, 2.5, col)


func _ready() -> void:
	process_priority = 100 # после ar_phone.gd: камера игрока уже повёрнута в этом кадре
	var vp := get_viewport()
	_prev_disable_3d = vp.disable_3d
	_prev_quit_on_back = get_tree().quit_on_go_back
	get_tree().quit_on_go_back = false # «Назад» выходит из VR, а не из приложения

	var sh := Shader.new()
	sh.code = LENS_SHADER
	_lens_mat = ShaderMaterial.new()
	_lens_mat.shader = sh
	_lens_mat.set_shader_parameter("enabled", lens_enabled)
	_lens_mat.set_shader_parameter("k1", k1)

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
		rect.material = _lens_mat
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
		_reticles[i].position = Vector2(half.x * i + half.x / 2.0, half.y / 2.0) - _reticles[i].size / 2.0
	_lens_mat.set_shader_parameter("aspect", half.x / maxf(half.y, 1.0))
	_divider.size = Vector2(DIVIDER_W, screen.y)
	_divider.position = Vector2(screen.x / 2.0 - DIVIDER_W / 2.0, 0.0)

extends Node
## Обучение при первом запуске: 4-6 коротких подсказок по одной (ПК, телефон, шлем).
##
## ПК и телефон: полупрозрачная плашка внизу по центру над HUD (CanvasLayer 10), плавно
## появляется и гаснет. Пропустить: клик/касание по плашке, на ПК ещё Enter.
## Шлем: Label3D в 1.2 м перед камерой и чуть ниже, плавно догоняет взгляд, billboard.
## Подсказка идёт дальше сама через несколько секунд либо раньше, когда игрок сделал нужное
## действие: взял предмет (watch "held") или сменил предмет (watch "item", по status_changed).
## Показывается один раз на режим: флаг в user://onboarding.cfg; reset() вернёт показ.
##
## Подключение в main.gd после выбора режима (после строки с max_props = Quality.apply(...)):
##   const Onboarding := preload("res://scripts/onboarding.gd")
##   ...
##   var onboarding := Onboarding.new()
##   onboarding.name = "Onboarding"
##   add_child(onboarding)
##   onboarding.start(mode, self)

const CONFIG_PATH := "user://onboarding.cfg"
const SECTION := "seen"
const STEP_TIME := 6.0
const MIN_STEP_TIME := 1.2 # раньше действие не засчитывается (успеть прочитать)
const FADE := 0.4
const PLATE_WIDTH := 640.0
const PLATE_BOTTOM := 110.0 # над HUD и выбором предмета
const XR_DISTANCE := 1.2
const XR_DROP := 0.25
const XR_FOLLOW := 3.0

## Подсказки: [текст, действие-триггер: "" | "held" | "item"].
const STEPS_PC: Array = [
	["ЛКМ (держать) — схватить предмет, колесо — ближе/дальше", "held"],
	["ПКМ — толкнуть или бросить схваченное", ""],
	["E — создать выбранный предмет", ""],
	["Выбор предмета: 1-9 или колесо мыши (без предмета в руке)", "item"],
	["T — стена из ящиков, Y — домино, R — очистить всё", ""],
	["H — скрыть подсказку, Esc — отпустить курсор", ""],
]
const STEPS_PHONE: Array = [
	["Левые 40% экрана — ходьба (плавающий стик), остальной экран — обзор пальцем", ""],
	["«Взять» — схватить предмет в прицеле, «Бросить» — бросить", "held"],
	["«Создать» — создать выбранный предмет", ""],
	["◀ Предмет ▶ внизу — выбор предмета", "item"],
	["«☰ Ещё»: Стена, Домино, Заморозить, Удалить, Очистить, Гравитация", ""],
	["«Ещё», затем «AR: вкл» — камера на фоне. Держите телефон вертикально", ""],
]
const STEPS_XR: Array = [
	["Grip — схватить предмет: ближний или лучом издалека", "held"],
	["Правый курок — создать предмет, правая A — следующий предмет", "item"],
	["Левый курок — толкнуть лучом", ""],
	["Меню на запястье: поверните левую ладонь к лицу, нажимайте правым пальцем", ""],
	["Левый стик — ходьба, правый — поворот. Клик левого стика — AR (passthrough)", ""],
	["Правая B — стена, левая Y — очистить, кнопка меню — домино", ""],
]

var _mode := "pc"
var _main: Node3D
var _steps: Array = []
var _index := -1
var _elapsed := 0.0
var _watch := ""
var _last_kind := 0
var _running := false
var _tween: Tween

var _layer: CanvasLayer
var _plate: PanelContainer
var _text: Label
var _hint: Label
var _label3d: Label3D
var _camera: Camera3D
var _player: Node


## Запустить обучение для режима "pc" | "phone" | "xr" (если оно ещё не показывалось).
func start(mode: String, main: Node3D) -> void:
	if _running or is_seen(mode):
		return
	_mode = mode
	_main = main
	match mode:
		"phone":
			_steps = STEPS_PHONE
		"xr":
			_steps = STEPS_XR
		_:
			_steps = STEPS_PC
	_last_kind = int(main.get("kind_index"))
	if main.has_signal("status_changed") and not main.status_changed.is_connected(_on_status_changed):
		main.status_changed.connect(_on_status_changed)
	if mode == "xr":
		_build_xr()
	else:
		_build_plate()
	_running = true
	_index = -1
	_advance()


## Сбросить флаги «уже показано»: обучение появится при следующем старте.
func reset() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) == OK and cfg.has_section(SECTION):
		cfg.erase_section(SECTION)
		cfg.save(CONFIG_PATH)


func is_seen(mode: String) -> bool:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return false
	return bool(cfg.get_value(SECTION, mode, false))


# --- Ход подсказок ---

func _process(delta: float) -> void:
	if not _running:
		return
	_elapsed += delta
	if _mode == "xr":
		_follow_camera(delta)
	if _watch == "held" and _elapsed >= MIN_STEP_TIME and _is_holding():
		_advance()


func _unhandled_input(event: InputEvent) -> void:
	if _running and _mode != "xr" and event is InputEventKey and event.pressed and not event.echo \
			and (event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER):
		_finish()


func _on_status_changed(_text_value: String) -> void:
	var kind := int(_main.get("kind_index"))
	var changed := kind != _last_kind
	_last_kind = kind
	if _running and _watch == "item" and changed and _elapsed >= MIN_STEP_TIME:
		_advance()


## Перейти к следующей подсказке: погасить текущую, сменить текст, показать, ждать STEP_TIME.
func _advance() -> void:
	if _tween:
		_tween.kill()
	_index += 1
	if _index >= _steps.size():
		_finish()
		return
	_elapsed = 0.0
	_watch = ""
	var step: Array = _steps[_index]
	_tween = create_tween()
	_tween.tween_property(_fade_target(), _fade_property(), 0.0, FADE if _index > 0 else 0.0)
	_tween.tween_callback(_show_step.bind(step))
	_tween.tween_property(_fade_target(), _fade_property(), 1.0, FADE)
	_tween.tween_callback(func() -> void: _watch = step[1])
	_tween.tween_interval(STEP_TIME)
	_tween.tween_callback(_advance)


func _show_step(step: Array) -> void:
	if _mode == "xr":
		_label3d.text = step[0]
	else:
		_text.text = step[0]
		_hint.text = "%d/%d  ·  %s" % [_index + 1, _steps.size(), \
				"Enter — пропустить" if _mode == "pc" else "Нажмите, чтобы пропустить"]


## Закончить (все подсказки показаны или пропуск): запомнить режим и плавно убрать подсказку.
func _finish() -> void:
	if not _running:
		return
	_running = false
	_watch = ""
	_save_seen(_mode)
	if _main and _main.has_signal("status_changed") and _main.status_changed.is_connected(_on_status_changed):
		_main.status_changed.disconnect(_on_status_changed)
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(_fade_target(), _fade_property(), 0.0, FADE)
	_tween.tween_callback(_cleanup)


func _cleanup() -> void:
	if _layer:
		_layer.queue_free()
		_layer = null
	if _label3d:
		_label3d.queue_free()
		_label3d = null


func _save_seen(mode: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(CONFIG_PATH) # нет файла — не страшно
	cfg.set_value(SECTION, mode, true)
	cfg.save(CONFIG_PATH)


func _fade_target() -> Object:
	return _label3d if _mode == "xr" else _plate


func _fade_property() -> String:
	return "modulate:a"


## Схвачен ли предмет: у ПК/телефона held — тело, у шлема — словарь «рука -> тело».
func _is_holding() -> bool:
	if _player == null or not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("player")
		if _player == null:
			for n in _main.get_children():
				if n.get("held") != null:
					_player = n
					break
		if _player == null:
			return false
	var held = _player.get("held")
	if held is Dictionary:
		return not held.is_empty()
	return held != null and is_instance_valid(held)


# --- ПК и телефон ---

func _build_plate() -> void:
	var phone := _mode == "phone"
	_layer = CanvasLayer.new()
	_layer.layer = 10
	add_child(_layer)

	_plate = PanelContainer.new()
	_plate.anchor_left = 0.5
	_plate.anchor_right = 0.5
	_plate.anchor_top = 1.0
	_plate.anchor_bottom = 1.0
	_plate.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_plate.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_plate.offset_bottom = -PLATE_BOTTOM
	_plate.custom_minimum_size = Vector2(PLATE_WIDTH, 0.0)
	_plate.mouse_filter = Control.MOUSE_FILTER_STOP # ловим только клик по самой плашке
	_plate.modulate.a = 0.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.07, 0.1, 0.7)
	style.set_corner_radius_all(14)
	style.set_content_margin_all(14.0)
	_plate.add_theme_stylebox_override("panel", style)
	_plate.gui_input.connect(_on_plate_input)
	_plate.add_to_group("touch_block") # touch_hud: касание плашки — не стик и не обзор
	_layer.add_child(_plate)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_plate.add_child(box)

	_text = Label.new()
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_text.add_theme_font_size_override("font_size", 26 if phone else 22)
	box.add_child(_text)

	_hint = Label.new()
	_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hint.add_theme_font_size_override("font_size", 16)
	_hint.modulate = Color(1, 1, 1, 0.6)
	box.add_child(_hint)


func _on_plate_input(event: InputEvent) -> void:
	var tapped: bool = (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT) \
			or (event is InputEventScreenTouch and event.pressed)
	if tapped:
		_plate.accept_event()
		_finish()


# --- Шлем ---

func _build_xr() -> void:
	_label3d = Label3D.new()
	_label3d.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_label3d.no_depth_test = true
	_label3d.pixel_size = 0.0012
	_label3d.font_size = 40
	_label3d.outline_size = 12
	_label3d.width = 900.0
	_label3d.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_label3d.modulate = Color(1, 1, 1, 0.0)
	_label3d.outline_modulate = Color(0, 0, 0, 1)
	_label3d.render_priority = 10
	_label3d.top_level = true
	add_child(_label3d)
	_follow_camera(0.0, true)


func _follow_camera(delta: float, snap := false) -> void:
	if _camera == null or not is_instance_valid(_camera):
		_camera = get_viewport().get_camera_3d()
		if _camera == null:
			return
		snap = true
	var target := _camera.global_position - _camera.global_basis.z * XR_DISTANCE + Vector3.DOWN * XR_DROP
	if snap:
		_label3d.global_position = target
	else:
		_label3d.global_position = _label3d.global_position.lerp(target, 1.0 - exp(-XR_FOLLOW * delta))

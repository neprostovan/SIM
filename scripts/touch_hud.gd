extends CanvasLayer
## Сенсорное управление для телефона.
## Левая часть экрана — плавающий стик (ходьба), правая — обзор пальцем.
## Справа — основная панель крупных кнопок, внизу по центру — выбор предмета,
## справа вверху — «☰ Ещё» с редкими действиями.
## Кнопки сделаны на TouchScreenButton, чтобы работал мультитач (идти и жать кнопку одновременно).

const FlatPlayer := preload("res://scripts/desktop_player.gd")
const Props := preload("res://scripts/props.gd")

const STICK_R := 90.0
const LOOK_SENS := 0.005
const MARGIN := 10.0
const GAP := 8.0
const MAIN_SIZE := Vector2(150, 80)
const MORE_SIZE := Vector2(130, 64)
const AR_SIZE := Vector2(120, 64)
const TOGGLE_SIZE := Vector2(130, 60)
const ARROW_SIZE := Vector2(80, 70)
const KIND_SIZE := Vector2(240, 70)
const MORE_COLUMNS := 3
const BASE_H := 720.0
const NARROW_W := 1300.0
const SAFE_PAD := 24.0

var player: FlatPlayer

var _buttons: Array[TouchScreenButton] = []
var _main: Array[TouchScreenButton] = []
var _more: Array[TouchScreenButton] = []
var _boost_btn: TouchScreenButton
var _ar_btns: Array[TouchScreenButton] = []
var _more_open := false
var _more_toggle: TouchScreenButton
var _jump_btn: TouchScreenButton
var _kind_prev: TouchScreenButton
var _kind_btn: TouchScreenButton
var _kind_next: TouchScreenButton

var _grab_label: Label
var _tool_label: Label
var _toggle_label: Label
var _kind_label: Label
var _gyro_label: Label
var _ar_label: Label
var _info: Label
var _status: Label
var _crosshair: Label
var _settings_panel: Control
var _toast: Label
var _toast_tween: Tween
var _stick: Stick
var _stick_finger := -1
var _stick_center := Vector2.ZERO
var _look_finger := -1


class Stick extends Node2D:
	const R := 90.0
	var knob := Vector2.ZERO

	func _draw() -> void:
		draw_circle(Vector2.ZERO, R, Color(1, 1, 1, 0.15))
		draw_arc(Vector2.ZERO, R, 0.0, TAU, 48, Color(1, 1, 1, 0.5), 3.0)
		draw_circle(knob, 34.0, Color(1, 1, 1, 0.5))


func _ready() -> void:
	_status = _make_text_label(18)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.position = Vector2(16, 10)

	_info = _make_text_label(14)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.position = Vector2(16, 42)

	_toast = _make_text_label(26)
	_toast.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	_toast.offset_top = 90.0
	_toast.offset_bottom = 140.0
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.modulate.a = 0.0

	# метка официальной сборки сверху по центру (справа — кнопки)
	var badge := _make_text_label(12)
	badge.text = preload("res://scripts/hud.gd").official_badge()
	badge.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	badge.grow_horizontal = Control.GROW_DIRECTION_BOTH
	badge.offset_top = 4.0
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	badge.modulate.a = 0.55

	_crosshair = _make_text_label(32)
	_crosshair.text = "+"
	_crosshair.size = Vector2(40, 40)
	_crosshair.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_crosshair.vertical_alignment = VERTICAL_ALIGNMENT_CENTER

	_stick = Stick.new()
	_stick.visible = false
	add_child(_stick)

	# --- основная панель справа ---
	_grab_label = _add_button(_main, "Взять", _toggle_grab, MAIN_SIZE, 24)
	# отпускание кнопки прекращает очередь из автомата
	(_grab_label.get_parent() as TouchScreenButton).released.connect(func() -> void: player.fire_held = false)
	_add_button(_main, "Бросить", player.throw_held, MAIN_SIZE, 24)
	_add_button(_main, "Создать", player.spawn_selected, MAIN_SIZE, 24)
	_add_button(_main, "Толкнуть", player.push, MAIN_SIZE, 24)
	_add_button(_main, "Прыжок", player.jump, MAIN_SIZE, 24)
	_jump_btn = _buttons.back()
	# ускорители машины из мастерской — держать (видна, только пока сидим в машине)
	_add_button(_main, "Ускор.", func() -> void: player.boost_held = true, MAIN_SIZE, 24)
	_boost_btn = _buttons.back()
	_boost_btn.released.connect(func() -> void: player.boost_held = false)

	# --- только в AR (рядом с основной панелью) ---
	_add_button(_ar_btns, "Пол ниже", func() -> void: player.change_ar_height(0.1), AR_SIZE)
	_add_button(_ar_btns, "Пол выше", func() -> void: player.change_ar_height(-0.1), AR_SIZE)
	_add_button(_ar_btns, "Центр", func() -> void: player.ar.recenter(), AR_SIZE)
	_add_button(_ar_btns, "Фон ↻", func() -> void: player.ar.cycle_bg_rotation(), AR_SIZE)

	# --- выбор предмета внизу по центру ---
	var solo: Array[TouchScreenButton] = []
	_add_button(solo, "◀", func() -> void: player.sandbox.cycle_kind(-1), ARROW_SIZE, 30)
	_kind_prev = _buttons.back()
	_kind_label = _add_button(solo, "", func() -> void: player.sandbox.cycle_kind(1), KIND_SIZE, 24)
	_kind_btn = _buttons.back()
	_add_button(solo, "▶", func() -> void: player.sandbox.cycle_kind(1), ARROW_SIZE, 30)
	_kind_next = _buttons.back()

	# --- «Ещё» ---
	_toggle_label = _add_button(solo, "☰ Ещё", _toggle_more, TOGGLE_SIZE, 22)
	_more_toggle = _buttons.back()

	_add_button(_more, "Задания", func() -> void:
		_more_open = false
		_update_visibility()
		if player.sandbox.missions:
			player.sandbox.missions.toggle_list()
	, MORE_SIZE)
	_add_button(_more, "Мастерская", func() -> void:
		_more_open = false
		player.toggle_build_mode()
	, MORE_SIZE)
	_add_button(_more, "Стена", player.build_wall, MORE_SIZE)
	_add_button(_more, "Домино", player.build_dominoes, MORE_SIZE)
	_add_button(_more, "Заморозить", player.toggle_freeze, MORE_SIZE)
	_add_button(_more, "Удалить", player.delete_target, MORE_SIZE)
	_add_button(_more, "Очистить", player.clear_all, MORE_SIZE)
	_add_button(_more, "Кегли", player.reset_pins, MORE_SIZE)
	_add_button(_more, "Отменить", func() -> void:
		player.release()
		player.sandbox.undo()
	, MORE_SIZE)
	_add_button(_more, "Гравитация", func() -> void: player.sandbox.toggle_gravity(), MORE_SIZE)
	_add_button(_more, "Замедл.", func() -> void: player.sandbox.toggle_slowmo(), MORE_SIZE)
	_tool_label = _add_button(_more, "Инструмент", player.cycle_tool, MORE_SIZE, 18)
	_add_button(_more, "Оружие", player.cycle_weapon, MORE_SIZE)
	_add_button(_more, "Сеть", func() -> void: player.sandbox.net.toggle_panel(), MORE_SIZE)
	_add_button(_more, "Отсоединить", player.unjoin_target, MORE_SIZE)
	_add_button(_more, "Сохранить", func() -> void: player.sandbox.save_scene(), MORE_SIZE)
	_add_button(_more, "Загрузить", _load_scene, MORE_SIZE)
	_add_button(_more, "Настройки", _open_settings, MORE_SIZE)
	_gyro_label = _add_button(_more, "Гиро: выкл", _toggle_gyro, MORE_SIZE)
	_ar_label = _add_button(_more, "AR: выкл", _toggle_ar, MORE_SIZE)
	_add_button(_more, "VR", func() -> void: player.set_vr_mode(true), MORE_SIZE)
	player.vr_changed.connect(_on_vr_changed)

	if player.sandbox.has_signal("status_changed"):
		player.sandbox.status_changed.connect(func(_t: String) -> void:
			_refresh_kind()
			_update_visibility()
			_layout())
	_refresh_kind()
	_refresh_dynamic()
	_update_visibility()

	get_viewport().size_changed.connect(_layout)
	_layout()


func _process(_delta: float) -> void:
	_refresh_dynamic()


func set_status(text: String) -> void:
	# тост — и на повтор того же текста (второе «Сохранено», вторая «Отмена»): иначе действие будто не сработало
	_status.text = text
	if not text.is_empty() and not text.begins_with("Предмет:"):
		_show_toast(text)


func _show_toast(text: String) -> void:
	_toast.text = text
	if _toast_tween and _toast_tween.is_valid():
		_toast_tween.kill()
	_toast.modulate.a = 1.0
	_toast_tween = create_tween()
	_toast_tween.tween_interval(0.9)
	_toast_tween.tween_property(_toast, "modulate:a", 0.0, 0.6)


# --- Действия ---

func _toggle_more() -> void:
	_more_open = not _more_open
	_toggle_label.text = "✕ Закрыть" if _more_open else "☰ Ещё"
	_update_visibility()
	_layout()


func _toggle_ar() -> void:
	player.set_ar_mode(player.ar == null)
	var on := player.ar != null
	_ar_label.text = "AR: вкл" if on else "AR: выкл"
	_gyro_label.text = "Гиро: вкл" if player.gyro_enabled else "Гиро: выкл"
	_info.text = "Держите телефон вертикально. «Пол ниже/выше» — подогнать высоту" if on else ""
	if on:
		player.ar.info.connect(func(t: String) -> void: _info.text = t)
	_update_visibility()
	_layout()


## VR в телефоне: HUD целиком прячется (ввод берёт phone_vr.gd), после выхода — как было.
func _on_vr_changed(on: bool) -> void:
	_stick_finger = -1
	_look_finger = -1
	_stick.visible = false
	player.touch_move = Vector2.ZERO
	if _more_open:
		_toggle_more()
	_ar_label.text = "AR: выкл" # вход в VR выключает AR
	_gyro_label.text = "Гиро: вкл" if player.gyro_enabled else "Гиро: выкл"
	if on:
		_info.text = ""
	_update_visibility()
	_layout()
	if not on:
		_show_toast("VR: выкл")


func _load_scene() -> void:
	player.release()
	player.sandbox.load_scene()


func _toggle_grab() -> void:
	if is_instance_valid(player.held):
		player.release()
	else:
		player.use_tool()
	_refresh_dynamic()


func _toggle_gyro() -> void:
	if player.ar != null:
		# в AR взгляд и так по датчикам; включённый здесь гиро «ожил» бы после выхода из AR
		set_status("В AR гироскоп работает сам")
		return
	player.gyro_enabled = not player.gyro_enabled
	_gyro_label.text = "Гиро: вкл" if player.gyro_enabled else "Гиро: выкл"


# --- Обновление подписей (дёшево: присваиваем только при изменении) ---

func _refresh_kind() -> void:
	var kind: String = player.sandbox.current_kind()
	var name_text: String = Props.NAMES.get(kind, kind)
	if _kind_label.text != name_text:
		_kind_label.text = name_text


func _refresh_dynamic() -> void:
	_place_info()
	var holding := is_instance_valid(player.held)
	# с другим инструментом кнопка делает не хват, а сварку/верёвку/… — так и подписываем
	var grab_text := "Отпустить" if holding else ("Взять" if player.tools.tool == 0 else player.tools.tool_name())
	if _grab_label.text != grab_text:
		_grab_label.text = grab_text
	var tool_text: String = player.tools.tool_name()
	if _tool_label.text != tool_text:
		_tool_label.text = tool_text
	_refresh_kind()


# --- Ввод ---

func _input(event: InputEvent) -> void:
	if player.vr != null:
		return # в VR касания обрабатывает phone_vr.gd
	if is_instance_valid(_settings_panel) and _settings_panel.visible:
		# панель настроек открыта: касания мимо неё не ходят и не крутят камеру
		# (в т.ч. палец, только что нажавший «Настройки» — кнопка уже спрятана)
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			if _over_button(event.position):
				return
			var screen := get_viewport().get_visible_rect().size
			if event.position.x < screen.x * 0.4 and _stick_finger == -1:
				_stick_finger = event.index
				_stick_center = event.position
				_stick.position = event.position
				_stick.knob = Vector2.ZERO
				_stick.visible = true
				_stick.queue_redraw()
			elif _look_finger == -1:
				_look_finger = event.index
		elif event.index == _stick_finger:
			_stick_finger = -1
			_stick.visible = false
			player.touch_move = Vector2.ZERO
		elif event.index == _look_finger:
			_look_finger = -1
	elif event is InputEventScreenDrag:
		if event.index == _stick_finger:
			var off: Vector2 = (event.position - _stick_center).limit_length(STICK_R)
			player.touch_move = Vector2(off.x, -off.y) / STICK_R
			_stick.knob = off
			_stick.queue_redraw()
		elif event.index == _look_finger:
			var s = player.sandbox.settings
			var k: float = s.get_value("touch_sensitivity") if s else 1.0
			player.look(event.relative * LOOK_SENS * k)


func _over_button(pos: Vector2) -> bool:
	if is_instance_valid(_settings_panel) and _settings_panel.visible \
			and _settings_panel.get_global_rect().has_point(pos):
		return true
	for c in get_tree().get_nodes_in_group("touch_block"):
		var ctl := c as Control
		if ctl and ctl.is_visible_in_tree() and ctl.modulate.a > 0.05 and ctl.get_global_rect().has_point(pos):
			return true
	for b in _buttons:
		if b.visible:
			var s: Vector2 = b.get_meta("size")
			if Rect2(b.position - s / 2, s).has_point(pos):
				return true
	return false


# --- Построение ---

func _make_text_label(font_size: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_constant_override("outline_size", 6)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(l)
	return l


func _add_button(group: Array[TouchScreenButton], text: String, action: Callable,
		btn_size: Vector2, font_size := 20) -> Label:
	var btn := TouchScreenButton.new()
	var shape := RectangleShape2D.new()
	shape.size = btn_size
	btn.shape = shape
	btn.shape_centered = false
	btn.set_meta("size", btn_size)
	btn.pressed.connect(action)

	# форма TouchScreenButton центрирована в начале узла — рисуем кнопку так же
	var bg := Panel.new()
	bg.size = btn_size
	bg.position = -btn_size / 2
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.1, 0.12, 0.15, 0.6)
	style.set_corner_radius_all(12)
	bg.add_theme_stylebox_override("panel", style)
	btn.add_child(bg)

	var label := Label.new()
	label.text = text
	label.size = btn_size
	label.position = -btn_size / 2
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.clip_text = true
	label.add_theme_font_size_override("font_size", font_size)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	btn.add_child(label)

	# лёгкая подсветка нажатия
	btn.pressed.connect(func() -> void: style.bg_color.a = 0.9)
	btn.released.connect(func() -> void: style.bg_color.a = 0.6)

	add_child(btn)
	_buttons.append(btn)
	group.append(btn)
	return label


func _update_visibility() -> void:
	var vr_on := player.vr != null or player.build_mode # в мастерской свои кнопки (builder.gd)
	visible = not vr_on
	var settings_open := is_instance_valid(_settings_panel) and _settings_panel.visible
	# TouchScreenButton ловит касания и в скрытом слое — прячем кнопки явно
	for b in _buttons:
		b.visible = not vr_on and not settings_open
	if vr_on or settings_open:
		return
	var ar_on := player.ar != null
	_jump_btn.visible = not ar_on
	var in_car: bool = is_instance_valid(player.riding) and player.riding.has_method("drive")
	_boost_btn.visible = in_car
	if in_car: # в машине нужны только «Прыжок» (выйти) и «Ускор.»: столбец влезает в низкий экран
		for mb in _main:
			mb.visible = mb == _jump_btn or mb == _boost_btn
	else:
		player.boost_held = false
	for b in _ar_btns:
		b.visible = ar_on
	for b in _more:
		b.visible = _more_open


func _layout() -> void:
	var screen := get_viewport().get_visible_rect().size
	var area := _usable_rect(screen)

	# прицел
	_crosshair.position = screen / 2 - _crosshair.size / 2

	# основная панель: столбец справа, снизу вверх
	var main_x := area.end.x - MAIN_SIZE.x / 2
	var y := area.end.y - MAIN_SIZE.y / 2
	for i in range(_main.size() - 1, -1, -1):
		var b := _main[i]
		if not b.visible:
			continue
		b.position = Vector2(main_x, y)
		y -= MAIN_SIZE.y + GAP

	# выбор предмета: внизу по центру
	var cy := area.end.y - KIND_SIZE.y / 2
	var cx := screen.x / 2
	_kind_btn.position = Vector2(cx, cy)
	_kind_prev.position = Vector2(cx - KIND_SIZE.x / 2 - GAP - ARROW_SIZE.x / 2, cy)
	_kind_next.position = Vector2(cx + KIND_SIZE.x / 2 + GAP + ARROW_SIZE.x / 2, cy)
	var kind_right := cx + KIND_SIZE.x / 2 + GAP + ARROW_SIZE.x

	# AR-кнопки: сетка 2×2 слева от основной панели; масштаб от высоты экрана,
	# на узких экранах (или при пересечении с полосой предмета) — выше полосы
	var k := clampf(screen.y / BASE_H, 0.6, 1.0)
	var ar_sz := AR_SIZE * k
	var ar_gap := GAP * k
	var ar_right := area.end.x - MAIN_SIZE.x - GAP
	var ar_left := ar_right - 2.0 * ar_sz.x - ar_gap
	var ar_bottom := area.end.y
	if screen.x < NARROW_W or ar_left < kind_right + GAP:
		ar_bottom = area.end.y - KIND_SIZE.y - GAP
	for i in _ar_btns.size():
		_set_button_size(_ar_btns[i], ar_sz)
		var col := 1 - (i % 2)
		var row := 1 - (i / 2)
		_ar_btns[i].position = Vector2(
			ar_right - col * (ar_sz.x + ar_gap) - ar_sz.x / 2,
			ar_bottom - row * (ar_sz.y + ar_gap) - ar_sz.y / 2)

	# «Ещё» — справа вверху
	_more_toggle.position = Vector2(area.end.x - TOGGLE_SIZE.x / 2, area.position.y + TOGGLE_SIZE.y / 2)

	# вторичная панель: сетка под «Ещё», слева от основной панели
	var grid_right := area.end.x - MAIN_SIZE.x - GAP
	var grid_top := area.position.y + TOGGLE_SIZE.y + GAP
	for i in _more.size():
		var col := MORE_COLUMNS - 1 - (i % MORE_COLUMNS)
		var row := i / MORE_COLUMNS
		_more[i].position = Vector2(
			grid_right - col * (MORE_SIZE.x + GAP) - MORE_SIZE.x / 2,
			grid_top + row * (MORE_SIZE.y + GAP) + MORE_SIZE.y / 2)

	# тексты статуса: не заходим на панель «Ещё» / кнопку «Ещё»
	var limit_x := area.end.x - TOGGLE_SIZE.x - GAP
	if _more_open:
		limit_x = grid_right - MORE_COLUMNS * MORE_SIZE.x - (MORE_COLUMNS - 1) * GAP - GAP
	var text_w := maxf(120.0, limit_x - area.position.x)
	for l: Label in [_status, _info]:
		l.position.x = area.position.x
		l.custom_minimum_size.x = text_w
		l.size = Vector2(text_w, 0)
	_status.position.y = area.position.y - 8.0
	_place_info()


func _place_info() -> void:
	var y := _status.position.y + _status.get_combined_minimum_size().y
	if not is_equal_approx(_info.position.y, y):
		_info.position.y = y


## Рабочая область экрана (viewport-координаты) с учётом отступов и выреза.
func _usable_rect(screen: Vector2) -> Rect2:
	var l := SAFE_PAD
	var t := SAFE_PAD
	var r := SAFE_PAD
	var b := SAFE_PAD
	var area := DisplayServer.get_display_safe_area()
	var win := Vector2(DisplayServer.window_get_size())
	var scr := Vector2(DisplayServer.screen_get_size())
	if area.size.x > 0 and area.size.y > 0 and win.x > 0.0 and win.y > 0.0 \
			and absf(win.x - scr.x) < 2.0 and absf(win.y - scr.y) < 2.0:
		var sx := screen.x / win.x
		var sy := screen.y / win.y
		l = maxf(l, (area.position.x - 0) * sx)
		t = maxf(t, (area.position.y - 0) * sy)
		r = maxf(r, (scr.x - area.end.x) * sx)
		b = maxf(b, (scr.y - area.end.y) * sy)
	return Rect2(Vector2(l, t), Vector2(screen.x - l - r, screen.y - t - b))


## Меняет размер кнопки (форма, Panel, Label — центрированы вокруг начала узла).
func _set_button_size(btn: TouchScreenButton, s: Vector2) -> void:
	if (btn.get_meta("size") as Vector2).is_equal_approx(s):
		return
	btn.set_meta("size", s)
	(btn.shape as RectangleShape2D).size = s
	for c in btn.get_children():
		if c is Control:
			c.size = s
			c.position = -s / 2


# --- Настройки (внешний модуль) ---

func _open_settings() -> void:
	if not is_instance_valid(_settings_panel):
		var nodes := get_tree().get_nodes_in_group("settings")
		if nodes.is_empty() or not nodes[0].has_method("make_panel"):
			return
		var p: Control = nodes[0].make_panel()
		if p == null:
			return
		_settings_panel = p
		add_child(_settings_panel)
		_settings_panel.visibility_changed.connect(_on_settings_visibility)
	_settings_panel.visible = true


## TouchScreenButton ловит касания мимо GUI — пока панель открыта, кнопки под ней прячем.
func _on_settings_visibility() -> void:
	var open := is_instance_valid(_settings_panel) and _settings_panel.visible
	for b in _buttons:
		b.visible = not open
	if open: # палец, начавший ходьбу/обзор, больше не управляет игроком
		_stick_finger = -1
		_look_finger = -1
		_stick.visible = false
		player.touch_move = Vector2.ZERO
	else:
		_update_visibility()
		_layout()

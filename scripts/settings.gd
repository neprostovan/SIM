extends Node
## Настройки игры: хранение в user://settings.cfg, сигнал об изменении и готовая панель для ПК/телефона.
##
## Подключение:
##   main.gd:          const Settings := preload("res://scripts/settings.gd")
##                     # в _ready ДО создания игроков и HUD:
##                     var settings := Settings.new(); settings.name = "Settings"; add_child(settings)
##   desktop_player:   var st = get_tree().get_first_node_in_group("settings")
##                     sens = MOUSE_SENS * (st.get_value("mouse_sensitivity") if st else 1.0)
##                     # живое обновление: st.changed.connect(func(k, v): if k == "mouse_sensitivity": ...)
##   touch_hud:        то же с LOOK_SENS * get_value("touch_sensitivity")
##   xr_player:        get_value("xr_snap_angle_deg"), get_value("xr_smooth_turn"), get_value("xr_move_speed")
##                     (xr_move_speed — абсолютные м/с вместо MOVE_SPEED; по умолчанию 2.0)
##   quality:          get_value("quality_override") — "auto"/"low"/"high"
##   sfx:              громкость эффектов: get_value("sfx_volume") (мастер применяется здесь сам)
##   hud (ПК):         клавиша O: panel = settings.make_panel(); canvas.add_child(panel); panel.visible = not panel.visible
##   touch_hud:        кнопка «Настройки» в меню «Ещё» — открывает ту же панель (make_panel() один раз, затем visible)
##   race_track:       race.gd — гоночная трасса вокруг площадки (по умолчанию выкл: прежняя карта)
##   show_help:        читает hud/touch_hud при старте, чтобы показать или скрыть подсказки

signal changed(key: String, value)

const PATH := "user://settings.cfg"
const SECTION := "settings"
const SNAP_ANGLES: Array[int] = [15, 30, 45]
const QUALITY_MODES: Array[String] = ["auto", "low", "high"]
const QUALITY_LABELS: Array[String] = ["Авто", "Низкое", "Высокое"]
const FONT_SIZE := 22
const ROW_HEIGHT := 56

const DEFAULTS := {
	"master_volume": 1.0,
	"sfx_volume": 1.0,
	"mouse_sensitivity": 1.0,
	"touch_sensitivity": 1.0,
	"xr_snap_angle_deg": 30,
	"xr_smooth_turn": false,
	"xr_move_speed": 2.0,
	"quality_override": "auto",
	"show_help": true,
	"race_track": false,
}

## Диапазоны числовых ключей: [мин, макс]
const RANGES := {
	"master_volume": [0.0, 1.0],
	"sfx_volume": [0.0, 1.0],
	"mouse_sensitivity": [0.25, 3.0],
	"touch_sensitivity": [0.25, 3.0],
	"xr_move_speed": [1.0, 4.0],
}

var _values := {}
var _dirty := false
var _save_pending := false


func _ready() -> void:
	add_to_group("settings")
	load_settings()
	_apply_audio()


func get_value(key: String):
	return _values.get(key, DEFAULTS.get(key))


## Сохраняет значение на диск и сообщает подписчикам. Неизвестные ключи игнорируются.
func set_value(key: String, v) -> void:
	if not DEFAULTS.has(key):
		push_warning("Settings: неизвестный ключ " + key)
		return
	var nv: Variant = _sanitize(key, v)
	if _values.get(key) == nv:
		return
	_values[key] = nv
	if key == "master_volume":
		_apply_audio()
	_queue_save()
	changed.emit(key, nv)


## Ползунок шлёт value_changed на каждый шаг перетаскивания — пишем на диск не чаще раза в 0.5 с
## (на телефоне запись файла каждый кадр даёт рывки), плюс при сворачивании/выходе.
func _queue_save() -> void:
	_dirty = true
	if not is_inside_tree():
		save_settings()
		return
	if _save_pending:
		return
	_save_pending = true
	get_tree().create_timer(0.5, true, false, true).timeout.connect(func() -> void:
		_save_pending = false
		if _dirty:
			save_settings())


func _notification(what: int) -> void:
	if _dirty and (what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_APPLICATION_PAUSED \
			or what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_EXIT_TREE):
		save_settings()


func load_settings() -> void:
	_values = DEFAULTS.duplicate()
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return
	for key: String in DEFAULTS:
		if cfg.has_section_key(SECTION, key):
			_values[key] = _sanitize(key, cfg.get_value(SECTION, key))


func save_settings() -> void:
	_dirty = false
	var cfg := ConfigFile.new()
	for key: String in _values:
		cfg.set_value(SECTION, key, _values[key])
	cfg.save(PATH)


func _apply_audio() -> void:
	var m: float = get_value("master_volume")
	AudioServer.set_bus_mute(0, m <= 0.001) # linear_to_db(0) = -inf
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(m, 0.001)))


## Приводит значение к типу и допустимому диапазону ключа; при мусоре — значение по умолчанию.
func _sanitize(key: String, v: Variant) -> Variant:
	var def: Variant = DEFAULTS[key]
	if RANGES.has(key):
		if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
			return def
		var r: Array = RANGES[key]
		return clampf(float(v), r[0], r[1])
	match key:
		"xr_snap_angle_deg":
			if typeof(v) != TYPE_INT and typeof(v) != TYPE_FLOAT:
				return def
			var best: int = SNAP_ANGLES[0]
			for a in SNAP_ANGLES:
				if absf(a - float(v)) < absf(best - float(v)):
					best = a
			return best
		"quality_override":
			return v if (typeof(v) == TYPE_STRING and v in QUALITY_MODES) else def
		_:
			return bool(v) if typeof(v) == TYPE_BOOL else def


## Панель настроек (скрыта до показа вызывающим: panel.visible = true). Крупные элементы под палец.
func make_panel() -> Control:
	var panel := PanelContainer.new()
	panel.name = "SettingsPanel"
	panel.add_to_group("settings_panel") # desktop_player не берёт ввод, пока панель открыта
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	# по центру экрана при любом размере (размер станет известен только после добавления в дерево)
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.custom_minimum_size = Vector2(520, 0)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 16)
	panel.add_child(margin)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0, 460)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	margin.add_child(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 10)
	scroll.add_child(box)

	var title := Label.new()
	title.text = "Настройки"
	title.add_theme_font_size_override("font_size", FONT_SIZE + 6)
	box.add_child(title)

	_add_slider(box, "Громкость (общая)", "master_volume", 0.05)
	_add_slider(box, "Громкость эффектов", "sfx_volume", 0.05)
	_add_slider(box, "Чувствительность мыши", "mouse_sensitivity", 0.05)
	_add_slider(box, "Чувствительность касаний", "touch_sensitivity", 0.05)
	_add_slider(box, "VR: скорость ходьбы", "xr_move_speed", 0.1)

	var snap_labels: Array[String] = []
	for a in SNAP_ANGLES:
		snap_labels.append("%d°" % a)
	_add_option(box, "VR: угол поворота", "xr_snap_angle_deg", snap_labels, SNAP_ANGLES)
	_add_check(box, "VR: плавный поворот", "xr_smooth_turn")
	_add_option(box, "Качество графики", "quality_override", QUALITY_LABELS, QUALITY_MODES)
	_add_check(box, "Показывать подсказки", "show_help")
	_add_check(box, "Гоночная трасса вокруг площадки", "race_track")

	var close := Button.new()
	close.text = "Закрыть"
	close.custom_minimum_size = Vector2(0, ROW_HEIGHT + 8)
	close.add_theme_font_size_override("font_size", FONT_SIZE)
	close.pressed.connect(func() -> void: panel.visible = false)
	box.add_child(close)

	panel.visible = false
	return panel


func _add_label(box: VBoxContainer, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", FONT_SIZE)
	box.add_child(l)
	return l


func _add_slider(box: VBoxContainer, text: String, key: String, step: float) -> void:
	var label := _add_label(box, "")
	var s := HSlider.new()
	var r: Array = RANGES[key]
	s.min_value = r[0]
	s.max_value = r[1]
	s.step = step
	s.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.value = float(get_value(key))
	label.text = "%s: %.2f" % [text, s.value]
	s.value_changed.connect(func(nv: float) -> void:
		label.text = "%s: %.2f" % [text, nv]
		set_value(key, nv))
	box.add_child(s)


func _add_check(box: VBoxContainer, text: String, key: String) -> void:
	var c := CheckBox.new()
	c.text = text
	c.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	c.add_theme_font_size_override("font_size", FONT_SIZE)
	c.button_pressed = bool(get_value(key))
	c.toggled.connect(func(on: bool) -> void: set_value(key, on))
	box.add_child(c)


func _add_option(box: VBoxContainer, text: String, key: String, labels: Array[String], vals: Array) -> void:
	_add_label(box, text)
	var o := OptionButton.new()
	o.custom_minimum_size = Vector2(0, ROW_HEIGHT)
	o.add_theme_font_size_override("font_size", FONT_SIZE)
	o.get_popup().add_theme_font_size_override("font_size", FONT_SIZE)
	var cur: Variant = get_value(key)
	for i in labels.size():
		o.add_item(labels[i], i)
		if vals[i] == cur:
			o.select(i)
	o.item_selected.connect(func(idx: int) -> void: set_value(key, vals[idx]))
	box.add_child(o)

extends CanvasLayer
## Прицел, подсказка по управлению и строка состояния для режима ПК.

const HELP := """WASD — ходить, Shift — бег, Пробел — прыжок
ЛКМ (держать) — схватить, колесо — ближе/дальше
Средняя кнопка (держать) + мышь — вращать предмет, Shift+средняя — шаг 45°
ПКМ — толкнуть / бросить схваченное
E — создать предмет, 1-9 или колесо — выбор предмета
B — мастерская машин (блоки, колёса, ускорители, предметы); в машине W/S/A/D, Shift — ускорители
Q — удалить, F — заморозить в воздухе
T — стена из ящиков, Y — домино, R — очистить всё
G — гравитация, Z — замедление времени, V — AR (камеры на ПК нет — фон чёрный)
X — инструмент (хват/сварка/верёвка/мотор/…/провод), C — снять связи
N — оружие (пистолет/АК-47/дробовик/снайперка/базука/гранатомёт), ЛКМ — огонь
M — игра по сети (создать игру / подключиться по адресу), J — задания (показать / скрыть)
Электричество: X до «Провод», клик по A, клик по B (батарея → выключатель → лампа/двигатель); выключатель — ПКМ
Пульт: батарея → корпус пульта (вход); провод от рычага/лампы канала N → потребитель; ПКМ по рычагу — канал, по красной кнопке — АВАРИЯ
Телевизор/Монитор: провод от батареи, ПКМ — канал (помехи/таблица/камера/видео); Камера: провод к экрану; видео .ogv — в user://videos
Комплект рыцаря + манекен = босс (бой под трек; продержись до конца или добей)
P — сбросить кегли; Сиденье: ПКМ — сесть, Пробел — встать; Двигатель: ПКМ — вкл/выкл
K — сохранить, L — загрузить, O — настройки, Ctrl+Z — отменить
H или F1 — скрыть подсказку, J — скрыть весь HUD, F3 — счётчик кадров, Esc — отпустить курсор"""

const CROSS_IDLE := Color(1, 1, 1, 0.8)
const CROSS_AIM := Color(0.3, 1.0, 0.4)

var _status: Label
var _help: Label
var _cross: Label
var _tool: Label
var _build: Label
var _player: Node
var _settings_panel: Control
var _panel_open := false
var _toast: Label
var _fps: Label
var _fps_t := 0.0
var _toast_tween: Tween


func _ready() -> void:
	_cross = _make_label("+", 28)
	# растёт в обе стороны — при смене «+» на «◎» прицел остаётся в центре
	_cross.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_cross.grow_vertical = Control.GROW_DIRECTION_BOTH
	_cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_cross.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_cross.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_cross.add_theme_color_override("font_color", CROSS_IDLE)

	_help = _make_label(HELP, 16)
	_help.position = Vector2(16, 12)

	_tool = _make_label("", 20)
	_tool.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_tool.position += Vector2(16, -76)

	_build = _make_label("СТРОЙКА", 24)
	_build.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_build.position += Vector2(16, -112)
	_build.add_theme_color_override("font_color", Color(1.0, 0.8, 0.2))
	_build.visible = false

	_status = _make_label("", 20)
	_status.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT)
	_status.position += Vector2(16, -44)

	_toast = _make_label("", 32)
	_toast.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	_toast.offset_top = 70.0
	_toast.offset_bottom = 120.0
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast.modulate.a = 0.0

	# счётчик кадров (F3): FPS, масштаб 3D и ступень автокачества
	_fps = _make_label("", 16)
	_fps.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_fps.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_fps.position += Vector2(-16, 12)
	_fps.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_fps.visible = false

	# метка официальной сборки: «Physics Sandbox XR 1.4 · OFFICIAL» справа внизу, полупрозрачная
	var badge := _make_label(official_badge(), 14)
	badge.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	badge.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	badge.grow_vertical = Control.GROW_DIRECTION_BEGIN
	badge.position += Vector2(-12, -8)
	badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	badge.modulate.a = 0.55

	# «Показывать подсказки» из settings.gd: при старте и при изменении
	var s = get_tree().get_first_node_in_group("settings")
	if s:
		_help.visible = bool(s.get_value("show_help"))
		s.changed.connect(func(key: String, v: Variant) -> void:
			if key == "show_help":
				_help.visible = bool(v))


func _process(_delta: float) -> void:
	if _fps.visible:
		_fps_t -= _delta / maxf(Engine.time_scale, 0.01)
		if _fps_t <= 0.0:
			_fps_t = 0.5
			var qa := get_tree().current_scene.get_node_or_null("QualityAdapt") if get_tree().current_scene else null
			var lvl: String = (" · автокачество %d" % qa.level) if qa and "level" in qa else ""
			_fps.text = "%d FPS · 3D %d%%%s · предметов %d" % [Engine.get_frames_per_second(),
					roundi(get_viewport().scaling_3d_scale * 100.0), lvl, get_tree().get_node_count_in_group("props")]
	if _player == null or not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("player")
		if _player == null:
			return
	var held = _player.get("held")
	var aim = _player.get("aim_target")
	var on_prop: bool = (held != null and is_instance_valid(held)) or (aim != null and is_instance_valid(aim))
	var want := "◎" if on_prop else "+"
	if _cross.text != want:
		_cross.text = want
		_cross.add_theme_color_override("font_color", CROSS_AIM if on_prop else CROSS_IDLE)
	var bm = _player.get("build_mode")
	var building: bool = bm is bool and bm
	# в мастерской (builder.gd) свои подсказки и курсор: старые надписи и прицел прячем
	if visible == building: # в мастерской всё своё (builder.gd), HUD прячем целиком
		visible = not building
	var tools = _player.get("tools")
	if tools != null:
		var t := "Инструмент: " + str(tools.tool_name())
		if _tool.text != t:
			_tool.text = t


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo \
			and (event.physical_keycode == KEY_H or event.physical_keycode == KEY_F1):
		_help.visible = not _help.visible
	elif event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_O:
		_toggle_settings()
	elif event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_F3:
		_fps.visible = not _fps.visible
		_fps_t = 0.0
	elif event is InputEventKey and event.pressed and not event.echo and event.physical_keycode == KEY_J:
		# скрытый вместе с HUD, но «открытый» экран настроек оставлял бы курсор свободным
		if visible and _settings_panel and _settings_panel.visible:
			_settings_panel.visible = false
		visible = not visible


## O — панель настроек (settings.gd); курсор освобождается, пока она открыта.
func _toggle_settings() -> void:
	var s = get_tree().get_first_node_in_group("settings")
	if s == null:
		return
	if _settings_panel == null:
		_settings_panel = s.make_panel()
		add_child(_settings_panel)
		# и O, и кнопка «Закрыть»: захват мыши возвращается при закрытии
		# только на реальное открытие/закрытие: J (скрыть HUD) тоже шлёт visibility_changed
		# и иначе захватывал бы курсор, отпущенный по Esc
		_settings_panel.visibility_changed.connect(func() -> void:
			var open := _settings_panel.is_visible_in_tree()
			if open != _panel_open:
				_panel_open = open
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if open else Input.MOUSE_MODE_CAPTURED)
	if not visible: # HUD скрыт по J — иначе панель «открылась» бы невидимой
		visible = true
		_settings_panel.visible = true
		return
	_settings_panel.visible = not _settings_panel.visible


func set_status(text: String) -> void:
	# «Инструмент: …» (cycle_tool) уже показан строкой инструмента — в строке статуса не дублируем, только тост
	if text.begins_with("Инструмент:"):
		_show_toast(text)
		return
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


## Текст метки официальной сборки (версия — из project.godot, application/config/version).
static func official_badge() -> String:
	return "Physics Sandbox XR %s · OFFICIAL" % str(ProjectSettings.get_setting("application/config/version", ""))


func _make_label(text: String, size: int) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_constant_override("outline_size", 6)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	add_child(l)
	return l

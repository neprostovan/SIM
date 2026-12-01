extends CanvasLayer
## Задания: цель на каждый кусок игры — кегли, мишень, мастерская, трасса, трюки, пиротехника, боссы.
## Это подсказки, а не обязаловка: песочница свободная. Справа сверху — три ближайших задания;
## J (ПК) / «Ещё» → «Задания» по кругу: панель → полный список → скрыто (запоминается). Выполнил — звезда, фанфара, следующее задание; за звёзды — звания.
## Прогресс — user://missions.cfg.
## События шлют игровые скрипты: Missions.report(get_tree(), "имя", значение).

const SAVE_PATH := "user://missions.cfg"
## [id, текст, событие, цель, способ: "sum" — копится, "max" — лучший результат]
const LIST := [
	["strike", "Сбей все 10 кеглей (страйк)", "strike", 1, "sum"],
	["bullseye", "Попади предметом в центр мишени (10 очков)", "target_points", 10, "max"],
	["build_car", "Собери машину в мастерской (B / «Ещё» → «Мастерская»)", "car_built", 1, "sum"],
	["drive", "Проедь на своей машине 300 м", "drive_m", 300, "sum"],
	["race_lap", "Проедь круг гоночной трассы (включи её в «Настройках»)", "race_lap", 1, "sum"],
	["air", "Прыжок на машине: 1.5 с в воздухе (трамплин!)", "air_time", 1.5, "max"],
	["garlic", "Хлопни 30 чесночков", "garlic", 30, "sum"],
	["tramp", "Подлети на 6 м (батут!)", "player_height", 6, "max"],
	["race_fast", "Круг трассы быстрее 40 секунд", "race_time_ok", 1, "sum"],
	["barrels", "Взорви 3 бочки с топливом за 2 секунды", "barrel_chain", 3, "max"],
	["fireworks", "Запусти 5 салютов", "firework", 5, "sum"],
	["melons", "Разбей 5 арбузов", "melon", 5, "sum"],
	["fly", "Подними машину выше 15 м (шарики или ускорители вниз)", "car_altitude", 15, "max"],
	["crash", "Разбей машины: 10 оторванных деталей", "car_parts_lost", 10, "sum"],
	["combo", "Комбо разрушения ×25 (взорви пирамиду бочек или дом!)", "combo", 25, "max"],
	["knight", "Победи Рыцаря-манекена (комплект рыцаря + манекен)", "boss_knight", 1, "sum"],
	["survive", "Продержись 60 с рядом с Бактерией", "bacteria_time", 60, "sum"],
	["bacteria", "Победи Бактерию", "boss_bacteria", 1, "sum"],
]
const RANKS := [[0, "Новичок"], [2, "Испытатель"], [5, "Механик"], [8, "Каскадёр"], [12, "Разрушитель"],
		[15, "Легенда песочницы"], [17, "Абсолютный чемпион"]]
const SHOWN := 3
## События-«разрушения»: из них копится комбо (каждое следующее в пределах COMBO_GAP с продлевает)
const DESTROY := ["destroy", "garlic", "melon", "barrel", "car_parts_lost", "firework"]
const COMBO_GAP := 1.6
const COMBO_SHOW := 5 ## с какого числа показывать надпись

var _progress := {} ## id -> число
var _done := {} ## id -> true
var _panel: PanelContainer
var _title: Label
var _lines: Array[Label] = []
var _full: PanelContainer
var _full_text: RichTextLabel
var _toast: Label
var _toast_tw: Tween
var _barrels: Array[float] = []
var _check_t := 0.0
var _hidden := false ## игрок спрятал панель
var _combo := 0
var _combo_t := 0.0
var _combo_label: Label
var _combo_best := 0


static func report(tree: SceneTree, event: String, value := 1.0) -> void:
	if tree == null:
		return
	var m := tree.get_first_node_in_group("missions")
	if m:
		m.event(event, value)


func _ready() -> void:
	add_to_group("missions")
	layer = 15
	_load()
	_build_ui()
	_refresh()


# --- События ---

func event(name: String, value := 1.0) -> void:
	if name in DESTROY:
		_bump_combo(int(maxf(value, 1.0)))
	if name == "barrel": # цепочка бочек: сколько взорвалось за последние 2 с
		var now := Time.get_ticks_msec() / 1000.0
		_barrels.append(now)
		_barrels = _barrels.filter(func(t: float) -> bool: return now - t <= 2.0)
		event("barrel_chain", _barrels.size())
		return
	var changed := false
	for m in LIST:
		if m[2] != name or _done.has(m[0]):
			continue
		var old: float = _progress.get(m[0], 0.0)
		var nv := old + value if m[4] == "sum" else maxf(old, value)
		if nv == old:
			continue
		_progress[m[0]] = nv
		changed = true
		if nv >= float(m[3]):
			_complete(m)
	if changed:
		_save()
		_refresh()


## Комбо разрушения: крупная надпись «РАЗРУШЕНИЕ ×N», растёт и трясётся; рекорд — задание «combo».
func _bump_combo(n: int) -> void:
	_combo += n
	_combo_t = COMBO_GAP
	if _combo >= COMBO_SHOW and _combo_label:
		_combo_label.visible = true
		_combo_label.text = "РАЗРУШЕНИЕ ×%d" % _combo
		var k := clampf(_combo / 40.0, 0.0, 1.0)
		_combo_label.add_theme_font_size_override("font_size", int(lerpf(34.0, 72.0, k)))
		_combo_label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.3).lerp(Color(1.0, 0.25, 0.15), k))
		_combo_label.rotation = randf_range(-0.06, 0.06)
		_combo_label.modulate.a = 1.0


func _end_combo() -> void:
	if _combo >= COMBO_SHOW:
		event("combo", _combo)
		if _combo > _combo_best:
			_combo_best = _combo
		if _combo >= 15:
			var mm = get_tree().get_first_node_in_group("memes")
			if mm:
				mm.play("sigma")
	_combo = 0
	if _combo_label:
		var tw := _combo_label.create_tween()
		tw.tween_property(_combo_label, "modulate:a", 0.0, 0.6)


func combo_now() -> int:
	return _combo


func _complete(m: Array) -> void:
	_done[m[0]] = true
	_progress[m[0]] = float(m[3])
	var stars := _done.size()
	var rank_before := _rank(stars - 1)
	var rank_now := _rank(stars)
	var text := "★ Задание выполнено!\n%s" % m[1]
	if rank_now != rank_before:
		text += "\nНовое звание: %s" % rank_now
	_show_toast(text)
	var sfx = get_tree().get_first_node_in_group("sfx")
	var p = get_tree().get_first_node_in_group("player")
	if sfx and p is Node3D:
		sfx.play("spawn", (p as Node3D).global_position, 1.0)
	var mm = get_tree().get_first_node_in_group("memes")
	if mm:
		mm.play("lucky" if rank_now == rank_before else "serious")


func _rank(stars: int) -> String:
	var r := str(RANKS[0][1])
	for e in RANKS:
		if stars >= int(e[0]):
			r = str(e[1])
	return r


## Сколько выполнено (для тестов и статистики).
func done_count() -> int:
	return _done.size()


func is_done(id: String) -> bool:
	return _done.has(id)


func reset_all() -> void:
	_progress.clear()
	_done.clear()
	_save()
	_refresh()


# --- Сохранение ---

func _load() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SAVE_PATH) != OK:
		return
	_hidden = bool(cfg.get_value("ui", "hidden", false))
	for m in LIST:
		_progress[m[0]] = float(cfg.get_value("progress", m[0], 0.0))
		if bool(cfg.get_value("done", m[0], false)):
			_done[m[0]] = true


func _save() -> void:
	var cfg := ConfigFile.new()
	for m in LIST:
		cfg.set_value("progress", m[0], _progress.get(m[0], 0.0))
		cfg.set_value("done", m[0], _done.has(m[0]))
	cfg.set_value("ui", "hidden", _hidden)
	cfg.save(SAVE_PATH)


# --- Интерфейс ---

func _build_ui() -> void:
	_panel = PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.1, 0.55)
	sb.set_corner_radius_all(10)
	sb.content_margin_left = 12
	sb.content_margin_right = 12
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	_panel.add_theme_stylebox_override("panel", sb)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_panel.offset_right = -12
	_panel.offset_top = 52
	_panel.custom_minimum_size = Vector2(330, 0)
	add_child(_panel)
	var vb := VBoxContainer.new()
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(vb)
	_title = _label(16, Color(1.0, 0.85, 0.3))
	vb.add_child(_title)
	for i in SHOWN:
		var l := _label(14, Color(0.92, 0.94, 0.97))
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.custom_minimum_size = Vector2(306, 0)
		vb.add_child(l)
		_lines.append(l)
	_toast = Label.new()
	_toast.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_toast.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_toast.offset_top = 120
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_toast.add_theme_font_size_override("font_size", 30)
	_toast.add_theme_color_override("font_color", Color(1.0, 0.88, 0.3))
	_toast.add_theme_constant_override("outline_size", 10)
	_toast.add_theme_color_override("font_outline_color", Color.BLACK)
	_toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_toast.modulate.a = 0.0
	add_child(_toast)
	_combo_label = Label.new()
	_combo_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_combo_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_combo_label.grow_vertical = Control.GROW_DIRECTION_BOTH
	_combo_label.offset_top = -170
	_combo_label.offset_bottom = -110
	_combo_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_combo_label.pivot_offset = Vector2(200, 30)
	_combo_label.add_theme_constant_override("outline_size", 14)
	_combo_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_combo_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_combo_label.visible = false
	add_child(_combo_label)
	# полный список (J / «Задания»)
	_full = PanelContainer.new()
	var fs := StyleBoxFlat.new()
	fs.bg_color = Color(0.04, 0.05, 0.08, 0.9)
	fs.set_corner_radius_all(14)
	fs.content_margin_left = 22
	fs.content_margin_right = 22
	fs.content_margin_top = 16
	fs.content_margin_bottom = 16
	_full.add_theme_stylebox_override("panel", fs)
	_full.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_full.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_full.grow_vertical = Control.GROW_DIRECTION_BOTH
	_full.custom_minimum_size = Vector2(640, 520)
	_full.visible = false
	_full.gui_input.connect(func(e: InputEvent) -> void:
		if (e is InputEventMouseButton and e.pressed) or (e is InputEventScreenTouch and e.pressed):
			_full.visible = false)
	add_child(_full)
	_full_text = RichTextLabel.new()
	_full_text.bbcode_enabled = true
	_full_text.fit_content = true
	_full_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_full_text.add_theme_font_size_override("normal_font_size", 17)
	_full_text.add_theme_font_size_override("bold_font_size", 22)
	_full.add_child(_full_text)


func _label(size: int, color: Color) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_constant_override("outline_size", 5)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return l


func _fmt(m: Array) -> String:
	var goal := float(m[3])
	var have: float = _progress.get(m[0], 0.0)
	if goal <= 1.0 and m[4] == "sum":
		return "☐ %s" % m[1]
	var shown := ("%.1f" % have) if goal < 5.0 else str(int(have))
	return "☐ %s — %s/%s" % [m[1], shown, str(m[3])]


func _refresh() -> void:
	if _title == null:
		return
	var stars := _done.size()
	_title.text = "ЗАДАНИЯ  ★ %d/%d · %s   [J]" % [stars, LIST.size(), _rank(stars)]
	var shown := 0
	for m in LIST:
		if shown >= SHOWN:
			break
		if _done.has(m[0]):
			continue
		_lines[shown].text = _fmt(m)
		_lines[shown].visible = true
		shown += 1
	for i in range(shown, SHOWN):
		_lines[i].visible = i == 0 and stars == LIST.size()
		if _lines[i].visible:
			_lines[i].text = "Все задания выполнены! Ты — %s" % _rank(stars)
	var t := "[b]Задания — ★ %d из %d · звание: %s[/b]\n\n" % [stars, LIST.size(), _rank(stars)]
	for m in LIST:
		t += ("[color=#ffd84d]★ %s[/color]\n" % m[1]) if _done.has(m[0]) else ("%s\n" % _fmt(m))
	t += "\n[color=#9aa]Звания: "
	for e in RANKS:
		t += "%s (%d★)  " % [e[1], e[0]]
	t += "\nЭто просто идеи, чем заняться — играй как хочешь. J — закрыть.[/color]"
	_full_text.text = t


## J / «Задания»: панель → полный список → скрыто → панель.
func toggle_list() -> void:
	if _full.visible:
		_full.visible = false
		_hidden = true
		_show_toast("Задания скрыты — J, чтобы вернуть")
	elif _hidden:
		_hidden = false
	else:
		_full.visible = true
	_save()
	_refresh()


func _show_toast(text: String) -> void:
	_toast.text = text
	if _toast_tw:
		_toast_tw.kill()
	_toast_tw = _toast.create_tween().set_ignore_time_scale(true)
	_toast.modulate.a = 0.0
	_toast_tw.tween_property(_toast, "modulate:a", 1.0, 0.25)
	_toast_tw.tween_interval(2.8)
	_toast_tw.tween_property(_toast, "modulate:a", 0.0, 0.8)


func _process(delta: float) -> void:
	if _combo > 0:
		_combo_t -= delta
		if _combo_t <= 0.0:
			_end_combo()
	_check_t -= delta
	if _check_t > 0.0:
		return
	_check_t = 0.25
	# в мастерской, AR/VR и при закрытом HUD панель не мешает
	var p = get_tree().get_first_node_in_group("player")
	var hide := false
	if p:
		hide = bool(p.get("build_mode")) or p.get("vr") != null or p.get("ar") != null
	_panel.visible = not hide and not _hidden
	if hide:
		_full.visible = false


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and (event as InputEventKey).physical_keycode == KEY_J:
		toggle_list()
		get_viewport().set_input_as_handled()

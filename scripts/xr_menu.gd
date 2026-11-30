extends Node3D
## Меню на запястье левой руки (VR): сетка 3D-кнопок — предметы и действия.
##
## Появляется, когда левая ладонь повёрнута к лицу (нормаль панели смотрит на камеру, угол < 40°).
## Нажатие — кончиком указательного пальца правой руки (точка в 5 см перед правым контроллером):
## кнопка срабатывает при входе точки в объём плитки, плитка вдавливается, правый контроллер
## вибрирует; повторно та же кнопка сработает только после выхода пальца из неё.
##
## Подключение: menu.setup(sandbox, left, right, camera, on_ar_toggle) — узел сам
## добавляет себя ребёнком left (если у него ещё нет родителя).

const Props := preload("res://scripts/props.gd")

const COLS := 3
## Размер ячейки сетки; число строк считается по количеству кнопок (предметов в Props.KINDS больше, чем 15 ячеек).
const CELL := Vector2(0.16 / 3.0, 0.02)
const GAP := 0.004
const TILE_DEPTH := 0.008
const PRESS_DEPTH := 0.005
const TIP_OFFSET := 0.05
const SHOW_ANGLE := 40.0 # градусы
const HIDE_ANGLE := 50.0 # гистерезис: прячем при большем угле, чтобы меню не мигало на границе
## Поза панели относительно левого контроллера: центр над ладонью (ладонь левой руки смотрит в +X),
## нормаль панели (+Z) = +X контроллера, «верх» панели = -Z контроллера (по направлению пальцев).
const PANEL_OFFSET := Vector3(0.07, 0.0, -0.05)
const PANEL_BASIS := Basis(Vector3(0, -1, 0), Vector3(0, 0, -1), Vector3(1, 0, 0))

const COLOR_KIND := Color(0.22, 0.32, 0.45)
const COLOR_ACTION := Color(0.45, 0.30, 0.18)
const COLOR_ACTIVE := Color(0.25, 0.65, 0.3)
const COLOR_BG := Color(0.08, 0.09, 0.11, 0.85)

var sandbox
var left: XRController3D
var right: XRController3D
var camera: XRCamera3D
var on_ar_toggle: Callable

## Кнопка: {root: Node3D, body: MeshInstance3D, mat: StandardMaterial3D, size: Vector2,
##          action: Callable, kind: int (-1 у действий), id: String, inside: bool}
var _buttons: Array[Dictionary] = []
var _cos_show: float = cos(deg_to_rad(SHOW_ANGLE))
var _cos_hide: float = cos(deg_to_rad(HIDE_ANGLE))


func setup(p_sandbox, p_left: XRController3D, p_right: XRController3D, p_camera: XRCamera3D, p_on_ar_toggle: Callable) -> void:
	sandbox = p_sandbox
	left = p_left
	right = p_right
	camera = p_camera
	on_ar_toggle = p_on_ar_toggle
	transform = Transform3D(PANEL_BASIS, PANEL_OFFSET)
	_build()
	visible = false
	if get_parent() == null:
		left.add_child(self)
	# метод, а не лямбда: при освобождении меню связь снимется сама
	if not sandbox.status_changed.is_connected(_on_status_changed):
		sandbox.status_changed.connect(_on_status_changed)
	_refresh()


func _on_status_changed(_text: String) -> void:
	_refresh()


# --- Построение ---

func _build() -> void:
	if not _buttons.is_empty(): # повторный setup не должен дублировать кнопки
		return
	var items: Array[Array] = []
	for i in Props.KINDS.size():
		items.append([Props.NAMES[Props.KINDS[i]], sandbox.select_kind.bind(i), i, ""])
	items.append(["Стена", func() -> void: sandbox.build_wall(_floor_ahead(1.5), _flat_forward()), -1, "wall"])
	items.append(["Домино", func() -> void: sandbox.build_dominoes(_floor_ahead(1.0), _flat_forward()), -1, "domino"])
	items.append(["Гравитация", func() -> void: sandbox.toggle_gravity(), -1, "gravity"])
	items.append(["Замедление", func() -> void: sandbox.toggle_slowmo(), -1, "slowmo"])
	items.append(["Очистить", func() -> void: sandbox.clear_all(), -1, "clear"])
	items.append(["AR", _toggle_ar, -1, "ar"])
	items.append(["Кегли", func() -> void: sandbox.challenges.reset_pins(), -1, "pins"])
	items.append(["Отмена", func() -> void: sandbox.undo(), -1, "undo"])
	items.append(["Сохр.", func() -> void: sandbox.save_scene(), -1, "save"])
	items.append(["Загр.", func() -> void: sandbox.load_scene(), -1, "load"])
	items.append(["Инструмент", _cycle_tool, -1, "tool"])
	items.append(["Оружие", _cycle_weapon, -1, "weapon"])

	var rows := ceili(items.size() / float(COLS))
	var panel := Vector2(CELL.x * COLS, CELL.y * rows)

	var bg := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(panel.x + GAP * 2.0, panel.y + GAP * 2.0, 0.003)
	bg.mesh = bm
	bg.position.z = -0.0015
	var bg_mat := _make_material(COLOR_BG)
	bg_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bg.material_override = bg_mat
	add_child(bg)

	var tile := CELL - Vector2(GAP, GAP)
	for n in items.size():
		var col := n % COLS
		var row := floori(n / float(COLS))
		var pos := Vector3(
			-panel.x / 2.0 + CELL.x * (col + 0.5),
			panel.y / 2.0 - CELL.y * (row + 0.5),
			0.0)
		_buttons.append(_make_button(items[n][0], items[n][1], items[n][2], items[n][3], pos, tile))


func _make_button(text: String, action: Callable, kind: int, id: String, pos: Vector3, size: Vector2) -> Dictionary:
	var root := Node3D.new()
	root.position = pos
	add_child(root)

	var body := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(size.x, size.y, TILE_DEPTH)
	body.mesh = bm
	body.position.z = TILE_DEPTH / 2.0
	var mat := _make_material(COLOR_KIND if kind >= 0 else COLOR_ACTION)
	body.material_override = mat
	root.add_child(body)

	var label := Label3D.new()
	label.text = text
	label.pixel_size = 0.00016
	label.font_size = 48 # крупный шрифт при малом pixel_size — чёткий текст в шлеме
	label.outline_size = 14
	label.modulate = Color(1.0, 1.0, 0.92)
	label.outline_modulate = Color.BLACK
	label.double_sided = false
	label.alpha_cut = Label3D.ALPHA_CUT_OPAQUE_PREPASS
	label.position.z = TILE_DEPTH / 2.0 + 0.0006 # чуть над лицевой гранью (в системе плитки)
	body.add_child(label)

	return {
		"root": root, "body": body, "mat": mat, "size": size,
		"action": action, "kind": kind, "id": id, "inside": false,
	}


func _make_material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	return m


# --- Работа ---

func _process(_delta: float) -> void:
	if left == null or right == null or camera == null or sandbox == null:
		return
	if not is_inside_tree() or not camera.is_inside_tree():
		return
	var to_cam := camera.global_position - global_position
	if to_cam.length_squared() < 1e-8:
		return
	var d := global_basis.z.normalized().dot(to_cam.normalized())
	var want := d > (_cos_hide if visible else _cos_show)
	if want != visible:
		visible = want
		if want:
			# палец уже мог быть внутри плитки в момент появления — не нажимаем, а только запоминаем
			_check_presses(false)
		else:
			_reset_presses()
		return
	if visible:
		_check_presses(true)


func _check_presses(allow_fire: bool) -> void:
	var tip := right.global_position + (-right.global_basis.z * TIP_OFFSET)
	var fired := false
	for b in _buttons:
		var root: Node3D = b["root"]
		var p := root.to_local(tip)
		var half: Vector2 = b["size"] / 2.0
		# объём плитки: от задней стенки панели до лицевой грани
		var now_inside := absf(p.x) <= half.x and absf(p.y) <= half.y and p.z >= -0.01 and p.z <= TILE_DEPTH
		if now_inside == b["inside"]:
			continue
		b["inside"] = now_inside
		_set_pressed(b, now_inside)
		if now_inside and allow_fire and not fired:
			fired = true
			right.trigger_haptic_pulse("haptic", 0.0, 0.3, 0.05, 0.0)
			var action: Callable = b["action"]
			if action.is_valid():
				action.call()


func _set_pressed(b: Dictionary, pressed: bool) -> void:
	var body: MeshInstance3D = b["body"]
	body.position.z = TILE_DEPTH / 2.0 - (PRESS_DEPTH if pressed else 0.0)


func _reset_presses() -> void:
	for b in _buttons:
		b["inside"] = false
		_set_pressed(b, false)


## Подсветка: выбранный предмет, выключенная гравитация, включённое замедление.
func _refresh() -> void:
	for b in _buttons:
		var kind: int = b["kind"]
		var active := false
		if kind >= 0:
			active = kind == sandbox.kind_index
		elif b["id"] == "gravity":
			active = not sandbox.gravity_on
		elif b["id"] == "slowmo":
			active = sandbox.slowmo
		var base := COLOR_KIND if kind >= 0 else COLOR_ACTION
		var mat: StandardMaterial3D = b["mat"]
		mat.albedo_color = COLOR_ACTIVE if active else base


func _toggle_ar() -> void:
	if on_ar_toggle.is_valid():
		on_ar_toggle.call()


func _cycle_weapon() -> void:
	var player = left.get_parent() if left != null else null
	if player == null or not ("tools" in player):
		return
	var text: String = player.tools.cycle_weapon()
	if "info" in player and player.info != null:
		player.info.text = text


## Игрок — XROrigin3D, родитель левого контроллера; его tools и info используем напрямую.
func _cycle_tool() -> void:
	var player = left.get_parent() if left != null else null
	if player == null or not ("tools" in player):
		return
	var text: String = player.tools.cycle_tool(1)
	if "info" in player and player.info != null:
		player.info.text = text


func _flat_forward() -> Vector3:
	var f := -camera.global_basis.z
	var flat := Vector3(f.x, 0, f.z)
	if flat.length_squared() < 1e-6: # взгляд строго вверх/вниз — берём «верх» камеры
		var u := camera.global_basis.y
		flat = Vector3(u.x, 0, u.z) * (1.0 if f.y < 0.0 else -1.0)
		if flat.length_squared() < 1e-6:
			return Vector3.FORWARD
	return flat.normalized()


func _floor_ahead(dist: float) -> Vector3:
	var p := camera.global_position + _flat_forward() * dist
	var origin := camera.get_parent() as Node3D
	var y: float = origin.global_position.y if origin != null else 0.0
	return Vector3(p.x, y, p.z)

extends Node3D
## Мастерская машин (режим стройки, B): чертёж из блоков по сетке вокруг ядра-сиденья.
## Камера летает вокруг машины; деталь ставится на грань под курсором, концевые детали
## (колёса, ускорители, крылья, фары) крепятся только к опорным блокам.
## ПК: ЛКМ — поставить, ПКМ (зажать) — вращать камеру, колесо — приблизить, Shift+ЛКМ / X — убрать,
##     R — повернуть, 1–8 — деталь, WASD — сдвинуть камеру, C — очистить, B / Enter — «В путь», Esc — выйти.
## Телефон: палец — вращать, два пальца — приблизить, тап — поставить (или убрать в режиме «Убрать»).
## Чертёж хранится в user://vehicle_blueprint.json между запусками.

const Parts := preload("res://scripts/vehicle_parts.gd")
const Vehicle := preload("res://scripts/vehicle.gd")
const Tools := preload("res://scripts/tools.gd")
const Missions := preload("res://scripts/missions.gd")

const SAVE_PATH := "user://vehicle_blueprint.json"
const PICK_LAYER := 1 << 19 ## свой слой физики: луч курсора видит только детали чертежа
const GHOST_OK := Color(0.3, 1.0, 0.5, 0.45)
const GHOST_BAD := Color(1.0, 0.3, 0.25, 0.45)

signal launched(vehicle: VehicleBody3D)
signal closed

var player: Node
var sandbox: Node
var touch := false
var parts: Array = []
var part_index := 0 ## в текущей вкладке
var tab := 0 ## 0 — детали машины, 1 — предметы песочницы
var _tabs: Array = [] ## [список деталей вкладки 0, вкладки 1]
var rot := 0
var delete_mode := false

var _root: Node3D ## чертёж: начало — центр клетки ядра
var _cam: Camera3D
var _yaw := 0.6
var _pitch := -0.45
var _dist := 6.0
var _focus := Vector3(0, 0.5, 0)
var _orbiting := false
var _ghost: Node3D
var _ghost_mat: StandardMaterial3D
var _ghost_part := ""
var _hover := {} ## {"cell", "d", "ok", "remove"}
var _mouse := Vector2.ZERO
var _ui: CanvasLayer
var _info: Label
var _palette_btns: Array[Button] = []
var _palette_box: HBoxContainer
var _scroll: ScrollContainer
var _tab_btns: Array[Button] = []
var _del_btn: Button
var _touches := {}
var _touch_moved := 0.0
var _pinch := 0.0
var _clear_armed := false


func _init() -> void:
	var items: Array[String] = []
	for k in Parts.ITEM_KINDS:
		items.append(Parts.ITEM_PREFIX + k)
	_tabs = [Parts.PALETTE, items]


func current_part() -> String:
	var list: Array = _tabs[tab]
	return str(list[clampi(part_index, 0, list.size() - 1)])


func setup(p: Node, sb: Node, at: Transform3D, is_touch: bool) -> void:
	player = p
	sandbox = sb
	touch = is_touch
	transform = at
	_load()


func _ready() -> void:
	_root = Node3D.new()
	add_child(_root)
	_build_floor()
	_cam = Camera3D.new()
	_cam.fov = 60.0
	add_child(_cam)
	_cam.current = true
	_ghost_mat = StandardMaterial3D.new()
	_ghost_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_ghost_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost_mat.albedo_color = GHOST_OK
	_ghost_mat.no_depth_test = false
	_build_ui()
	_rebuild()
	_update_cam()
	if not touch:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _exit_tree() -> void:
	if is_instance_valid(_ui):
		_ui.queue_free()


# --- Чертёж ---

func _load() -> void:
	parts = Parts.default_blueprint()
	if FileAccess.file_exists(SAVE_PATH):
		var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(SAVE_PATH))
		if typeof(data) == TYPE_ARRAY and not (data as Array).is_empty():
			var ok := true
			for d: Variant in data:
				if typeof(d) != TYPE_DICTIONARY or not Parts.valid_part(str(d.get("p", ""))) or typeof(d.get("c")) != TYPE_ARRAY:
					ok = false
					break
			if ok:
				parts = data
	_ensure_core()


func _ensure_core() -> void:
	for d in parts:
		if str(d["p"]) == "core":
			return
	parts.push_front({"p": "core", "c": [0, 0, 0], "d": 2, "r": 0})


func save() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(parts))


func _index_at(c: Vector3i) -> int:
	for i in parts.size():
		if Parts.cell_of(parts[i]) == c:
			return i
	return -1


## Высота чертежа над полом: нижний ряд клеток стоит на колёсах (≈0.4 м от пола до центра).
func _lift() -> float:
	var min_y := 0
	for d in parts:
		min_y = mini(min_y, Parts.cell_of(d).y)
	return 0.45 - min_y * Parts.CELL


## Визуал детали в _root: детали — меши vehicle_parts, предметы — «замороженный» настоящий предмет.
func _make_vis(part: String) -> Node3D:
	if Parts.is_item(part):
		return Parts.item_preview(_root, Parts.item_kind(part))
	var vis := Parts.make_visual(part)
	_root.add_child(vis)
	return vis


func _rebuild() -> void:
	for c in _root.get_children():
		c.queue_free()
	_root.position = Vector3(0, _lift(), 0)
	var mass := 0.0
	for i in parts.size():
		var d: Dictionary = parts[i]
		var part := str(d["p"])
		var pos := Vector3(Parts.cell_of(d)) * Parts.CELL
		var vis := _make_vis(part)
		vis.transform = Transform3D(Parts.basis_of(part, int(d.get("d", 2)), int(d.get("r", 0))), pos)
		mass += Parts.part_mass(part) if not Parts.is_item(part) else float(vis.get_meta("mass", 0.0))
		# невидимый кубик клетки для луча курсора (и у колёс, чтобы их можно было убрать)
		var sb := StaticBody3D.new()
		sb.collision_layer = PICK_LAYER
		sb.collision_mask = 0
		sb.position = pos
		sb.set_meta("cell", Parts.cell_of(d))
		var cs := CollisionShape3D.new()
		var bs := BoxShape3D.new()
		bs.size = Vector3.ONE * Parts.CELL
		cs.shape = bs
		sb.add_child(cs)
		_root.add_child(sb)
	_refresh_info("Деталей %d / %d · масса %d кг" % [parts.size(), Parts.MAX_PARTS, roundi(mass)])


# --- Камера ---

func _update_cam() -> void:
	_pitch = clampf(_pitch, -1.45, 0.3)
	_dist = clampf(_dist, 2.0, 18.0)
	var f := _root.position + _focus
	var off := Basis(Vector3.UP, _yaw) * Basis(Vector3.RIGHT, _pitch) * Vector3(0, 0, _dist)
	_cam.position = f + off
	_cam.look_at(global_transform * f, Vector3.UP)


func _process(delta: float) -> void:
	if not touch:
		var pan := Vector3.ZERO
		if Input.is_physical_key_pressed(KEY_W): pan.z -= 1
		if Input.is_physical_key_pressed(KEY_S): pan.z += 1
		if Input.is_physical_key_pressed(KEY_A): pan.x -= 1
		if Input.is_physical_key_pressed(KEY_D): pan.x += 1
		if Input.is_physical_key_pressed(KEY_Q): pan.y -= 1
		if Input.is_physical_key_pressed(KEY_E): pan.y += 1
		if pan != Vector3.ZERO:
			_focus += Basis(Vector3.UP, _yaw) * pan * delta * 3.0
			_focus = _focus.clamp(Vector3(-6, -1, -6), Vector3(6, 5, 6))
			_update_cam()
		_mouse = get_viewport().get_mouse_position()
	_update_hover(_mouse)


# --- Курсор: куда встанет деталь ---

func _ray(screen: Vector2) -> Dictionary:
	var from := _cam.project_ray_origin(screen)
	var q := PhysicsRayQueryParameters3D.create(from, from + _cam.project_ray_normal(screen) * 60.0, PICK_LAYER)
	q.collide_with_areas = false
	return get_world_3d().direct_space_state.intersect_ray(q)


func _update_hover(screen: Vector2) -> void:
	_hover = {}
	var part := current_part()
	var hit := _ray(screen)
	if hit.is_empty() or not (hit["collider"] as Node).has_meta("cell"):
		_show_ghost(false)
		return
	var cell: Vector3i = (hit["collider"] as Node).get_meta("cell")
	if delete_mode or (not touch and Input.is_physical_key_pressed(KEY_SHIFT)):
		_hover = {"cell": cell, "remove": true, "ok": parts[_index_at(cell)]["p"] != "core"}
		_show_ghost(true, "_remove", Vector3(cell) * Parts.CELL, Basis(), _hover["ok"])
		return
	var ln: Vector3 = (_root.global_basis.inverse() * (hit["normal"] as Vector3)).normalized()
	var d := 0
	var best := -2.0
	for i in 6:
		var dot := ln.dot(Vector3(Parts.DIRS[i]))
		if dot > best:
			best = dot
			d = i
	var target := cell + Parts.DIRS[d]
	var ok := _can_place(part, cell, target, d)
	_hover = {"cell": target, "d": d, "ok": ok, "remove": false}
	_show_ghost(true, part, Vector3(target) * Parts.CELL, Parts.basis_of(part, d, rot), ok)


func _can_place(part: String, from: Vector3i, target: Vector3i, d: int) -> bool:
	if parts.size() >= Parts.MAX_PARTS or _index_at(target) >= 0:
		return false
	var fi := _index_at(from)
	if fi < 0 or not Parts.is_solid(str(parts[fi]["p"])):
		return false # на колесо/крыло/фару ничего не крепится
	if absi(target.x) > Parts.LIMIT or absi(target.z) > Parts.LIMIT \
			or target.y < Parts.LIMIT_Y.x or target.y > Parts.LIMIT_Y.y:
		return false
	return Parts.dir_allowed(part, d)


func _show_ghost(on: bool, part := "", pos := Vector3.ZERO, b := Basis(), ok := true) -> void:
	if not on:
		if _ghost:
			_ghost.visible = false
		return
	if part != _ghost_part:
		if _ghost:
			_ghost.queue_free()
		_ghost_part = part
		if part == "_remove":
			var mi := MeshInstance3D.new()
			var bm := BoxMesh.new()
			bm.size = Vector3.ONE * Parts.CELL * 1.04
			mi.mesh = bm
			_ghost = mi
		else:
			_ghost = _make_vis(part)
			_root.remove_child(_ghost)
		var meshes: Array = []
		meshes.append_array(_ghost.find_children("*", "MeshInstance3D", true, false))
		if _ghost is MeshInstance3D:
			meshes.append(_ghost)
		for n in meshes:
			(n as MeshInstance3D).material_override = _ghost_mat
			(n as MeshInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_root.add_child(_ghost)
	elif _ghost.get_parent() != _root: # _rebuild почистил детей
		_ghost = null
		_ghost_part = ""
		_show_ghost(on, part, pos, b, ok)
		return
	_ghost.visible = true
	_ghost.transform = Transform3D(b, pos)
	var c := GHOST_OK if ok else GHOST_BAD
	if part == "_remove":
		c = Color(1.0, 0.3, 0.2, 0.35) if ok else Color(0.5, 0.5, 0.5, 0.25)
	_ghost_mat.albedo_color = c


func _rebuild_keep_ghost() -> void:
	if _ghost:
		_root.remove_child(_ghost)
	_rebuild()
	if _ghost:
		_root.add_child(_ghost)


# --- Действия ---

func click(screen: Vector2) -> void:
	_update_hover(screen)
	if _hover.is_empty() or not _hover["ok"]:
		_sfx("delete" if not _hover.is_empty() else "", 0.3)
		return
	if _hover["remove"]:
		remove_at(_hover["cell"])
	else:
		place(current_part(), _hover["cell"], _hover["d"], rot)


func place(part: String, cell: Vector3i, d: int, r: int) -> void:
	parts.append({"p": part, "c": [cell.x, cell.y, cell.z], "d": d, "r": r})
	_sfx("tool", 0.6)
	_rebuild_keep_ghost()


func remove_at(cell: Vector3i) -> void:
	var i := _index_at(cell)
	if i < 0 or str(parts[i]["p"]) == "core":
		return
	parts.remove_at(i)
	# всё, что держалось только через убранный блок, уходит вместе с ним
	var keep := Parts.connected(parts)
	var left: Array = []
	for j in parts.size():
		if keep.has(j):
			left.append(parts[j])
	parts = left
	_sfx("delete", 0.6)
	_rebuild_keep_ghost()


func rotate_part() -> void:
	rot = (rot + 1) % 4


func select_part(i: int) -> void:
	part_index = clampi(i, 0, (_tabs[tab] as Array).size() - 1)
	delete_mode = false
	_refresh_palette()


func select_tab(t: int) -> void:
	if t == tab:
		return
	tab = clampi(t, 0, _tabs.size() - 1)
	part_index = 0
	delete_mode = false
	_fill_palette()
	_refresh_palette()


func toggle_delete() -> void:
	delete_mode = not delete_mode
	_refresh_palette()


func clear_blueprint() -> void:
	if not _clear_armed:
		_clear_armed = true
		_refresh_info("Нажмите «Очистить» ещё раз — останется только ядро")
		get_tree().create_timer(3.0).timeout.connect(func() -> void: _clear_armed = false)
		return
	_clear_armed = false
	parts = [{"p": "core", "c": [0, 0, 0], "d": 2, "r": 0}]
	_rebuild_keep_ghost()


## Собрать машину на месте чертежа. null — в сетевой игре у клиента (там строит только хост).
func launch() -> VehicleBody3D:
	save()
	if sandbox == null or sandbox.net.is_client():
		return null
	var xf := global_transform * Transform3D(Basis(), _root.position)
	var v := Vehicle.create(sandbox.props_root, xf, parts)
	if sandbox.sfx:
		sandbox.sfx.attach(v, "metal")
		sandbox.sfx.play("spawn", xf.origin, 0.6)
	var items := _attach_items(v)
	if sandbox.history:
		sandbox.history.record_spawned([v] + items)
	launched.emit(v)
	Missions.report(get_tree(), "car_built", 1)
	return v


## Предметы из чертежа (связанные с ядром): настоящие тела, приваренные к машине; друг с другом
## и с машиной не сталкиваются (иначе перекрывающиеся крупные предметы расталкивали бы машину).
func _attach_items(v: VehicleBody3D) -> Array:
	var out: Array = []
	var keep := Parts.connected(parts)
	for i in parts.size():
		var part := str(parts[i]["p"])
		if not Parts.is_item(part) or not keep.has(i):
			continue
		var d: Dictionary = parts[i]
		var local := Transform3D(Parts.basis_of(part, int(d.get("d", 2)), int(d.get("r", 0))), Vector3(Parts.cell_of(d)) * Parts.CELL)
		var b := Parts.spawn_item(sandbox.props_root, Parts.item_kind(part), v.global_transform * local)
		if b == null:
			continue
		b.add_collision_exception_with(v)
		for o: RigidBody3D in out:
			b.add_collision_exception_with(o)
		Tools.make_weld(b, v, Transform3D(Basis(), b.global_position))
		out.append(b)
	v.set_meta("items", out)
	return out


func _sfx(name: String, vol: float) -> void:
	if name != "" and sandbox and sandbox.sfx:
		sandbox.sfx.play(name, global_position, vol)


# --- Ввод ---

func _unhandled_input(event: InputEvent) -> void:
	if touch:
		_touch_input(event)
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				if mb.pressed:
					click(mb.position)
			MOUSE_BUTTON_RIGHT:
				_orbiting = mb.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					_dist *= 0.9
					_update_cam()
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					_dist *= 1.1
					_update_cam()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion and _orbiting:
		var mm := event as InputEventMouseMotion
		_yaw -= mm.relative.x * 0.008
		_pitch -= mm.relative.y * 0.008
		_update_cam()
	elif event is InputEventKey and event.pressed and not event.echo:
		var code: Key = (event as InputEventKey).physical_keycode
		if code >= KEY_1 and code <= KEY_9:
			select_part(code - KEY_1)
		if code == KEY_TAB:
			select_tab(1 - tab)
		match code:
			KEY_R:
				rotate_part()
			KEY_X, KEY_DELETE:
				if not _hover.is_empty():
					var c: Vector3i = _hover["cell"]
					if not _hover["remove"]: # курсор на грани: убираем блок, на который смотрим
						c -= Parts.DIRS[int(_hover["d"])]
					remove_at(c)
			KEY_C:
				clear_blueprint()
			KEY_B, KEY_ENTER, KEY_KP_ENTER:
				player.toggle_build_mode()
			KEY_ESCAPE:
				player.toggle_build_mode(false)
		get_viewport().set_input_as_handled()


func _touch_input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		var t := event as InputEventScreenTouch
		if t.pressed:
			_touches[t.index] = t.position
			if _touches.size() == 1:
				_touch_moved = 0.0
				_mouse = t.position
			elif _touches.size() == 2:
				_pinch = _pinch_dist()
		else:
			if _touches.size() == 1 and _touch_moved < 12.0:
				click(t.position)
			_touches.erase(t.index)
		get_viewport().set_input_as_handled()
	elif event is InputEventScreenDrag:
		var g := event as InputEventScreenDrag
		_touches[g.index] = g.position
		if _touches.size() == 1:
			_touch_moved += g.relative.length()
			if _touch_moved >= 12.0:
				_yaw -= g.relative.x * 0.01
				_pitch -= g.relative.y * 0.01
				_update_cam()
			_mouse = g.position
		elif _touches.size() == 2:
			var d := _pinch_dist()
			if _pinch > 1.0 and d > 1.0:
				_dist *= _pinch / d
				_update_cam()
			_pinch = d
			_touch_moved = 999.0
		get_viewport().set_input_as_handled()


func _pinch_dist() -> float:
	var pts := _touches.values()
	return (pts[0] as Vector2).distance_to(pts[1]) if pts.size() >= 2 else 0.0


# --- Пол мастерской и интерфейс ---

func _build_floor() -> void:
	var mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2.ONE * (Parts.LIMIT * 2 + 1) * Parts.CELL
	mi.mesh = pm
	var sh := Shader.new()
	sh.code = """shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
void fragment() {
	vec2 g = abs(fract(UV * 21.0) - 0.5);
	float line = step(0.46, max(g.x, g.y));
	float edge = step(0.49, max(abs(UV.x - 0.5), abs(UV.y - 0.5)));
	ALBEDO = vec3(0.3, 0.75, 1.0);
	ALPHA = 0.06 + 0.3 * max(line, edge);
}"""
	var m := ShaderMaterial.new()
	m.shader = sh
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = Vector3(0, 0.02, 0)
	add_child(mi)


func _build_ui() -> void:
	_ui = CanvasLayer.new()
	_ui.layer = 20
	get_tree().root.add_child(_ui)
	var big := touch
	var fs := 20 if big else 15
	# палитра внизу: вкладки «Детали» / «Предметы» и прокручиваемый ряд кнопок
	var dock := VBoxContainer.new()
	dock.add_theme_constant_override("separation", 4)
	dock.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	dock.grow_vertical = Control.GROW_DIRECTION_BEGIN
	dock.offset_left = 12
	dock.offset_right = -12 - (200 if big else 180)
	dock.offset_bottom = -10
	_ui.add_child(dock)
	var tabs_row := HBoxContainer.new()
	tabs_row.add_theme_constant_override("separation", 6)
	dock.add_child(tabs_row)
	var tab_names := ["Детали машины", "Предметы: радио, шарики, бомбы и др."]
	for t in 2:
		var tb := _button(tab_names[t] + ("  [Tab]" if not big and t == 1 else ""), fs, select_tab.bind(t))
		tb.custom_minimum_size = Vector2(0, 52 if big else 34)
		tabs_row.add_child(tb)
		_tab_btns.append(tb)
	_scroll = ScrollContainer.new()
	_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_scroll.custom_minimum_size = Vector2(0, (78 if big else 50) + 14)
	dock.add_child(_scroll)
	_palette_box = HBoxContainer.new()
	_palette_box.add_theme_constant_override("separation", 6)
	_scroll.add_child(_palette_box)
	_fill_palette()
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	col.set_anchors_and_offsets_preset(Control.PRESET_CENTER_RIGHT)
	col.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	col.grow_vertical = Control.GROW_DIRECTION_BOTH
	col.position.x -= 12
	_ui.add_child(col)
	var go := _button("▶ В путь" + ("" if big else " (B)"), fs + 4, func() -> void: player.toggle_build_mode())
	go.add_theme_color_override("font_color", Color(0.5, 1.0, 0.6))
	col.add_child(go)
	col.add_child(_button("↻ Повернуть" + ("" if big else " (R)"), fs, rotate_part))
	_del_btn = _button("✕ Убрать", fs, toggle_delete)
	col.add_child(_del_btn)
	col.add_child(_button("Очистить" + ("" if big else " (C)"), fs, clear_blueprint))
	col.add_child(_button("Выйти" + ("" if big else " (Esc)"), fs, func() -> void: player.toggle_build_mode(false)))
	for b in col.get_children():
		(b as Button).custom_minimum_size = Vector2(190, 64) if big else Vector2(170, 40)
	_info = Label.new()
	_info.add_theme_font_size_override("font_size", fs)
	_info.add_theme_color_override("font_outline_color", Color.BLACK)
	_info.add_theme_constant_override("outline_size", 6)
	_info.position = Vector2(16, 12)
	_ui.add_child(_info)
	_refresh_palette()


func _fill_palette() -> void:
	for b in _palette_btns:
		b.queue_free()
	_palette_btns.clear()
	var big := touch
	var fs := 20 if big else 15
	var list: Array = _tabs[tab]
	for i in list.size():
		var label := Parts.part_name(str(list[i]))
		if not big and i < 9:
			label = "%d %s" % [i + 1, label]
		var b := _button(label, fs, select_part.bind(i))
		b.custom_minimum_size = Vector2(118, 72) if big else Vector2(0, 44)
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART if big else TextServer.AUTOWRAP_OFF
		_palette_box.add_child(b)
		_palette_btns.append(b)
	if _scroll:
		_scroll.scroll_horizontal = 0


func _button(text: String, fs: int, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", fs)
	b.pressed.connect(cb)
	return b


func _refresh_palette() -> void:
	for i in _palette_btns.size():
		var on := i == part_index and not delete_mode
		_palette_btns[i].modulate = Color(1.0, 0.85, 0.3) if on else Color(1, 1, 1, 0.85)
	for t in _tab_btns.size():
		_tab_btns[t].modulate = Color(0.55, 0.85, 1.0) if t == tab else Color(1, 1, 1, 0.7)
	if _del_btn:
		_del_btn.text = "✕ Убрать: вкл" if delete_mode else "✕ Убрать"
		_del_btn.modulate = Color(1.0, 0.5, 0.4) if delete_mode else Color.WHITE
	_refresh_info()


var _stats := ""


func _refresh_info(stats := "") -> void:
	if stats != "":
		_stats = stats
	if _info == null:
		return
	var part := current_part()
	var hint: String = Parts.HINT.get(part, "")
	if Parts.is_item(part):
		hint = "приварится к машине и будет работать как обычно"
	var how := "Тап — поставить · палец — вращать · два пальца — ближе" if touch else \
			"ЛКМ — поставить · Shift+ЛКМ / X — убрать · ПКМ — вращать · колесо — ближе · WASD/QE — сдвинуть"
	_info.text = "МАСТЕРСКАЯ · %s — %s\n%s\n%s" % [Parts.part_name(part), hint, _stats, how]

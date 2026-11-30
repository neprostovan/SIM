extends RefCounted
## Сохранение и загрузка сцены песочницы (JSON в user://).
##
## "wires": [[индекс A, индекс B, точка A, точка B, порт A, порт B], ...] — провода power.gd.
## "links": связи инструментов (tools.gd) между предметами по их индексам в "props":
##   {"type": "weld"|"motor", "a", "b" (-1 — мир), "xform": положение джоинта в осях тела A, "speed"? (мотор)}
##   {"type": "rope", "a", "b" (-1 — мир), "pa": точка на A, "pb": точка на B (или мировая), "len"}
##   Связи с деталями конструкций (рука манекена, колесо машинки) не сохраняются: у деталей нет индекса.
##   магнит:          {"magnet": transform}
##   простыня:        {"contraption": "sheet", "origin"} — только место, складки не сохраняются
## Формат одного предмета — item_to_dict / item_from_dict (их же использует history.gd для отмены):
##   обычный предмет: {"kind", "transform", "linear_velocity", "angular_velocity", "freeze", "color"?}
##   машина мастерской: {"contraption": "vehicle", "origin", "blueprint": чертёж vehicle_parts.gd}
##   конструкция:     {"contraption": имя, "origin": transform, "color"? (машинка), "pose"? (манекен:
##                    transform частей)} — пересоздаётся целиком.

const Props := preload("res://scripts/props.gd")
const Contraptions := preload("res://scripts/contraptions.gd")
const Fan := preload("res://scripts/fan.gd")
const Tools := preload("res://scripts/tools.gd")
const Cloth := preload("res://scripts/cloth.gd")
const Vehicle := preload("res://scripts/vehicle.gd")

const PATH_FMT := "user://sandbox_slot_%d.json"
const VERSION := 1


static func _path(slot: int) -> String:
	return PATH_FMT % slot


static func has_slot(slot: int) -> bool:
	return FileAccess.file_exists(_path(slot))


## Сохраняет все предметы группы "props" в слот. Возвращает true при успехе.
static func save(tree: SceneTree, slot: int) -> bool:
	var items: Array = []
	var index := {} # instance_id -> индекс в items (для проводов)
	for n in tree.get_nodes_in_group("props"):
		var item := item_to_dict(n)
		if not item.is_empty():
			index[n.get_instance_id()] = items.size()
			items.append(item)
	# провода электросети (power.gd): пары индексов предметов + точки крепления и порты
	var wires: Array = []
	var pw := tree.get_first_node_in_group("power")
	if pw:
		for w in pw.wires():
			if not is_instance_valid(w.a) or not is_instance_valid(w.b):
				continue
			var ia: int = index.get(w.a.get_instance_id(), -1)
			var ib: int = index.get(w.b.get_instance_id(), -1)
			if ia >= 0 and ib >= 0:
				wires.append([ia, ib, _v_to_arr(w.local_a), _v_to_arr(w.local_b), w.port_a, w.port_b])

	var links := _links_to_array(tree, index)

	var f := FileAccess.open(_path(slot), FileAccess.WRITE)
	if f == null:
		push_warning("Не удалось открыть слот %d для записи" % slot)
		return false
	var ok := f.store_string(JSON.stringify({"version": VERSION, "props": items, "wires": wires, "links": links}, "", false, true))
	f.close()
	return ok


## Заменяет текущие предметы сохранёнными. Возвращает количество или -1, если слота нет/он битый.
static func load_into(tree: SceneTree, parent: Node, slot: int) -> int:
	if not has_slot(slot):
		return -1
	var text := FileAccess.get_file_as_string(_path(slot))
	var data: Variant = JSON.parse_string(text)
	if typeof(data) != TYPE_DICTIONARY or typeof(data.get("props")) != TYPE_ARRAY:
		push_warning("Слот %d повреждён" % slot)
		return -1

	for n in tree.get_nodes_in_group("props"):
		# Убираем из группы сразу, чтобы старые тела не мешали до конца кадра.
		n.remove_from_group("props")
		n.queue_free()

	var count := 0
	var made: Array = [] # индекс предмета в файле -> первое тело (или null)
	for item in data["props"]:
		var nodes := item_from_dict(parent, item)
		made.append(nodes[0] if not nodes.is_empty() else null)
		if not nodes.is_empty():
			count += 1
	var pw := tree.get_first_node_in_group("power")
	if pw and typeof(data.get("wires")) == TYPE_ARRAY:
		for w: Variant in data["wires"]:
			if typeof(w) != TYPE_ARRAY or (w as Array).size() < 6:
				continue
			var ia := int(w[0])
			var ib := int(w[1])
			if ia < 0 or ib < 0 or ia >= made.size() or ib >= made.size() or made[ia] == null or made[ib] == null:
				continue
			pw.connect_wire(made[ia], made[ib], _arr_to_v(w[2]), _arr_to_v(w[3]), int(w[4]), int(w[5]))
	if typeof(data.get("links")) == TYPE_ARRAY:
		_links_from_array(data["links"], made)
	return count


## Сварка, моторы и верёвки (группа Tools.LINK_GROUP) -> массив словарей. index: instance_id тела -> индекс.
static func _links_to_array(tree: SceneTree, index: Dictionary) -> Array:
	var out: Array = []
	for n in tree.get_nodes_in_group(Tools.LINK_GROUP):
		if n.is_queued_for_deletion() or not n.has_meta(Tools.LINK_KIND):
			continue
		var a: Variant = n.get_meta("tool_a", false)
		var b: Variant = n.get_meta("tool_b", false)
		if not is_instance_valid(a) or not index.has((a as Object).get_instance_id()):
			continue
		var ib := -1 # мир
		if n.has_meta("tool_b"): # к миру meta нет: set_meta(…, null) её не создаёт
			if not is_instance_valid(b) or not index.has((b as Object).get_instance_id()):
				continue
			ib = index[(b as Object).get_instance_id()]
		var link := {"type": str(n.get_meta(Tools.LINK_KIND)), "a": index[(a as Object).get_instance_id()], "b": ib}
		if n is Tools.RopeLink:
			var r := n as Tools.RopeLink
			link["pa"] = _v_to_arr(r.local_a)
			link["pb"] = _v_to_arr(r.local_b)
			link["len"] = r.length
		elif n is Joint3D:
			var j := n as Joint3D
			link["xform"] = _t_to_arr((a as Node3D).global_transform.affine_inverse() * j.global_transform)
			if j is HingeJoint3D:
				link["speed"] = (j as HingeJoint3D).get_param(HingeJoint3D.PARAM_MOTOR_TARGET_VELOCITY)
		else:
			continue
		out.append(link)
	return out


## made: индекс предмета в файле -> тело (или null). Битые и неполные записи пропускаются.
static func _links_from_array(links: Array, made: Array) -> void:
	for l: Variant in links:
		if typeof(l) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = l
		var ia := int(d.get("a", -1))
		var ib := int(d.get("b", -1))
		if ia < 0 or ia >= made.size() or ib >= made.size():
			continue
		var a := made[ia] as RigidBody3D
		var b: RigidBody3D = (made[ib] as RigidBody3D) if ib >= 0 else null
		if a == null or (ib >= 0 and b == null) or a == b:
			continue
		match str(d.get("type", "")):
			"weld":
				Tools.make_weld(a, b, a.global_transform * _arr_to_t(d.get("xform", [])))
			"motor":
				Tools.make_motor(a, b, a.global_transform * _arr_to_t(d.get("xform", [])),
						float(d.get("speed", Tools.MOTOR_SPEED)))
			"rope":
				Tools.make_rope(a, b, _arr_to_v(d.get("pa", [])), _arr_to_v(d.get("pb", [])), float(d.get("len", 1.0)))


## Один предмет группы "props" -> словарь. Пустой словарь — сохранять нечего: узел освобождён/удаляется,
## не в "props", деталь конструкции (она пересоздаётся по главному телу) или тело без meta "kind" (обломки).
static func item_to_dict(node: Variant) -> Dictionary:
	if not is_instance_valid(node) or not (node is Node3D):
		return {}
	var n3 := node as Node3D
	if n3.is_queued_for_deletion() or not n3.is_in_group("props") or n3.has_meta("contraption_part"):
		return {}
	if n3.has_meta("contraption"):
		var cname := str(n3.get_meta("contraption"))
		var origin: Transform3D
		if cname in ["seesaw", "fan"] and n3.has_meta("contraption_origin"):
			# опора качелей и вентилятор статичны: по наклонённой доске origin ушёл бы в пол
			origin = n3.get_meta("contraption_origin")
		else:
			var off: Transform3D = n3.get_meta("contraption_offset", Transform3D.IDENTITY)
			origin = n3.global_transform * off.affine_inverse()
		var citem := {"contraption": cname, "origin": _t_to_arr(origin)}
		# случайный цвет краски есть только у машинки (свой материал корпуса, общий лишь с кабиной);
		# у остальных конструкций материалы фиксированные или общие (shared_material) — их не трогаем
		if cname == "car":
			_store_color(citem, n3)
		elif cname == "vehicle": # машина из мастерской: чертёж (уже без оторванных деталей)
			citem["blueprint"] = n3.get_meta("blueprint", [])
		elif cname == "ragdoll":
			var pose := Contraptions.ragdoll_pose(n3)
			if not pose.is_empty():
				var arr: Array = []
				for t: Transform3D in pose:
					arr.append(_t_to_arr(t))
				citem["pose"] = arr
		return citem
	if n3 is SoftBody3D:
		# простыня: сохраняем только место (середина между двумя противоположными углами), складки — нет
		# (в дереве SoftBody3D заменяет PlaneMesh своим ArrayMesh; первая и последняя вершины — углы по диагонали)
		var sb := n3 as SoftBody3D
		var am := sb.mesh as ArrayMesh
		var last := am.surface_get_array_len(0) - 1 if am and am.get_surface_count() > 0 else 0
		var mid := (sb.get_point_transform(0) + sb.get_point_transform(maxi(last, 0))) * 0.5
		return {"contraption": "sheet", "origin": _t_to_arr(Transform3D(Basis(), mid + Vector3.UP * 0.05))}
	if n3.get_meta(Tools.MAGNET_META, false):
		return {"magnet": _t_to_arr(n3.global_transform)}
	var body := n3 as RigidBody3D
	if body == null or not body.has_meta("kind"):
		return {}
	var item := {
		"kind": str(body.get_meta("kind")),
		"transform": _t_to_arr(body.global_transform),
		"linear_velocity": _v_to_arr(body.linear_velocity),
		"angular_velocity": _v_to_arr(body.angular_velocity),
		"freeze": body.freeze,
	}
	_store_color(item, body)
	return item


## Цвет (albedo) своего материала меша "Mesh" -> item["color"]. Вид материала (дерево, металл…)
## и масса задаются видом предмета при пересоздании, поэтому их не сохраняем.
static func _store_color(item: Dictionary, body: Node) -> void:
	var mi := body.get_node_or_null("Mesh") as MeshInstance3D
	if mi == null:
		return
	var mat := mi.material_override as StandardMaterial3D
	if mat != null:
		var c := mat.albedo_color
		item["color"] = [c.r, c.g, c.b, c.a]


static func _apply_color(item: Dictionary, body: Node) -> void:
	var col: Variant = item.get("color")
	if typeof(col) != TYPE_ARRAY or col.size() < 3 or body == null:
		return
	var mi := body.get_node_or_null("Mesh") as MeshInstance3D
	if mi == null:
		return
	var mat := mi.material_override as StandardMaterial3D
	if mat != null:
		var a: float = float(col[3]) if col.size() > 3 else 1.0
		mat.albedo_color = Color(float(col[0]), float(col[1]), float(col[2]), a)
		body.remove_meta("sfx_col") # кэш цвета пыли sfx.gd — по новому цвету


## Словарь item_to_dict -> узлы в сцене (для конструкции — все её тела). Пустой массив — не удалось.
static func item_from_dict(parent: Node, d: Variant) -> Array:
	if typeof(d) != TYPE_DICTIONARY or parent == null:
		return []
	var item: Dictionary = d
	if item.has("magnet"):
		return [Tools.make_magnet(parent, _arr_to_t(item["magnet"]))]
	if item.has("contraption"):
		var o := _arr_to_t(item.get("origin", []))
		var made: Array = []
		match str(item["contraption"]):
			"ragdoll": made = Contraptions.ragdoll(parent, o.origin, o.basis)
			"car": made = [Contraptions.car(parent, o.origin, o.basis)]
			"balloon": made = [Contraptions.balloon(parent, o.origin)]
			"super_balloon": made = [Contraptions.super_balloon(parent, o.origin)]
			"seesaw": made = Contraptions.seesaw(parent, o.origin, o.basis)
			"fan": made = [Fan.create(parent, o.origin, o.basis)]
			"sheet": return [Cloth.sheet(parent, o.origin)]
			"vehicle":
				var bp: Variant = item.get("blueprint", [])
				if typeof(bp) != TYPE_ARRAY:
					return []
				made = [Vehicle.create(parent, o, bp)]
			_: return []
		if str(item["contraption"]) == "car" and not made.is_empty():
			_apply_color(item, made[0] as Node)
		elif str(item["contraption"]) == "ragdoll" and typeof(item.get("pose")) == TYPE_ARRAY:
			var pose: Array = []
			for a: Variant in item["pose"]:
				if typeof(a) != TYPE_ARRAY or (a as Array).size() < 12:
					pose.clear() # битая поза -> прямой манекен, а не часть в начале координат
					break
				pose.append(_arr_to_t(a))
			Contraptions.apply_ragdoll_pose(made, pose)
		# звуки ударов — как у main.spawn для конструкций
		var sfx: Node = parent.get_tree().get_first_node_in_group("sfx") if parent.is_inside_tree() else null
		if sfx != null and sfx.has_method("attach"):
			for b in made:
				if b is RigidBody3D:
					sfx.attach(b, "wood")
		return made
	var t := _arr_to_t(item.get("transform", []))
	var body := Props.spawn(parent, str(item.get("kind", "")), t.origin, t.basis)
	if body == null:
		return []
	body.set_meta("kind", str(item["kind"]))
	body.linear_velocity = _arr_to_v(item.get("linear_velocity", []))
	body.angular_velocity = _arr_to_v(item.get("angular_velocity", []))
	body.freeze = bool(item.get("freeze", false))
	_apply_color(item, body)
	return [body]


static func _v_to_arr(v: Vector3) -> Array:
	return [v.x, v.y, v.z]


static func _arr_to_v(a: Variant) -> Vector3:
	if typeof(a) != TYPE_ARRAY or a.size() < 3:
		return Vector3.ZERO
	return Vector3(float(a[0]), float(a[1]), float(a[2]))


## Формат: 9 чисел базиса по строкам осей (x, y, z) + 3 числа origin.
static func _t_to_arr(t: Transform3D) -> Array:
	var b := t.basis
	return [b.x.x, b.x.y, b.x.z, b.y.x, b.y.y, b.y.z, b.z.x, b.z.y, b.z.z,
			t.origin.x, t.origin.y, t.origin.z]


static func _arr_to_t(a: Variant) -> Transform3D:
	if typeof(a) != TYPE_ARRAY or a.size() < 12:
		return Transform3D.IDENTITY
	var f: Array = []
	for x in a:
		f.append(float(x))
	return Transform3D(
			Basis(Vector3(f[0], f[1], f[2]), Vector3(f[3], f[4], f[5]), Vector3(f[6], f[7], f[8])),
			Vector3(f[9], f[10], f[11]))

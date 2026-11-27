extends Node
## История действий для «Отменить» (до MAX_STEPS шагов). Узел в группе "history".
##
## Запись — {"type": "spawned", "ids": [instance_id...]} или {"type": "removed", "items": [...]}.
## Тела храним по instance_id: освобождённое тело даёт null в instance_from_id, а не ошибку.
## items — словари SaveLoad.item_to_dict (общий формат с сохранением) + служебное поле "_ids":
## id всех тел, которые этот предмет представлял (для конструкции — все её части).
## При отмене удаления:
##   - уцелевшие части той же конструкции удаляются (конструкция пересоздаётся целиком, без задвоения);
##   - id старых тел во всех оставшихся записях заменяются на id новых, так что следующая отмена
##     «создания» уберёт и восстановленные тела.
##
## Подключение: main.gd (spawn/build_wall/build_dominoes -> record_spawned, clear_all -> record_removed,
## undo()), desktop_player.gd delete_target -> record_removed(History.snapshot_of([b])) до queue_free.

const SaveLoad := preload("res://scripts/save_load.gd")

const MAX_STEPS := 30

var _steps: Array[Dictionary] = []


func _ready() -> void:
	add_to_group("history")


func can_undo() -> bool:
	return not _steps.is_empty()


func clear() -> void:
	_steps.clear()


## Запомнить созданное одним действием (стена/домино — одна запись со всеми телами).
## null и освобождённые элементы пропускаются; пустая запись не создаётся.
func record_spawned(bodies: Array) -> void:
	var ids: Array = []
	for b in bodies:
		if is_instance_valid(b) and b is Node:
			var id: int = (b as Object).get_instance_id()
			if not ids.has(id):
				ids.append(id)
	if not ids.is_empty():
		_push({"type": "spawned", "ids": ids})


## Запомнить удаляемое: snapshot — результат snapshot_of(), снятый ДО queue_free.
func record_removed(snapshot: Array) -> void:
	if not snapshot.is_empty():
		_push({"type": "removed", "items": snapshot})


## Снимок тел в формате SaveLoad.item_to_dict. Узлы вне "props", удаляемые, освобождённые и обломки
## без "kind" пропускаются. Деталь конструкции даёт снимок всей конструкции (по главному телу),
## каждая конструкция попадает в снимок один раз.
static func snapshot_of(bodies: Array) -> Array:
	var items: Array = []
	var seen := {}
	var graph := {} # строится лениво, один раз на вызов
	for n in bodies:
		if not is_instance_valid(n) or not (n is Node3D):
			continue
		var n3 := n as Node3D
		if n3.is_queued_for_deletion() or not n3.is_in_group("props"):
			continue
		if seen.has(n3.get_instance_id()):
			continue
		var main: Node3D = n3
		var members: Array = [n3]
		if n3.has_meta("contraption") or n3.has_meta("contraption_part"):
			if graph.is_empty():
				graph = _joint_graph(n3.get_tree())
			members = _construction_of(n3, graph)
			main = null
			for m in members:
				if (m as Node).has_meta("contraption"):
					main = m
					break
			if main == null:
				continue # деталь без главного тела — восстановить нечего
		var item := SaveLoad.item_to_dict(main)
		if item.is_empty():
			continue
		var ids: Array = []
		for m in members:
			var id: int = (m as Object).get_instance_id()
			seen[id] = true
			ids.append(id)
		item["_ids"] = ids
		items.append(item)
	return items


## Откатывает последнюю запись. Возвращает текст для тоста.
func undo(main: Node3D) -> String:
	while not _steps.is_empty():
		var step: Dictionary = _steps.pop_back()
		if step["type"] == "spawned":
			var n := 0
			for id in step["ids"]:
				if _free_id(id):
					n += 1
			if n > 0:
				return "Отменено: создание %s" % _count_text(n)
			# всё уже удалено иначе (вытеснено лимитом, упало за край) — откатываем следующую
			continue
		var parent: Node = main.get("props_root")
		if not is_instance_valid(parent):
			parent = main
		var restored := 0
		for item in step["items"]:
			if typeof(item) != TYPE_DICTIONARY:
				continue
			var old_ids: Array = item.get("_ids", [])
			for id in old_ids:
				_free_id(id) # уцелевшие части конструкции — иначе задвоение
			var made := SaveLoad.item_from_dict(parent, item)
			if made.is_empty():
				continue
			restored += 1
			var new_ids: Array = []
			for b in made:
				if is_instance_valid(b):
					new_ids.append((b as Object).get_instance_id())
			_remap(old_ids, new_ids)
		return "Отменено: удаление %s" % _count_text(restored)
	return "Нечего отменять"


func _push(step: Dictionary) -> void:
	_steps.append(step)
	while _steps.size() > MAX_STEPS:
		_steps.pop_front()


## Удалить тело по id, если оно ещё живо. true — удалено.
static func _free_id(id: Variant) -> bool:
	if typeof(id) != TYPE_INT:
		return false
	var o := instance_from_id(id)
	if not is_instance_valid(o) or not (o is Node):
		return false
	var node := o as Node
	if node.is_queued_for_deletion():
		return false
	node.remove_from_group("props")
	node.queue_free()
	return true


## Старые тела пересозданы: во всех оставшихся записях их id заменяются на id новых.
func _remap(old_ids: Array, new_ids: Array) -> void:
	if old_ids.is_empty():
		return
	for step in _steps:
		if step["type"] == "spawned":
			step["ids"] = _replace_ids(step["ids"], old_ids, new_ids)
		else:
			for item in step["items"]:
				if typeof(item) == TYPE_DICTIONARY and item.has("_ids"):
					item["_ids"] = _replace_ids(item["_ids"], old_ids, new_ids)


static func _replace_ids(list: Array, old_ids: Array, new_ids: Array) -> Array:
	var hit := false
	var out: Array = []
	for id in list:
		if old_ids.has(id):
			hit = true
		else:
			out.append(id)
	if hit:
		for id in new_ids:
			if not out.has(id):
				out.append(id)
	return out if hit else list


## Связи джоинтов конструкций: id тела -> [соседи]. Джоинты contraptions.gd — дети тела A
## (джоинты инструментов tools.gd висят на родителе тел и сюда не попадают).
static func _joint_graph(tree: SceneTree) -> Dictionary:
	var g := {}
	if tree == null:
		return g
	for n in tree.get_nodes_in_group("props"):
		if not is_instance_valid(n) or n.is_queued_for_deletion():
			continue
		if not (n.has_meta("contraption") or n.has_meta("contraption_part")):
			continue
		for c in n.get_children():
			var j := c as Joint3D
			if j == null:
				continue
			var a := j.get_node_or_null(j.node_a)
			var b := j.get_node_or_null(j.node_b)
			if a == null or b == null or a == b:
				continue
			if not (b.has_meta("contraption") or b.has_meta("contraption_part")):
				continue
			_link(g, a, b)
			_link(g, b, a)
	return g


static func _link(g: Dictionary, a: Node, b: Node) -> void:
	var id := a.get_instance_id()
	if not g.has(id):
		g[id] = []
	(g[id] as Array).append(b)


## Все тела конструкции, связанной со start джоинтами. Через чужое главное тело не проходим
## (две приваренные друг к другу конструкции не сливаются в одну).
static func _construction_of(start: Node3D, g: Dictionary) -> Array:
	var out: Array = [start]
	var seen := {start.get_instance_id(): true}
	var main_id := start.get_instance_id() if start.has_meta("contraption") else 0
	var i := 0
	while i < out.size():
		var cur: Node = out[i]
		i += 1
		for nb in g.get(cur.get_instance_id(), []):
			if not is_instance_valid(nb) or (nb as Node).is_queued_for_deletion() or not (nb as Node).is_in_group("props"):
				continue
			var id: int = (nb as Object).get_instance_id()
			if seen.has(id):
				continue
			if (nb as Node).has_meta("contraption"):
				if main_id != 0:
					continue
				main_id = id
			seen[id] = true
			out.append(nb)
	return out


## «1 предмета», «30 предметов» — родительный падеж после «создание/удаление».
static func _count_text(n: int) -> String:
	return "%d %s" % [n, "предмета" if n % 10 == 1 and n % 100 != 11 else "предметов"]

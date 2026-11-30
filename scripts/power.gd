extends Node
## Электросеть: граф проводов между предметами (создаётся в main._ready, группа "power").
## Узел запитан, если связан проводами с батареей ("battery") по пути, где все выключатели
## ("switch") включены: выключатель — проводник, только когда on; батарея, лампы, двигатели и
## прочие предметы — обычные узлы (проводят). Пересчёт (BFS) — только по событиям: новый/удалённый
## провод, щелчок выключателя, удаление предмета. Потребителям зовётся set_powered(bool), лампам
## дополнительно set_light(bool) — живой свет OmniLight3D только у первых MAX_LIGHTS ламп.
## Провод — визуал Wire (тонкий кабель без физики) в группе "tool_links" с meta tool_a/tool_b,
## поэтому «Снять связи» (tools.unjoin) снимает и провода. Рвётся при растяжении > 3×длина + 1 м.

const MAX_LIGHTS := 8

var _wires: Array[Wire] = []
## instance_id -> узел, которому в прошлый раз сказали set_powered(true)
var _powered := {}
## instance_id -> узел, который был в графе проводов при прошлом пересчёте
var _seen := {}
var _queued := false
var _multi := {} # пульты в сети на прошлом пересчёте


func _init() -> void:
	add_to_group("power")


## Соединить a и b проводом (точки крепления — в локальных координатах тел).
## У предметов с портами (пульт: port_at(local) -> int) порт берётся по точке крепления,
## если не задан явно (port_a/port_b = -1). false — нельзя или такой провод уже есть.
func connect_wire(a: Node3D, b: Node3D, local_a := Vector3.ZERO, local_b := Vector3.ZERO, port_a := -1, port_b := -1) -> bool:
	if not _alive(a) or not _alive(b) or a == b:
		return false
	if port_a < 0 and a.has_method("port_at"):
		port_a = a.port_at(local_a)
	if port_b < 0 and b.has_method("port_at"):
		port_b = b.port_at(local_b)
	for w in _wires:
		if (w.a == a and w.b == b and w.port_a == port_a and w.port_b == port_b) 				or (w.a == b and w.b == a and w.port_a == port_b and w.port_b == port_a):
			return false
	var w := Wire.new()
	w.name = "Wire"
	w.power = self
	w.a = a
	w.b = b
	w.local_a = local_a
	w.local_b = local_b
	w.port_a = port_a
	w.port_b = port_b
	w.length = maxf(a.to_global(local_a).distance_to(b.to_global(local_b)), 0.05)
	w.add_to_group("tool_links")
	w.set_meta("tool_a", a)
	w.set_meta("tool_b", b)
	_wires.append(w)
	a.get_parent().add_child(w, true)
	# провод умирает вместе с любым концом; его tree_exiting сам уберёт его из сети
	a.tree_exiting.connect(w.queue_free, CONNECT_ONE_SHOT)
	b.tree_exiting.connect(w.queue_free, CONNECT_ONE_SHOT)
	w.tree_exiting.connect(_on_wire_exiting.bind(w), CONNECT_ONE_SHOT)
	recompute()
	return true


## Убрать все провода предмета n. Возвращает их число.
func remove_wires_of(n: Node) -> int:
	var cnt := 0
	for w in _wires.duplicate():
		if w.a == n or w.b == n:
			_wires.erase(w)
			w.queue_free()
			cnt += 1
	if cnt > 0:
		recompute()
	return cnt


func remove_wire(w: Wire) -> void:
	if _wires.has(w):
		_wires.erase(w)
		w.queue_free()
		recompute()


func has_wires(n: Node) -> bool:
	for w in _wires:
		if w.a == n or w.b == n:
			return true
	return false


func wires() -> Array[Wire]:
	return _wires


## Вершина графа: сам предмет или (у предметов с портами) строка "id:порт".
static func _key(n: Node, port: int) -> Variant:
	if n.has_method("port_at"):
		return "%d:%d" % [n.get_instance_id(), maxi(port, 0)]
	return n


static func _link(adj: Dictionary, x: Variant, y: Variant) -> void:
	if not adj.has(x):
		adj[x] = []
	if not adj.has(y):
		adj[y] = []
	adj[x].append(y)
	adj[y].append(x)


## BFS от всех батарей по проводам; выключенный выключатель не пропускает ток дальше,
## пульт соединяет вход (порт 0) с выходом канала N, только когда рычаг N включён.
func recompute() -> void:
	_queued = false
	var adj := {} # вершина -> Array[вершина]
	var multi := {} # предметы с портами: instance_id -> Node
	for w in _wires.duplicate():
		if not _alive(w.a) or not _alive(w.b) or w.is_queued_for_deletion():
			_wires.erase(w)
			continue
		for n: Node in [w.a, w.b]:
			if n.has_method("port_at"):
				multi[n.get_instance_id()] = n
		_link(adj, _key(w.a, w.port_a), _key(w.b, w.port_b))
	for id in multi:
		var m: Node = multi[id]
		for e: Array in m.internal_edges():
			_link(adj, _key(m, e[0]), _key(m, e[1]))
	var lit := {} # вершина -> true
	var queue: Array = []
	for n in adj:
		if n is Node and str(n.get_meta("kind", "")) == "battery":
			lit[n] = true
			queue.append(n)
	while not queue.is_empty():
		var n: Variant = queue.pop_front()
		if n is Node and not _conducts(n):
			continue
		for m in adj[n]:
			if not lit.has(m):
				lit[m] = true
				queue.append(m)
	# выключенный выключатель сам «запитан» не считается
	for n in lit.keys():
		if n is Node and not _conducts(n):
			lit.erase(n)
	var lights := 0
	var now := {}
	for n in lit:
		if not (n is Node):
			continue
		now[n.get_instance_id()] = n
		if n.has_method("set_powered"):
			n.set_powered(true)
		if n.has_method("set_light"):
			n.set_light(lights < MAX_LIGHTS)
			lights += 1
	for n in adj: # подключённые, но без тока (в т.ч. двигатель, включённый руками до подключения)
		if n is Node and not lit.has(n) and n.has_method("set_powered"):
			n.set_powered(false)
	for id in _powered:
		if now.has(id) or (is_instance_valid(_powered[id]) and adj.has(_powered[id])):
			continue
		var n: Variant = _powered[id]
		if is_instance_valid(n) and n.has_method("set_powered"):
			n.set_powered(false)
	_powered = now
	# у кого сняли последний провод (и тока не было): сообщаем, чтобы прибор перечитал своё состояние —
	# радио без провода снова играет само
	var seen := {}
	for n in adj:
		if n is Node:
			seen[n.get_instance_id()] = n
	for id in _seen:
		var gone: Variant = _seen[id]
		if not seen.has(id) and is_instance_valid(gone) and gone.has_method("set_powered"):
			gone.set_powered(false)
	_seen = seen
	# пульты: какие порты под током (и тем, у кого провода сняли, — пусто)
	for id in multi:
		var m: Node = multi[id]
		var ports := {}
		var prefix := "%d:" % id
		for k in lit:
			if k is String and (k as String).begins_with(prefix):
				ports[int((k as String).substr(prefix.length()))] = true
		m.set_ports_powered(ports)
	for id in _multi:
		if not multi.has(id) and is_instance_valid(_multi[id]):
			_multi[id].set_ports_powered({})
	_multi = multi


## Отложенный пересчёт (из сигналов удаления — конец кадра, один раз).
func request_recompute() -> void:
	if not _queued:
		_queued = true
		recompute.call_deferred()


func _on_wire_exiting(w: Wire) -> void:
	if _wires.has(w):
		_wires.erase(w)
	request_recompute()


static func _conducts(n: Node) -> bool:
	if str(n.get_meta("kind", "")) == "switch":
		return bool(n.get("on"))
	return true


static func _alive(n: Variant) -> bool:
	return is_instance_valid(n) and (n as Node).is_inside_tree() and not (n as Node).is_queued_for_deletion()


## Провод: тонкий тёмный кабель между точками крепления, без физических сил.
class Wire extends MeshInstance3D:
	const RADIUS := 0.006
	static var _mesh: CylinderMesh
	static var _mat: StandardMaterial3D

	var power: Node
	var a: Node3D
	var b: Node3D
	var local_a := Vector3.ZERO
	var local_b := Vector3.ZERO
	var port_a := -1
	var port_b := -1
	var length := 1.0
	var _vis_a := Vector3.INF
	var _vis_b := Vector3.INF

	func _ready() -> void:
		top_level = true
		if _mesh == null:
			_mesh = CylinderMesh.new()
			_mesh.top_radius = RADIUS
			_mesh.bottom_radius = RADIUS
			_mesh.height = 1.0
			_mesh.radial_segments = 5
			_mesh.rings = 1
			_mat = StandardMaterial3D.new()
			_mat.albedo_color = Color(0.08, 0.08, 0.09)
			_mat.roughness = 0.6
		mesh = _mesh
		material_override = _mat
		cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_process(0.0)

	func _process(_delta: float) -> void:
		if not is_instance_valid(a) or not is_instance_valid(b):
			return
		var pa := a.to_global(local_a)
		var pb := b.to_global(local_b)
		if pa == _vis_a and pb == _vis_b:
			return
		_vis_a = pa
		_vis_b = pb
		var d := pb - pa
		var l := d.length()
		if l > length * 3.0 + 1.0: # растянули — провод рвётся
			if power:
				power.remove_wire(self)
			else:
				queue_free()
			return
		visible = l > 0.001
		if not visible:
			return
		var y := d / l
		var x := y.cross(Vector3.FORWARD if absf(y.z) < 0.9 else Vector3.RIGHT).normalized()
		var z := x.cross(y)
		global_transform = Transform3D(Basis(x, y * l, z), (pa + pb) * 0.5)

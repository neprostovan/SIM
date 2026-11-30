extends RefCounted
## Детали машины из мастерской (builder.gd → vehicle.gd). Сетка клеток CELL м; у машины «вперёд» — -Z.
## Деталь в чертеже: {"p": имя, "c": [x, y, z] клетка, "d": индекс DIRS (грань, к которой прикреплена,
## наружу от опоры), "r": поворот 0..3 вокруг этой оси}.
## Опорные детали (SOLID) держат другие; концевые (колесо, ускоритель, крыло, фара) — только висят на опоре.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Props := preload("res://scripts/props.gd")
const Contraptions := preload("res://scripts/contraptions.gd")

const CELL := 0.5
const DIRS: Array[Vector3i] = [Vector3i(1, 0, 0), Vector3i(-1, 0, 0), Vector3i(0, 1, 0), Vector3i(0, -1, 0),
		Vector3i(0, 0, 1), Vector3i(0, 0, -1)]
const MAX_PARTS := 120
const LIMIT := 10 ## клеток от ядра по X/Z
const LIMIT_Y := Vector2i(-2, 10)

## Палитра мастерской по порядку (клавиши 1–8). Ядро ставится само и одно.
const PALETTE: Array[String] = ["block", "light_block", "wedge", "wheel", "steer_wheel", "thruster", "wing", "lamp"]
## Предметы песочницы, которые можно ставить на машину (вкладка «Предметы»): в чертеже — "item:<вид>".
## При сборке это настоящие предметы (радио играет, бомба тикает, шарик тянет вверх), приваренные к машине.
const ITEM_KINDS: Array[String] = ["radio", "seat", "lamp", "battery", "switch", "control_panel", "tv", "monitor",
		"camera", "thruster", "balloon", "super_balloon", "bomb", "barrel", "flashbang", "firecracker", "firework",
		"spinner", "box", "crate", "heavy", "anvil", "ball", "bouncy", "cylinder", "plank", "bottle", "pane",
		"cone", "tire", "brick", "watermelon", "ramp", "trampoline"]
const ITEM_PREFIX := "item:"

const INFO := {
	"core": {"name": "Ядро-сиденье", "mass": 10.0, "solid": true, "color": Color(1.0, 0.55, 0.1)},
	"block": {"name": "Блок", "mass": 5.0, "solid": true, "color": Color(0.55, 0.6, 0.68)},
	"light_block": {"name": "Лёгкий блок", "mass": 1.5, "solid": true, "color": Color(0.78, 0.6, 0.38)},
	"wedge": {"name": "Клин", "mass": 3.0, "solid": true, "color": Color(0.55, 0.6, 0.68)},
	"wheel": {"name": "Колесо", "mass": 3.0, "solid": false, "color": Color(0.12, 0.12, 0.13)},
	"steer_wheel": {"name": "Рулевое колесо", "mass": 3.0, "solid": false, "color": Color(0.12, 0.12, 0.13)},
	"thruster": {"name": "Ускоритель", "mass": 3.0, "solid": false, "color": Color(0.7, 0.72, 0.76)},
	"wing": {"name": "Крыло", "mass": 1.5, "solid": false, "color": Color(0.9, 0.9, 0.92)},
	"lamp": {"name": "Фара", "mass": 0.5, "solid": false, "color": Color(0.95, 0.95, 0.85)},
}
const HINT := {
	"block": "опора, тяжёлый",
	"light_block": "опора, лёгкий (для самолётов)",
	"wedge": "опора-скос, R — поворот",
	"wheel": "только на бок (лево/право), ведущее",
	"steer_wheel": "только на бок, ведущее и рулит",
	"thruster": "толкает от сопла; Shift — газ",
	"wing": "подъёмная сила на скорости",
	"lamp": "светит наружу от грани",
}
const WHEEL_R := 0.3
const WHEEL_W := 0.22

static var _meshes := {}
static var _shapes := {}
static var _mats := {}


static func is_item(part: String) -> bool:
	return part.begins_with(ITEM_PREFIX)


static func item_kind(part: String) -> String:
	return part.substr(ITEM_PREFIX.length())


static func valid_part(part: String) -> bool:
	return INFO.has(part) or (is_item(part) and ITEM_KINDS.has(item_kind(part)))


static func is_solid(part: String) -> bool:
	return bool(INFO.get(part, {}).get("solid", false))


static func part_name(part: String) -> String:
	if is_item(part):
		return str(Props.NAMES.get(item_kind(part), item_kind(part)))
	return str(INFO.get(part, {}).get("name", part))


static func part_mass(part: String) -> float:
	return float(INFO.get(part, {}).get("mass", 0.0))


## Колесо — только на боковую грань (ось колеса вдоль X машины).
static func dir_allowed(part: String, d: int) -> bool:
	if part == "wheel" or part == "steer_wheel":
		return d == 0 or d == 1
	return true


## Базис детали: её локальная +Y смотрит наружу по DIRS[d], потом r×90° вокруг этой оси.
## У опорных деталей d не важна (кроме клина: r — куда смотрит скос).
static func basis_of(part: String, d: int, r: int) -> Basis:
	if is_solid(part) or is_item(part): # предметы стоят прямо, R крутит их вокруг вертикали
		return Basis(Vector3.UP, r * PI * 0.5)
	var to := Vector3(DIRS[clampi(d, 0, 5)])
	var b: Basis
	if to.is_equal_approx(Vector3.UP):
		b = Basis()
	elif to.is_equal_approx(Vector3.DOWN):
		b = Basis(Vector3.RIGHT, PI)
	else:
		b = Basis(Vector3.UP.cross(to).normalized(), Vector3.UP.angle_to(to))
	return Basis(to, r * PI * 0.5) * b


static func material(part: String, tint := Color(0, 0, 0, 0)) -> StandardMaterial3D:
	var key := part + str(tint)
	if not _mats.has(key):
		var c: Color = INFO[part]["color"] if tint.a == 0.0 else tint
		var kind := Materials.PAINT
		match part:
			"light_block": kind = Materials.WOOD
			"wheel", "steer_wheel": kind = Materials.RUBBER
			"thruster": kind = Materials.METAL
			"wing", "lamp": kind = Materials.PLASTIC
		var m := Materials.material(kind, c)
		if part == "lamp":
			m.emission_enabled = true
			m.emission = Color(1.0, 0.95, 0.75)
			m.emission_energy_multiplier = 2.0
		_mats[key] = m
	return _mats[key]


## Визуал детали (центр клетки — 0). Колесо — шина вдоль локальной Y (ось), остальное — по базису.
static func make_visual(part: String) -> Node3D:
	var root := Node3D.new()
	_add_mesh(root, _mesh(part), material(part))
	match part:
		"core": # спинка сиденья и «приборка» сверху
			var back := _add_mesh(root, _mesh("core_back"), material("light_block"))
			back.position = Vector3(0, 0.33, 0.2)
			var pad := _add_mesh(root, _mesh("core_pad"), material("light_block", Color(0.25, 0.22, 0.2)))
			pad.position = Vector3(0, 0.26, 0.0)
		"wheel", "steer_wheel":
			var hub := _add_mesh(root, _mesh("hub"), material("thruster", Color(0.85, 0.2, 0.15) if part == "steer_wheel" else Color(0.75, 0.75, 0.78)))
			hub.position = Vector3.ZERO
		"thruster":
			var noz := _add_mesh(root, _mesh("nozzle"), material("thruster", Color(0.3, 0.3, 0.32)))
			noz.position = Vector3(0, 0.2, 0)
	return root


static func _add_mesh(root: Node3D, mesh: Mesh, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.layers = Materials.PROP_LAYERS
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	root.add_child(mi)
	return mi


static func _mesh(key: String) -> Mesh:
	if _meshes.has(key):
		return _meshes[key]
	var m: Mesh
	var s := CELL
	match key:
		"core", "block", "light_block":
			m = Meshes.rounded_box(Vector3.ONE * s * 0.98)
		"core_back":
			m = Meshes.rounded_box(Vector3(s * 0.8, 0.18, 0.06))
		"core_pad":
			m = Meshes.rounded_box(Vector3(s * 0.8, 0.03, s * 0.7))
		"wedge":
			m = _wedge_mesh()
		"wheel", "steer_wheel":
			m = Meshes.rounded_cylinder(WHEEL_R, WHEEL_W)
		"hub":
			m = Meshes.cylinder(0.12, 0.12, WHEEL_W + 0.02)
		"thruster":
			m = Meshes.rounded_cylinder(0.17, 0.32)
		"nozzle":
			m = Meshes.cylinder(0.12, 0.17, 0.12)
		"wing":
			m = Meshes.rounded_box(Vector3(s * 0.98, 0.05, s * 0.98))
		"lamp":
			m = Meshes.rounded_box(Vector3(0.3, 0.12, 0.2))
		_:
			m = BoxMesh.new()
	_meshes[key] = m
	return m


## Форма столкновения детали в её осях (null — нет своей формы: колесо — луч VehicleWheel3D).
static func shape(part: String) -> Shape3D:
	if _shapes.has(part):
		return _shapes[part]
	var sh: Shape3D
	match part:
		"core", "block", "light_block":
			var b := BoxShape3D.new()
			b.size = Vector3.ONE * CELL
			sh = b
		"wedge":
			var c := ConvexPolygonShape3D.new()
			c.points = _wedge_points()
			sh = c
		"thruster":
			var cy := CylinderShape3D.new()
			cy.radius = 0.17
			cy.height = 0.44
			sh = cy
		"wing":
			var w := BoxShape3D.new()
			w.size = Vector3(CELL, 0.05, CELL)
			sh = w
		"lamp":
			var l := BoxShape3D.new()
			l.size = Vector3(0.3, 0.12, 0.2)
			sh = l
		_:
			sh = null
	_shapes[part] = sh
	return sh


## Клин: низ — полная клетка, верхнее ребро у +Z (скос поднимается к +Z).
static func _wedge_points() -> PackedVector3Array:
	var h := CELL * 0.49
	return PackedVector3Array([Vector3(-h, -h, -h), Vector3(h, -h, -h), Vector3(-h, -h, h), Vector3(h, -h, h),
			Vector3(-h, h, h), Vector3(h, h, h)])


static func _wedge_mesh() -> ArrayMesh:
	var p := _wedge_points()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var tris := [[0, 2, 1], [1, 2, 3], # низ
		[2, 4, 3], [3, 4, 5], # зад (вертикальная стенка у +Z)
		[0, 1, 4], [1, 5, 4], # скос
		[0, 4, 2], [1, 3, 5]] # бока
	for t in tris:
		var a: Vector3 = p[t[0]]
		var b: Vector3 = p[t[1]]
		var c: Vector3 = p[t[2]]
		var n := (b - a).cross(c - a).normalized()
		for v in [a, b, c]:
			st.set_normal(n)
			st.set_uv(Vector2(v.x + v.z, v.y + v.z) / CELL)
			st.add_vertex(v)
	st.generate_tangents()
	return st.commit()


## Детали, связанные с ядром (опоры — по соседству граней, концевые — через свою опору).
## parts: Array словарей чертежа. Возвращает массив индексов связанных деталей.
static func connected(parts: Array) -> Array:
	var by_cell := {}
	var core := -1
	for i in parts.size():
		var c := cell_of(parts[i])
		by_cell[c] = i
		if str(parts[i]["p"]) == "core":
			core = i
	if core < 0:
		return []
	var seen := {core: true}
	var stack := [core]
	while not stack.is_empty():
		var i: int = stack.pop_back()
		var c := cell_of(parts[i])
		for d in DIRS:
			var j: int = by_cell.get(c + d, -1)
			if j < 0 or seen.has(j):
				continue
			var pj := str(parts[j]["p"])
			if is_solid(pj):
				seen[j] = true
				stack.append(j)
			elif c + d - DIRS[int(parts[j].get("d", 0))] == c: # концевая висит именно на этой опоре
				seen[j] = true
	return seen.keys()


static func cell_of(part: Dictionary) -> Vector3i:
	var a: Array = part.get("c", [0, 0, 0])
	return Vector3i(int(a[0]), int(a[1]), int(a[2]))


static func default_blueprint() -> Array:
	return [
		{"p": "core", "c": [0, 0, 0], "d": 2, "r": 0},
		{"p": "block", "c": [0, 0, 1], "d": 2, "r": 0},
		{"p": "block", "c": [0, 0, -1], "d": 2, "r": 0},
		{"p": "steer_wheel", "c": [1, 0, -1], "d": 0, "r": 0},
		{"p": "steer_wheel", "c": [-1, 0, -1], "d": 1, "r": 0},
		{"p": "wheel", "c": [1, 0, 1], "d": 0, "r": 0},
		{"p": "wheel", "c": [-1, 0, 1], "d": 1, "r": 0},
		{"p": "lamp", "c": [0, 0, -2], "d": 5, "r": 0},
	]


# --- Предметы песочницы на машине ---

## Создаёт настоящий предмет вида kind в xf (мировые). Шарики — конструкции contraptions.gd.
static func spawn_item(parent: Node, kind: String, xf: Transform3D) -> RigidBody3D:
	var b: RigidBody3D
	# Props.spawn и шарики ставят transform в осях родителя — переводим мировой xf в его оси
	var lx := xf
	if parent is Node3D and (parent as Node3D).is_inside_tree():
		lx = (parent as Node3D).global_transform.affine_inverse() * xf
	match kind:
		"balloon": b = Contraptions.balloon(parent, lx.origin)
		"super_balloon": b = Contraptions.super_balloon(parent, lx.origin)
		_: b = Props.spawn(parent, kind, lx.origin, lx.basis)
	if b == null:
		return null
	b.global_basis = xf.basis
	b.freeze = false
	# центр предмета (по мешам) — в центр клетки: у трамплина, конуса, батута начало координат внизу
	var c := local_aabb(b).get_center()
	b.global_position -= b.global_basis * c
	return b


## Габариты мешей узла в его осях.
static func local_aabb(root: Node3D) -> AABB:
	var inv := root.global_transform.affine_inverse()
	var out := AABB()
	var first := true
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		if mi.mesh == null:
			continue
		var box := (inv * mi.global_transform) * mi.get_aabb()
		out = box if first else out.merge(box)
		first = false
	return out


## Предпросмотр предмета для мастерской: настоящий предмет внутри выключенного узла
## (не падает, не тикает, не играет), без групп и столкновений. holder_parent должен быть в дереве.
static func item_preview(holder_parent: Node3D, kind: String) -> Node3D:
	var holder := Node3D.new()
	holder.process_mode = Node.PROCESS_MODE_DISABLED
	holder_parent.add_child(holder)
	var b := spawn_item(holder, kind, holder.global_transform)
	if b == null:
		return holder
	for g in b.get_groups():
		b.remove_from_group(g)
	var all: Array = [b]
	all.append_array(b.find_children("*", "", true, false))
	for n in all:
		if n is CollisionObject3D:
			(n as CollisionObject3D).collision_layer = 0
			(n as CollisionObject3D).collision_mask = 0
		for g in (n as Node).get_groups():
			(n as Node).remove_from_group(g)
	b.freeze = true
	holder.set_meta("mass", b.mass)
	return holder

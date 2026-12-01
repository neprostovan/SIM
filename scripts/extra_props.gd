extends RigidBody3D
## Ещё предметы (setup(kind) до add_child):
##   "ramp"       — трамплин 2 м для машин (по умолчанию заморожен — F размораживает)
##   "trampoline" — батут: подбрасывает всё, что на него упало, и игрока (заморожен)
##   "cone"       — дорожный конус
##   "barrel"     — бочка с топливом: взрывается от сильного удара, выстрела и взрыва рядом
##   "tire"       — покрышка: резиновая, прыгучая
##   "brick"      — кирпич
##   "watermelon" — арбуз: от удара лопается на куски
##   "anvil"      — наковальня, очень тяжёлая

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Bomb := preload("res://scripts/bomb.gd")
const Missions := preload("res://scripts/missions.gd")

const KINDS := ["ramp", "trampoline", "cone", "barrel", "tire", "brick", "watermelon", "anvil"]
const BREAK_DECEL := {"barrel": 9.0, "watermelon": 5.0} ## м/с потери скорости при касании
const TRAMP_SPEED := 10.0
const RAMP := Vector3(1.2, 0.6, 2.0) ## ширина, высота, длина

var kind := "cone"
## «Фитиль» бочки для bomb.detonate и пуль: взрыв рядом укорачивает его.
var fuse := INF
var _prev_v := Vector3.ZERO
var _age := 0.0
var _done := false

static var _meshes := {}
static var _shapes := {}


func setup(k: String) -> void:
	kind = k
	add_to_group("props")
	set_meta("kind", kind)
	continuous_cd = true
	match kind:
		"ramp": _ramp()
		"trampoline": _trampoline()
		"cone": _cone()
		"barrel": _barrel()
		"tire": _tire()
		"brick": _simple(Meshes.rounded_box(Vector3(0.25, 0.08, 0.12)), Materials.STONE, Color(0.66, 0.28, 0.2), _box(Vector3(0.25, 0.08, 0.12)), 0.25 * 0.08 * 0.12)
		"watermelon": _watermelon()
		"anvil": _anvil()
	if kind != "watermelon" and kind != "barrel":
		set_meta("smashable", false) # weapons.gd: пуля толкает, а не «разбивает»
	if BREAK_DECEL.has(kind):
		contact_monitor = true
		max_contacts_reported = 2


func _mi(mesh: Mesh, mat: Material, pos := Vector3.ZERO, range_m := Materials.RANGE_SMALL) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.layers = Materials.PROP_LAYERS
	Materials.lod(mi, range_m)
	add_child(mi)
	return mi


func _col(sh: Shape3D, pos := Vector3.ZERO) -> void:
	var cs := CollisionShape3D.new()
	cs.shape = sh
	cs.position = pos
	add_child(cs)


static func _box(size: Vector3) -> BoxShape3D:
	var b := BoxShape3D.new()
	b.size = size
	return b


func _cached(key: String, make: Callable) -> Variant:
	if not _meshes.has(key):
		_meshes[key] = make.call()
	return _meshes[key]


func _simple(mesh: Mesh, mat_name: String, tint: Color, sh: Shape3D, volume: float, fill := 1.0) -> void:
	Materials.setup_body(self, mat_name, volume, fill)
	var mi := _mi(mesh, Materials.material(mat_name, tint))
	mi.name = "Mesh"
	_col(sh)


func _ramp() -> void:
	var mesh: ArrayMesh = _cached("ramp", func() -> ArrayMesh: return _wedge(RAMP))
	Materials.setup_body(self, Materials.WOOD, RAMP.x * RAMP.y * RAMP.z * 0.5)
	mass = Materials.MAX_MASS
	var mi := _mi(mesh, Materials.material(Materials.WOOD, Color(0.8, 0.6, 0.38)), Vector3.ZERO, Materials.RANGE_MEDIUM)
	mi.name = "Mesh"
	if not _shapes.has("ramp"):
		var c := ConvexPolygonShape3D.new()
		c.points = _wedge_points(RAMP)
		_shapes["ramp"] = c
	_col(_shapes["ramp"])
	freeze = true # трамплин стоит — машина въезжает, а не толкает его


## Клин: низ на y = 0, высокий край у -Z (въезд с +Z, разгон в сторону -Z).
static func _wedge_points(s: Vector3) -> PackedVector3Array:
	var x := s.x * 0.5
	var z := s.z * 0.5
	return PackedVector3Array([Vector3(-x, 0, z), Vector3(x, 0, z), Vector3(-x, 0, -z), Vector3(x, 0, -z),
			Vector3(-x, s.y, -z), Vector3(x, s.y, -z)])


static func _wedge(s: Vector3) -> ArrayMesh:
	var p := _wedge_points(s)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for t in [[0, 1, 2], [1, 3, 2], [0, 4, 1], [1, 4, 5], [2, 3, 4], [3, 5, 4], [0, 2, 4], [1, 5, 3]]:
		var a: Vector3 = p[t[0]]
		var b: Vector3 = p[t[1]]
		var c: Vector3 = p[t[2]]
		var n := (b - a).cross(c - a).normalized()
		if n.dot((a + b + c) / 3.0 - Vector3(0, s.y * 0.3, 0)) < 0.0: # нормаль наружу
			var tmp := b
			b = c
			c = tmp
			n = -n
		for v in [a, b, c]:
			st.set_normal(n)
			st.set_uv(Vector2(v.x + v.y, v.z + v.y))
			st.add_vertex(v)
	st.generate_tangents()
	return st.commit()


func _trampoline() -> void:
	Materials.setup_body(self, Materials.METAL, 0.02)
	mass = 20.0
	var frame: Mesh = _cached("tramp_frame", func() -> Mesh: return Meshes.torus(0.62, 0.72, 24, 8))
	var mat_frame := Materials.material(Materials.METAL, Color(0.15, 0.15, 0.17))
	var f := _mi(frame, mat_frame, Vector3(0, 0.3, 0), Materials.RANGE_MEDIUM)
	f.name = "Mesh"
	var top: Mesh = _cached("tramp_top", func() -> Mesh: return Meshes.cylinder(0.64, 0.64, 0.02, 24))
	_mi(top, Materials.material(Materials.RUBBER, Color(0.15, 0.35, 0.9)), Vector3(0, 0.29, 0), Materials.RANGE_MEDIUM)
	var leg: Mesh = _cached("tramp_leg", func() -> Mesh: return Meshes.cylinder(0.025, 0.025, 0.3, 6))
	for i in 4:
		var a := i * PI * 0.5 + PI * 0.25
		_mi(leg, mat_frame, Vector3(cos(a) * 0.62, 0.15, sin(a) * 0.62))
	var cy := CylinderShape3D.new()
	cy.radius = 0.7
	cy.height = 0.32
	_col(cy, Vector3(0, 0.16, 0))
	freeze = true
	# пружинящая зона над полотном
	var area := Area3D.new()
	var acs := CollisionShape3D.new()
	var ash := CylinderShape3D.new()
	ash.radius = 0.62
	ash.height = 0.3
	acs.shape = ash
	acs.position = Vector3(0, 0.45, 0)
	area.add_child(acs)
	add_child(area)
	area.body_entered.connect(_bounce)


func _bounce(b: Node) -> void:
	if b == self:
		return
	var up := global_basis.y.normalized()
	if b is RigidBody3D:
		var r := b as RigidBody3D
		if r.freeze:
			return
		var vy := r.linear_velocity.dot(up)
		if vy > 2.0:
			return # уже летит вверх
		r.sleeping = false
		r.linear_velocity += up * (maxf(-vy * 0.9, 0.0) + TRAMP_SPEED * 0.6 - vy)
	elif b is CharacterBody3D and "velocity" in b:
		b.velocity.y = TRAMP_SPEED
	else:
		return
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("bouncy", global_position + up * 0.3, 0.8)


func _cone() -> void:
	var mesh: Mesh = _cached("cone", func() -> Mesh: return Meshes.cylinder(0.025, 0.14, 0.45, 16))
	Materials.setup_body(self, Materials.PLASTIC, PI * 0.08 * 0.08 * 0.45, 0.25)
	var mi := _mi(mesh, Materials.material(Materials.PLASTIC, Color(1.0, 0.42, 0.05)), Vector3(0, 0.245, 0))
	mi.name = "Mesh"
	var band: Mesh = _cached("cone_band", func() -> Mesh: return Meshes.cylinder(0.065, 0.09, 0.07, 16))
	_mi(band, Materials.shared_material(Materials.PLASTIC, Color(0.95, 0.95, 0.95)), Vector3(0, 0.27, 0))
	var base: Mesh = _cached("cone_base", func() -> Mesh: return Meshes.rounded_box(Vector3(0.34, 0.03, 0.34)))
	_mi(base, Materials.material(Materials.PLASTIC, Color(0.9, 0.35, 0.04)), Vector3(0, 0.015, 0))
	if not _shapes.has("cone"):
		_shapes["cone"] = (mesh as Mesh).create_convex_shape(true, true)
	_col(_shapes["cone"], Vector3(0, 0.245, 0))
	_col(_box(Vector3(0.34, 0.03, 0.34)), Vector3(0, 0.015, 0))


func _barrel() -> void:
	var mesh: Mesh = _cached("barrel", func() -> Mesh: return Meshes.rounded_cylinder(0.24, 0.8))
	Materials.setup_body(self, Materials.METAL, PI * 0.24 * 0.24 * 0.8, 0.15)
	var mi := _mi(mesh, Materials.material(Materials.PAINT, Color(0.75, 0.1, 0.06)), Vector3.ZERO, Materials.RANGE_MEDIUM)
	mi.name = "Mesh"
	var ring: Mesh = _cached("barrel_ring", func() -> Mesh: return Meshes.cylinder(0.245, 0.245, 0.04, 16))
	var ring_mat := Materials.shared_material(Materials.PAINT, Color(0.95, 0.75, 0.1))
	for y in [-0.22, 0.22]:
		_mi(ring, ring_mat, Vector3(0, y, 0))
	var cy := CylinderShape3D.new()
	cy.radius = 0.24
	cy.height = 0.8
	_col(cy)


func _tire() -> void:
	var mesh: Mesh = _cached("tire", func() -> Mesh: return Meshes.torus(0.17, 0.36, 24, 10))
	Materials.setup_body(self, Materials.RUBBER, PI * 0.36 * 0.36 * 0.2, 0.25, true)
	var mi := _mi(mesh, Materials.material(Materials.RUBBER, Color(0.1, 0.1, 0.11)))
	mi.name = "Mesh"
	mi.basis = Basis(Vector3.RIGHT, PI * 0.5) # стоит на ребре, катится
	var cy := CylinderShape3D.new()
	cy.radius = 0.36
	cy.height = 0.2
	var cs := CollisionShape3D.new()
	cs.shape = cy
	cs.basis = mi.basis
	add_child(cs)
	var pm := PhysicsMaterial.new()
	pm.bounce = 0.6
	pm.friction = 1.0
	physics_material_override = pm


func _watermelon() -> void:
	var mesh: Mesh = _cached("melon", func() -> Mesh: return Meshes.sphere(0.17))
	Materials.setup_body(self, Materials.PLASTIC, 4.0 / 3.0 * PI * 0.17 * 0.17 * 0.2, 2.5, true)
	var mat := Materials.material(Materials.RUBBER, Color(0.18, 0.5, 0.15))
	var mi := _mi(mesh, mat)
	mi.name = "Mesh"
	mi.scale = Vector3(1.0, 0.95, 1.25)
	var sh := SphereShape3D.new()
	sh.radius = 0.18
	_col(sh)


func _anvil() -> void:
	Materials.setup_body(self, Materials.METAL, 1.0)
	mass = Materials.MAX_MASS
	var mat := Materials.material(Materials.METAL, Color(0.22, 0.22, 0.24))
	var top: Mesh = _cached("anvil_top", func() -> Mesh: return Meshes.rounded_box(Vector3(0.5, 0.1, 0.18)))
	var waist: Mesh = _cached("anvil_waist", func() -> Mesh: return Meshes.rounded_box(Vector3(0.16, 0.12, 0.12)))
	var foot: Mesh = _cached("anvil_foot", func() -> Mesh: return Meshes.rounded_box(Vector3(0.32, 0.08, 0.2)))
	var horn: Mesh = _cached("anvil_horn", func() -> Mesh: return Meshes.cylinder(0.005, 0.05, 0.18, 10))
	var t := _mi(top, mat, Vector3(0, 0.25, 0))
	t.name = "Mesh"
	_mi(waist, mat, Vector3(0, 0.14, 0))
	_mi(foot, mat, Vector3(0, 0.04, 0))
	var h := _mi(horn, mat, Vector3(-0.33, 0.26, 0))
	h.basis = Basis(Vector3.BACK, PI * 0.5)
	_col(_box(Vector3(0.5, 0.1, 0.18)), Vector3(0, 0.25, 0))
	_col(_box(Vector3(0.16, 0.12, 0.12)), Vector3(0, 0.14, 0))
	_col(_box(Vector3(0.32, 0.08, 0.2)), Vector3(0, 0.04, 0))


func _physics_process(delta: float) -> void:
	if not BREAK_DECEL.has(kind) or _done:
		set_physics_process(false)
		return
	_age += delta
	fuse -= delta
	if fuse <= 0.0:
		explode()
		return
	var v := linear_velocity
	if _age > 0.5 and get_contact_count() > 0 and _prev_v.length() - v.length() > float(BREAK_DECEL[kind]):
		if kind == "barrel":
			explode()
		else:
			smash()
		return
	_prev_v = v


## Бочка: взрыв как у бомбы, но больше. Арбуз — лопается.
func explode() -> void:
	if _done or not is_inside_tree():
		return
	if kind != "barrel":
		smash()
		return
	_done = true
	Missions.report(get_tree(), "barrel", 1)
	var ex: Array[RID] = [get_rid()]
	Bomb.detonate(self, global_position, ex, 5.0, 16.0)
	remove_from_group("props")
	queue_free()


## Арбуз (и пуля в него): куски мякоти разлетаются, через 10 с исчезают.
func smash() -> void:
	if _done or not is_inside_tree():
		return
	if kind == "barrel":
		fuse = minf(fuse, 0.03)
		return
	if kind != "watermelon":
		return
	_done = true
	var pos := global_position
	var tree := get_tree()
	Missions.report(tree, "melon", 1)
	var sfx = tree.get_first_node_in_group("sfx")
	if sfx:
		sfx.play("impact", pos, 1.0)
		sfx.play("glass", pos, 0.3)
	var fx = tree.get_first_node_in_group("fx")
	if fx:
		fx.burst("dust", pos, Vector3.UP, 0.8, Color(0.9, 0.2, 0.25, 1.0))
	var chunk: Mesh = _cached("melon_chunk", func() -> Mesh: return Meshes.rounded_box(Vector3(0.12, 0.08, 0.1)))
	var red := Materials.shared_material(Materials.RUBBER, Color(0.92, 0.2, 0.25))
	var parent := get_parent()
	for i in 6:
		var b := RigidBody3D.new()
		b.mass = 0.3
		var mi := MeshInstance3D.new()
		mi.mesh = chunk
		mi.material_override = red
		mi.layers = Materials.PROP_LAYERS
		b.add_child(mi)
		var cs := CollisionShape3D.new()
		cs.shape = _box(Vector3(0.12, 0.08, 0.1))
		b.add_child(cs)
		b.add_to_group("props") # без "kind" — обломок
		parent.add_child(b)
		var dir := Vector3(randf_range(-1, 1), randf_range(0.3, 1.0), randf_range(-1, 1)).normalized()
		b.global_position = pos + dir * 0.1
		b.linear_velocity = linear_velocity * 0.5 + dir * randf_range(1.5, 3.5)
		b.angular_velocity = dir.cross(Vector3.UP) * 8.0
		tree.create_timer(10.0).timeout.connect(b.queue_free)
	remove_from_group("props")
	queue_free()

extends RefCounted
## Песок: кучка мелких тяжёлых зёрен-шариков с большим трением — сыплется, засыпает предметы,
## разлетается от взрыва. Каждое зерно — обычный предмет ("props", meta "kind" = "sand"):
## сохраняется, удаляется, вытесняется по лимиту как остальные.
##   Sand.pour(parent, pos)  — высыпать порцию (main.spawn("sand"))
##   Sand.grain(parent, pos) — одно зерно (Props.spawn("sand"): загрузка сохранения)

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const RADIUS := 0.04
const COUNT := 36 ## зёрен в порции на ПК
const COUNT_MOBILE := 18
const MASS := 0.12
const COLORS: Array[Color] = [Color(0.86, 0.74, 0.5), Color(0.8, 0.67, 0.43), Color(0.9, 0.79, 0.56)]

static var _mesh: Mesh
static var _shape: SphereShape3D
static var _phys: PhysicsMaterial
static var _mats: Array[StandardMaterial3D] = []


static func count() -> int:
	return COUNT_MOBILE if OS.has_feature("mobile") else COUNT


static func grain(parent: Node, pos: Vector3) -> RigidBody3D:
	if _mesh == null:
		_mesh = Meshes.sphere(RADIUS)
		_shape = SphereShape3D.new()
		_shape.radius = RADIUS
		_phys = PhysicsMaterial.new()
		_phys.friction = 1.0
		_phys.rough = true # трение пары = наибольшее: песок не скользит и по гладкому
		_phys.bounce = 0.0
		for c in COLORS:
			var m := StandardMaterial3D.new()
			m.albedo_color = c
			m.roughness = 1.0
			_mats.append(m)
	var b := RigidBody3D.new()
	b.add_to_group("props")
	b.set_meta("kind", "sand")
	b.mass = MASS
	b.physics_material_override = _phys
	# шарики иначе раскатывались бы по полу: гасим вращение — получается осыпающаяся куча
	b.angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	b.angular_damp = 6.0
	b.linear_damp = 0.15
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _mesh
	mi.material_override = _mats[randi() % _mats.size()]
	mi.layers = Materials.PROP_LAYERS
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	Materials.lod(mi, Materials.RANGE_SMALL)
	var cs := CollisionShape3D.new()
	cs.shape = _shape
	b.add_child(mi)
	b.add_child(cs)
	b.position = pos
	parent.add_child(b)
	return b


## Порция песка: столбик зёрен над pos (сыплются друг на друга, а не появляются одно в другом).
static func pour(parent: Node, pos: Vector3, n := -1) -> Array:
	if n < 0:
		n = count()
	var out: Array = []
	var step := RADIUS * 2.1
	for i in n:
		var layer := i / 4
		var k := i % 4
		var off := Vector3((k % 2 - 0.5) * step, layer * step, (k / 2 - 0.5) * step)
		off += Vector3(randf_range(-0.01, 0.01), 0.0, randf_range(-0.01, 0.01))
		out.append(grain(parent, pos + off))
	return out

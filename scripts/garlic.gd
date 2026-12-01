extends RigidBody3D
## Чесночок (бросовая хлопушка): крошечный бумажный узелок, хлопает от удара — бросок об пол,
## наступил, придавило, попал выстрел или рядом взрыв. Сыплется кучкой, как песок:
##   Garlic.pour(parent, pos) — порция (main.spawn("garlic"))
##   Props.spawn("garlic")    — один чесночок (загрузка сохранения)
## Хлопок — только при касании: резкая остановка в руке (захват) не считается.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Missions := preload("res://scripts/missions.gd")

const RADIUS := 0.022
const MASS := 0.03
const COUNT := 30 ## в порции на ПК
const COUNT_MOBILE := 16
const ARM_TIME := 1.0 ## с после появления — не хлопают, пока высыпаются
const POP_DECEL := 2.2 ## м/с: потеря скорости за кадр при касании — хлопок
const POP_PUSH := 0.8 ## м/с соседям в 25 см

## Тоже «фитиль» для bomb.detonate: взрыв рядом укорачивает его — чесночок хлопает.
var fuse := INF
var _age := 0.0
var _prev_v := Vector3.ZERO
var _done := false

static var _mesh: Mesh
static var _shape: SphereShape3D
static var _phys: PhysicsMaterial
static var _mat: StandardMaterial3D


static func count() -> int:
	return COUNT_MOBILE if OS.has_feature("mobile") else COUNT


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "garlic")
	if _mesh == null:
		_mesh = Meshes.sphere(RADIUS)
		_shape = SphereShape3D.new()
		_shape.radius = RADIUS
		_phys = PhysicsMaterial.new()
		_phys.friction = 0.9
		_phys.bounce = 0.15
		_mat = StandardMaterial3D.new()
		_mat.albedo_color = Color(0.95, 0.93, 0.86) # белая папиросная бумага
		_mat.roughness = 0.95
	mass = MASS
	physics_material_override = _phys
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 2
	angular_damp = 3.0
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _mesh
	mi.material_override = _mat
	mi.scale = Vector3(1.0, 1.25, 1.0) # узелок чуть вытянут — «хвостик» бумаги
	mi.layers = Materials.PROP_LAYERS
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	Materials.lod(mi, Materials.RANGE_SMALL)
	add_child(mi)
	var cs := CollisionShape3D.new()
	cs.shape = _shape
	add_child(cs)
	body_entered.connect(_on_body_entered)


func _physics_process(delta: float) -> void:
	_age += delta
	fuse -= delta
	if fuse <= 0.0:
		explode()
		return
	var v := linear_velocity
	if _age > ARM_TIME and get_contact_count() > 0 and _prev_v.length() - v.length() > POP_DECEL:
		explode()
		return
	_prev_v = v


## Наступил игрок или придавило тяжёлым/быстрым телом.
func _on_body_entered(other: Node) -> void:
	if _age <= ARM_TIME or _done:
		return
	if other is CharacterBody3D:
		explode.call_deferred()
	elif other is RigidBody3D:
		var o := other as RigidBody3D
		if o.mass > 1.0 and (o.linear_velocity - linear_velocity).length() > 0.8:
			explode.call_deferred()


## Хлопок: щелчок, искорки, лёгкий толчок соседям.
func explode() -> void:
	if _done or not is_inside_tree():
		return
	_done = true
	var pos := global_position
	var tree := get_tree()
	Missions.report(tree, "garlic", 1)
	var sfx = tree.get_first_node_in_group("sfx")
	if sfx:
		sfx.play("snap", pos, randf_range(0.7, 1.0))
	var fx = tree.get_first_node_in_group("fx")
	if fx:
		fx.burst("sparks", pos, Vector3.UP, 0.0)
	var q := PhysicsShapeQueryParameters3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = 0.25
	q.shape = sphere
	q.transform = Transform3D(Basis(), pos)
	q.exclude = [get_rid()]
	for hit in get_world_3d().direct_space_state.intersect_shape(q, 8):
		var b := hit["collider"] as RigidBody3D
		if b and not b.freeze:
			b.sleeping = false
			b.apply_central_impulse((b.global_position - pos + Vector3.UP * 0.05).normalized() * POP_PUSH * b.mass)
	remove_from_group("props")
	queue_free()


static func grain(parent: Node, pos: Vector3) -> RigidBody3D:
	var g: RigidBody3D = load("res://scripts/garlic.gd").new()
	g.position = pos
	parent.add_child(g)
	return g


## Горсть чесночков: столбик над pos, как у песка.
static func pour(parent: Node, pos: Vector3, n := -1) -> Array:
	if n < 0:
		n = count()
	var out: Array = []
	var step := RADIUS * 2.4
	for i in n:
		var layer := i / 4
		var k := i % 4
		var off := Vector3((k % 2 - 0.5) * step, layer * step, (k / 2 - 0.5) * step)
		off += Vector3(randf_range(-0.008, 0.008), 0.0, randf_range(-0.008, 0.008))
		out.append(grain(parent, pos + off))
	return out

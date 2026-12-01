extends RigidBody3D
## Пушка: лафет с колёсами и ствол под углом. Толчок (ПКМ / «Толкнуть» / толчок в XR) — выстрел
## чугунным ядром ("cannonball") вдоль ствола: грохот, дым, отдача откатывает пушку назад.
## Перезарядка RELOAD с. Ядро — обычный тяжёлый предмет: ломает постройки, кегли, машины.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const RELOAD := 1.2
const SPEED := 32.0 ## м/с
const BALL_R := 0.13
const BALL_MASS := 12.0
const ELEVATION := 0.12 ## рад — подъём ствола (почти прямой наводкой: попадает в дом с 5–15 м)
const MUZZLE := Vector3(0, 0.66, -1.0) ## срез ствола в осях пушки

var _reload := 0.0

static var _ball_mesh: Mesh
static var _ball_shape: SphereShape3D
static var _ball_mat: StandardMaterial3D


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "cannon")
	Materials.setup_body(self, Materials.METAL, 0.1)
	mass = Materials.MAX_MASS
	continuous_cd = true
	var iron := Materials.material(Materials.METAL, Color(0.2, 0.21, 0.23))
	var wood := Materials.material(Materials.WOOD, Color(0.5, 0.33, 0.2))
	# лафет
	var carriage := _mi(Meshes.rounded_box(Vector3(0.5, 0.25, 1.1)), wood, Vector3(0, 0.3, 0))
	carriage.name = "Mesh"
	for sx in [-1.0, 1.0]:
		for z in [-0.35, 0.35]:
			var w := _mi(Meshes.rounded_cylinder(0.22, 0.08), wood, Vector3(sx * 0.3, 0.22, z))
			w.basis = Basis(Vector3.BACK, PI * 0.5)
	# ствол: вдоль -Z, приподнят на ELEVATION
	var barrel := _mi(Meshes.rounded_cylinder(0.15, 1.3), iron, Vector3(0, 0.55, -0.35))
	barrel.basis = Basis(Vector3.RIGHT, -PI * 0.5 + ELEVATION)
	var ring := _mi(Meshes.cylinder(0.18, 0.18, 0.1, 14), iron, Vector3(0, 0.55, -0.35) + barrel.basis.y * 0.62)
	ring.basis = barrel.basis
	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(0.8, 0.5, 1.2)
	col.shape = bs
	col.position = Vector3(0, 0.3, 0)
	add_child(col)
	var col2 := CollisionShape3D.new()
	var cy := CylinderShape3D.new()
	cy.radius = 0.15
	cy.height = 1.3
	col2.shape = cy
	col2.transform = Transform3D(barrel.basis, barrel.position)
	add_child(col2)


func _mi(mesh: Mesh, mat: Material, pos: Vector3) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.layers = Materials.PROP_LAYERS
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)
	return mi


func _physics_process(delta: float) -> void:
	_reload = maxf(_reload - delta, 0.0)


## Направление выстрела (мировое).
func aim_dir() -> Vector3:
	return (global_basis * Basis(Vector3.RIGHT, ELEVATION) * Vector3.FORWARD).normalized()


func toggle() -> String:
	return fire()


func fire() -> String:
	if _reload > 0.0:
		return "Пушка перезаряжается…"
	_reload = RELOAD
	var dir := aim_dir()
	var muzzle := global_transform * MUZZLE
	var parent := get_parent()
	var ball := ball(parent, muzzle + dir * 0.2)
	ball.add_collision_exception_with(self)
	ball.linear_velocity = dir * SPEED + linear_velocity
	sleeping = false
	apply_central_impulse(-dir * BALL_MASS * SPEED * 0.5) # отдача
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("explosion", muzzle, 0.7)
	var fx = get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("dust", muzzle, dir, 1.0, Color(0.7, 0.7, 0.7, 1.0))
		fx.burst("sparks", muzzle, dir, 0.6)
		fx.shake(muzzle, 0.5)
	return "БАБАХ!"


## Ядро (и для загрузки сохранения: Props.spawn("cannonball")).
static func ball(parent: Node, pos: Vector3) -> RigidBody3D:
	if _ball_mesh == null:
		_ball_mesh = Meshes.sphere(BALL_R)
		_ball_shape = SphereShape3D.new()
		_ball_shape.radius = BALL_R
		_ball_mat = Materials.material(Materials.METAL, Color(0.12, 0.12, 0.13))
	var b := RigidBody3D.new()
	b.add_to_group("props")
	b.set_meta("kind", "cannonball")
	Materials.setup_body(b, Materials.METAL, 0.01, 1.0, true)
	b.mass = BALL_MASS
	b.continuous_cd = true
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _ball_mesh
	mi.material_override = _ball_mat
	mi.layers = Materials.PROP_LAYERS
	Materials.lod(mi, Materials.RANGE_SMALL)
	b.add_child(mi)
	var cs := CollisionShape3D.new()
	cs.shape = _ball_shape
	b.add_child(cs)
	b.position = pos
	parent.add_child(b)
	var sfx = parent.get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.attach(b, "metal")
	return b

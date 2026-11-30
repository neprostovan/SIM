extends RigidBody3D
## Сиденье: деревянный стул. Привариваете к конструкции (ракета, машинка, шарик),
## толкаете (ПКМ / «Толкнуть» / толчок в XR) — игрок садится и едет вместе с ним.
## Пробел / «Прыжок» или повторный толчок — встать. Пассажир добавляет сиденью вес RIDER_KG.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const SEAT := Vector3(0.45, 0.05, 0.45)
const BACK := Vector3(0.45, 0.45, 0.05)
const RIDER_KG := 10.0 # «игровой» вес пассажира: с 70 кг ракета из 2–3 двигателей не взлетит

var occupied := false

static var _seat_mesh: ArrayMesh
static var _back_mesh: ArrayMesh
static var _back_mat: StandardMaterial3D


## Лак поверх дерева: волокна (albedo/normal из Materials) видны, сверху — гладкий блик clearcoat.
static func _varnish(m: StandardMaterial3D) -> void:
	m.roughness = 0.6
	m.clearcoat_enabled = true
	m.clearcoat = 0.45
	m.clearcoat_roughness = 0.25


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "seat")
	Materials.setup_body(self, Materials.WOOD, SEAT.x * SEAT.y * SEAT.z + BACK.x * BACK.y * BACK.z)
	if _seat_mesh == null:
		_seat_mesh = Meshes.rounded_box(SEAT)
		_back_mesh = Meshes.rounded_box(BACK)

	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _seat_mesh
	mi.layers = Materials.PROP_LAYERS
	# сиденье — свой материал ("Mesh" подсвечивают и красят), дерево под лаком
	var seat_mat := Materials.material(Materials.WOOD, Color(0.62, 0.42, 0.25))
	_varnish(seat_mat)
	mi.material_override = seat_mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)

	var back := MeshInstance3D.new()
	back.mesh = _back_mesh
	back.layers = Materials.PROP_LAYERS
	back.position = Vector3(0, (BACK.y + SEAT.y) * 0.5, (SEAT.z - BACK.z) * 0.5)
	if _back_mat == null: # спинку никто не красит — один материал на все сиденья
		_back_mat = Materials.material(Materials.WOOD, Color(0.55, 0.37, 0.22))
		_varnish(_back_mat)
	back.material_override = _back_mat
	Materials.lod(back, Materials.RANGE_MEDIUM)
	add_child(back)

	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = SEAT
	col.shape = bs
	add_child(col)
	var col2 := CollisionShape3D.new()
	var bs2 := BoxShape3D.new()
	bs2.size = BACK
	col2.shape = bs2
	col2.position = back.position
	add_child(col2)


func _physics_process(_delta: float) -> void:
	if occupied:
		apply_central_force(Vector3.DOWN * RIDER_KG * 9.8)


## Толчок: сесть или встать (игрок сам решает, см. desktop_player.sit()).
func toggle() -> String:
	var p = get_tree().get_first_node_in_group("player")
	if p == null or not p.has_method("sit"):
		return "Сесть можно только в режиме ПК/телефона"
	return p.sit(self)


## Точка, куда «садится» игрок (центр сиденья, чуть выше).
func rider_point() -> Vector3:
	return global_transform * Vector3(0, SEAT.y * 0.5 + 0.05, -0.02)

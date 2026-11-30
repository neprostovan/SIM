extends StaticBody3D
## Вентилятор: корпус, вращающиеся лопасти и зона обдува 1x1x6 м вперёд (локальная -Z).
## Лежащие в зоне RigidBody3D получают силу вдоль оси, убывающую с расстоянием.
## Группа "props" — чтобы ставился и удалялся как предмет; мета "kind" не ставится.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const BODY_COLOR := Color(0.55, 0.57, 0.62)
const BLADE_COLOR := Color(0.78, 0.72, 0.92)
const ACCENT_COLOR := Color(0.93, 0.50, 0.48)
const ZONE_SIZE := Vector3(1.0, 1.0, 6.0)
const HUB_HEIGHT := 0.8
const SPIN_SPEED := 18.0 # рад/с

var strength := 30.0
var _rotor: Node3D
var _zone: Area3D
var _in_zone := {} # instance_id -> RigidBody3D

## Общие материалы вентилятора. Не Materials.shared_material: поля (лак, шероховатость) правим после
## создания, а общий материал Materials с тем же тинтом может достаться другому предмету.
static var _mats := {}


static func _build_mats() -> void:
	var body := Materials.material(Materials.METAL, BODY_COLOR) # шлифованная сталь
	body.roughness = 0.75
	var blade := Materials.material(Materials.PLASTIC, BLADE_COLOR) # глянцевый пластик с лёгким ореолом по краю
	blade.roughness = 0.3
	blade.rim_enabled = true
	blade.rim = 0.3
	blade.rim_tint = 0.5
	var accent := Materials.material(Materials.PAINT, ACCENT_COLOR) # крашеный мотор под лаком
	accent.clearcoat_enabled = true
	accent.clearcoat = 0.7
	accent.clearcoat_roughness = 0.15
	var hub := Materials.material(Materials.METAL, Color(0.85, 0.87, 0.9)) # хромированная втулка
	hub.roughness = 0.45
	_mats = {"body": body, "blade": blade, "accent": accent, "hub": hub}


func _init() -> void:
	add_to_group("props")


func setup(power := 30.0) -> void:
	strength = power
	_build()


## Ставит вентилятор в мир: pos — точка на земле, rot — поворот (по умолчанию дует в -Z).
static func create(parent: Node, pos: Vector3, rot: Basis = Basis()) -> StaticBody3D:
	var f: StaticBody3D = (load("res://scripts/fan.gd") as GDScript).new()
	parent.add_child(f)
	f.global_transform = Transform3D(rot, pos)
	f.setup()
	# для save_load.gd: сохраняется как конструкция (статичен — origin не меняется)
	f.set_meta("contraption", "fan")
	f.set_meta("contraption_origin", Transform3D(rot, pos))
	f.set_meta("contraption_offset", Transform3D.IDENTITY)
	return f


func _process(delta: float) -> void:
	if _rotor:
		_rotor.rotate_z(SPIN_SPEED * delta)


func _physics_process(_delta: float) -> void:
	if _zone == null or _in_zone.is_empty():
		return
	var axis := -global_transform.basis.z.normalized()
	var origin := _zone.global_position - axis * (ZONE_SIZE.z * 0.5)
	for b: Variant in _in_zone.values():
		if not is_instance_valid(b):
			continue
		var rb := b as RigidBody3D
		if rb.freeze:
			continue
		var d := clampf((rb.global_position - origin).dot(axis), 0.0, ZONE_SIZE.z)
		var k := 1.0 - d / ZONE_SIZE.z
		rb.sleeping = false
		# не больше ~4 g: иначе шарик (50 г) улетал как пуля и пробивал бортики
		rb.apply_central_force(axis * minf(strength * k, rb.mass * 40.0))


func _build() -> void:
	# детали никто не перекрашивает — материалы общие на все вентиляторы (свой кэш, см. _mats)
	if _mats.is_empty():
		_build_mats()
	var mat_body: StandardMaterial3D = _mats["body"]
	var mat_blade: StandardMaterial3D = _mats["blade"]
	var mat_accent: StandardMaterial3D = _mats["accent"]
	Materials.setup_body(self, Materials.METAL)
	# основание и стойка (с коллизией)
	_part(Vector3(0.5, 0.08, 0.5), Vector3(0, 0.04, 0), mat_body, true)
	_part(Vector3(0.08, HUB_HEIGHT - 0.1, 0.08), Vector3(0, 0.04 + (HUB_HEIGHT - 0.1) * 0.5, 0), mat_body, true)
	# мотор и защитное кольцо спереди
	var motor := MeshInstance3D.new()
	motor.layers = Materials.PROP_LAYERS
	motor.mesh = Meshes.cylinder(0.1, 0.1, 0.25, 16, 1)
	motor.material_override = mat_accent
	Materials.lod(motor, Materials.RANGE_MEDIUM)
	motor.rotation_degrees = Vector3(90, 0, 0)
	motor.position = Vector3(0, HUB_HEIGHT, 0.05)
	add_child(motor)
	var ring := MeshInstance3D.new()
	ring.layers = Materials.PROP_LAYERS
	ring.mesh = Meshes.torus(0.37, 0.4, 24, 6)
	ring.material_override = mat_body
	Materials.lod(ring, Materials.RANGE_MEDIUM, false) # тонкое кольцо: без тени
	ring.rotation_degrees = Vector3(90, 0, 0)
	ring.position = Vector3(0, HUB_HEIGHT, -0.12)
	add_child(ring)
	var col := CollisionShape3D.new()
	var cs := BoxShape3D.new()
	cs.size = Vector3(0.8, 0.8, 0.3)
	col.shape = cs
	col.position = Vector3(0, HUB_HEIGHT, -0.02)
	add_child(col)
	# лопасти на вращающемся узле
	_rotor = Node3D.new()
	_rotor.position = Vector3(0, HUB_HEIGHT, -0.1)
	add_child(_rotor)
	for i in 4:
		var pivot := Node3D.new()
		pivot.rotation = Vector3(0, 0, i * PI * 0.5)
		_rotor.add_child(pivot)
		var blade := MeshInstance3D.new()
		blade.layers = Materials.PROP_LAYERS
		var bm := BoxMesh.new()
		bm.size = Vector3(0.14, 0.3, 0.02)
		blade.mesh = bm
		blade.material_override = mat_blade
		Materials.lod(blade, Materials.RANGE_MEDIUM)
		blade.position = Vector3(0, 0.2, 0)
		blade.rotation_degrees = Vector3(0, 25, 0)
		pivot.add_child(blade)
	# обтекатель-втулка в центре лопастей (крутится вместе с ротором)
	var hub := MeshInstance3D.new()
	hub.layers = Materials.PROP_LAYERS
	hub.mesh = Meshes.cylinder(0.045, 0.055, 0.04, 12, 1)
	hub.material_override = _mats["hub"]
	Materials.lod(hub, Materials.RANGE_SMALL, false)
	hub.rotation_degrees = Vector3(-90, 0, 0) # узкий торец вперёд (-Z)
	_rotor.add_child(hub)
	# зона обдува вперёд (-Z)
	_zone = Area3D.new()
	_zone.name = "Zone"
	_zone.position = Vector3(0, HUB_HEIGHT, -0.3 - ZONE_SIZE.z * 0.5)
	var zc := CollisionShape3D.new()
	var zs := BoxShape3D.new()
	zs.size = ZONE_SIZE
	zc.shape = zs
	_zone.add_child(zc)
	# список тел в зоне по сигналам — без get_overlapping_bodies() (новый массив) каждый шаг
	_zone.monitorable = false # зону никто не отслеживает (area_entered нигде нет) — меньше пар в Jolt
	_zone.body_entered.connect(_on_zone_entered)
	_zone.body_exited.connect(_on_zone_exited)
	add_child(_zone)


func _on_zone_entered(n: Node3D) -> void:
	if n is RigidBody3D:
		_in_zone[n.get_instance_id()] = n


func _on_zone_exited(n: Node3D) -> void:
	_in_zone.erase(n.get_instance_id())


func _part(size: Vector3, pos: Vector3, mat: Material, collide: bool) -> void:
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	mi.position = pos
	add_child(mi)
	if collide:
		var col := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = size
		col.shape = shape
		col.position = pos
		add_child(col)


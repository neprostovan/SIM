extends RefCounted
## Разрушаемые постройки — чтобы было что ломать машиной, бомбой, пушкой или Бактерией:
##   "house"          — кирпичный домик с дверью, окнами и крышей из досок (кирпичи — "house_brick")
##   "crate_tower"    — башня из ломких ящиков
##   "barrel_pyramid" — пирамида бочек с топливом (одна взорвётся — рванут все)
## Всё появляется «спящим»: физика просыпается, только когда что-то заденет — не тормозит, пока стоит.
## Кирпич, сорвавшийся с места, шлёт событие разрушения (комбо в missions.gd).

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Missions := preload("res://scripts/missions.gd")

const KINDS := ["house", "crate_tower", "barrel_pyramid"]
## Кирпич: на ПК мельче и больше штук, на телефоне крупнее (лимит предметов ~120–150)
const BRICK_PC := Vector3(0.5, 0.25, 0.25)
const BRICK_MOBILE := Vector3(0.75, 0.375, 0.3)
const HOUSE := Vector2(3.0, 3.0) ## ширина, глубина (м)
const WALL_H := 2.0
const ROOF := Vector3(HOUSE.x + 0.5, 0.06, 0.5) ## доска крыши ("roof_board")
const BRICK_COLORS: Array[Color] = [Color(0.72, 0.3, 0.22), Color(0.66, 0.27, 0.2), Color(0.78, 0.36, 0.26)]

## props.gd сам грузит этот файл (кирпичи) — здесь берём его без preload, чтобы не было цикла
static func _props() -> GDScript:
	return load("res://scripts/props.gd")


static var _brick_mesh := {}
static var _brick_shape := {}


static func brick_size() -> Vector3:
	return BRICK_MOBILE if OS.has_feature("mobile") else BRICK_PC


## Примерное число тел — main.spawn освобождает под них место заранее.
static func count(kind: String) -> int:
	match kind:
		"house":
			var b := brick_size()
			var per_row := int(round((HOUSE.x + HOUSE.y) * 2.0 / b.x))
			return per_row * int(round(WALL_H / b.y)) + 8
		"crate_tower":
			return 20
		"barrel_pyramid":
			return 10
	return 1


## Строит постройку kind на земле в точке ground, повёрнутую rot. Возвращает тела.
static func build(kind: String, parent: Node, ground: Vector3, rot: Basis) -> Array:
	var root := Transform3D(rot, ground)
	var out: Array = []
	match kind:
		"house": _house(parent, root, out)
		"crate_tower": _tower(parent, root, out)
		"barrel_pyramid": _pyramid(parent, root, out)
	for b in out:
		if b is RigidBody3D:
			(b as RigidBody3D).sleeping = true
	return out


## Один кирпич (и для загрузки сохранения: _props().spawn("house_brick")).
static func brick(parent: Node, xf: Transform3D, size := Vector3.ZERO, kind := "house_brick") -> RigidBody3D:
	if size == Vector3.ZERO:
		size = brick_size()
	var key := str(size)
	if not _brick_mesh.has(key):
		_brick_mesh[key] = Meshes.rounded_box(size * 0.98, 0.02)
		var bs := BoxShape3D.new()
		bs.size = size
		_brick_shape[key] = bs
	var b: RigidBody3D = load("res://scripts/structures.gd").Brick.new()
	b.add_to_group("props")
	b.set_meta("kind", kind)
	Materials.setup_body(b, Materials.STONE, size.x * size.y * size.z, 0.6)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _brick_mesh[key]
	mi.layers = Materials.PROP_LAYERS
	if kind == "roof_board":
		mi.material_override = Materials.shared_material(Materials.WOOD, Color(0.55, 0.38, 0.24))
	else:
		mi.material_override = Materials.shared_material(Materials.STONE, BRICK_COLORS[randi() % BRICK_COLORS.size()])
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	b.add_child(mi)
	var cs := CollisionShape3D.new()
	cs.shape = _brick_shape[key]
	b.add_child(cs)
	b.transform = xf
	parent.add_child(b)
	var sfx = parent.get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.attach(b, "wood")
	return b


## Кирпич: первый раз сдвинулся быстро — «разрушение» для комбо.
class Brick extends RigidBody3D:
	var _reported := false
	var _age := 0.0

	func _physics_process(delta: float) -> void:
		_age += delta
		if _reported:
			set_physics_process(false)
			return
		if _age > 1.0 and linear_velocity.length() > 2.5:
			_reported = true
			Missions.report(get_tree(), "destroy", 1)


static func _house(parent: Node, root: Transform3D, out: Array) -> void:
	var b := brick_size()
	var rows := int(round(WALL_H / b.y))
	var hx := HOUSE.x * 0.5
	var hz := HOUSE.y * 0.5
	# стены по периметру: 4 стороны, кирпичи вдоль стены, ряды вперевязку
	var sides := [
		[Vector3(-hx, 0, hz), Vector3(1, 0, 0), HOUSE.x, "front"],
		[Vector3(hx, 0, -hz), Vector3(-1, 0, 0), HOUSE.x, "back"],
		[Vector3(hx, 0, hz), Vector3(0, 0, -1), HOUSE.y, "right"],
		[Vector3(-hx, 0, -hz), Vector3(0, 0, 1), HOUSE.y, "left"],
	]
	for row in rows:
		var y := b.y * (row + 0.5) + 0.01
		var shift := (b.x * 0.5) if row % 2 == 1 else 0.0
		for sd in sides:
			var start: Vector3 = sd[0]
			var dir: Vector3 = sd[1]
			var length: float = sd[2]
			var name: String = sd[3]
			var n := int(floor((length - b.z) / b.x))
			for k in n:
				var along := b.z * 0.5 + shift + b.x * (k + 0.5)
				if along + b.x * 0.5 > length - b.z * 0.5 + 0.01:
					continue
				var c := along - length * 0.5
				# дверь (перед) и окна (бока)
				if name == "front" and absf(c) < 0.55 and y < 1.5:
					continue
				if (name == "left" or name == "right") and absf(c) < 0.45 and y > 0.8 and y < 1.5:
					continue
				var pos := start + dir * along + Vector3(0, y, 0)
				var basis := Basis.looking_at(dir.cross(Vector3.UP), Vector3.UP) # длинная сторона вдоль стены
				out.append(brick(parent, root * Transform3D(basis, pos), b))
	# крыша: доски поперёк, лежат на стенах
	var top := rows * b.y + 0.04
	var boards := int(ceil((HOUSE.y + 0.5) / ROOF.z))
	for i in boards:
		var z := -hz - 0.25 + ROOF.z * (i + 0.5)
		out.append(brick(parent, root * Transform3D(Basis(), Vector3(0, top, z)), ROOF, "roof_board"))


static func _tower(parent: Node, root: Transform3D, out: Array) -> void:
	var s := 0.62 # шаг ломкого ящика (~0.6 м)
	for level in 5:
		for ix in 2:
			for iz in 2:
				var pos := Vector3((ix - 0.5) * s, s * (level + 0.5) + 0.01, (iz - 0.5) * s)
				var c: RigidBody3D = _props().spawn(parent, "crate", root * pos, root.basis)
				if c:
					out.append(c)


static func _pyramid(parent: Node, root: Transform3D, out: Array) -> void:
	var d := 0.52 # бочка ⌀0.48, высота 0.8
	var rows := [4, 3, 2, 1]
	for r in rows.size():
		var n: int = rows[r]
		for i in n:
			var pos := Vector3((i - (n - 1) * 0.5) * d, 0.8 * r + 0.41, 0)
			var bar: RigidBody3D = _props().spawn(parent, "barrel", root * pos, root.basis)
			if bar:
				out.append(bar)

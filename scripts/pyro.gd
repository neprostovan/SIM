extends RigidBody3D
## Пиротехника (setup(kind) до add_child):
##   "firecracker" — петарда: фитиль искрит FUSE с, потом громкий хлопок, толкает соседей,
##                   поджигает соседнюю пиротехнику и бомбы (как bomb.detonate, но слабее).
##   "firework"    — салют: фитиль, затем ракета летит вдоль своей оси (ставится вертикально)
##                   и в высоте рассыпается цветным шаром искр с треском.
##   "spinner"     — пчёлка: после фитиля бешено крутится, жужжит, сыплет искрами по кругу,
##                   взлетает на несколько метров и гаснет — без взрыва. Огарок падает и исчезает.
## Чесночки — garlic.gd. Взрыв рядом укорачивает fuse (bomb.detonate) — пиротехника рвётся цепочкой.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const CRACKER_R := 0.022
const CRACKER_H := 0.11
const CRACKER_FUSE := 3.0
const CRACKER_RADIUS := 1.6 ## м — кого толкает хлопок
const CRACKER_POWER := 5.0 ## м/с в эпицентре

const ROCKET_R := 0.032
const ROCKET_H := 0.22
const ROCKET_FUSE := 2.0
const ROCKET_BURN := 1.3 ## с — сколько летит
const ROCKET_THRUST := 7.0 ## Н при массе ~0.15 кг: ~35 м/с², выше 20 м
const SPIN_R := 0.03
const SPIN_H := 0.026
const SPIN_FUSE := 1.5
const SPIN_BURN := 3.5 ## с — крутится и летит
const SPIN_SPEED := 45.0 ## рад/с
const SPIN_LIFT_AFTER := 0.6 ## с на земле, потом взлёт
const SPIN_LIFT := 1.15 ## подъёмная сила в долях веса
const SPENT_TIME := 5.0 ## с — огарок лежит, потом исчезает
const Bee := preload("res://scripts/bee.gd")
const Missions := preload("res://scripts/missions.gd")

const BURST_COLORS: Array[Color] = [Color(1.0, 0.25, 0.2), Color(0.3, 1.0, 0.35), Color(0.35, 0.55, 1.0),
		Color(1.0, 0.85, 0.25), Color(1.0, 0.35, 0.95), Color(0.3, 1.0, 1.0)]

var kind := "firecracker"
var fuse := CRACKER_FUSE
var _burn := -1.0 ## >= 0 — ракета летит
var _spark_t := 0.0
var _done := false
var _spent := -1.0 ## >= 0 — пчёлка догорела
var _buzz: AudioStreamPlayer3D
var _spin_col := Color.YELLOW

static var _meshes := {}
static var _stick: Mesh
static var _burst_mat: StandardMaterial3D
static var _burst_mesh: QuadMesh


func setup(k: String) -> void:
	kind = k
	add_to_group("props")
	set_meta("kind", kind)
	var rocket := kind == "firework"
	var spinner := kind == "spinner"
	var r := ROCKET_R if rocket else (SPIN_R if spinner else CRACKER_R)
	var h := ROCKET_H if rocket else (SPIN_H if spinner else CRACKER_H)
	fuse = ROCKET_FUSE if rocket else (SPIN_FUSE if spinner else CRACKER_FUSE)
	Materials.setup_body(self, Materials.WOOD, PI * r * r * h, 0.35)
	continuous_cd = true
	if rocket:
		angular_damp = 4.0 # летит ровно, не кувыркается
	if not _meshes.has(kind):
		_meshes[kind] = Meshes.rounded_cylinder(r, h)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _meshes[kind]
	mi.layers = Materials.PROP_LAYERS
	var tint := Color(0.85, 0.1, 0.08) if not rocket else BURST_COLORS[randi() % BURST_COLORS.size()].lerp(Color.WHITE, 0.2)
	if spinner:
		_spin_col = BURST_COLORS[randi() % BURST_COLORS.size()]
		tint = Color(1.0, 0.78, 0.1) # жёлтая, с крылышками
	var mat := Materials.material(Materials.PLASTIC, tint)
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_SMALL)
	add_child(mi)
	if rocket: # палочка-стабилизатор под ракетой
		if _stick == null:
			var bm := BoxMesh.new()
			bm.size = Vector3(0.012, 0.45, 0.012)
			_stick = bm
		var st := MeshInstance3D.new()
		st.mesh = _stick
		st.position = Vector3(ROCKET_R + 0.006, -h * 0.5 - 0.1, 0.0)
		st.layers = Materials.PROP_LAYERS
		st.material_override = Materials.material(Materials.WOOD, Color(0.75, 0.6, 0.4))
		Materials.lod(st, Materials.RANGE_SMALL)
		add_child(st)
	if spinner: # два крылышка-пропеллера под углом
		for side in [-1.0, 1.0]:
			var wing := MeshInstance3D.new()
			var wm := BoxMesh.new()
			wm.size = Vector3(0.05, 0.003, 0.018)
			wing.mesh = wm
			wing.position = Vector3(side * (SPIN_R + 0.022), h * 0.3, 0.0)
			wing.rotation = Vector3(side * 0.5, 0.0, 0.0)
			wing.layers = Materials.PROP_LAYERS
			wing.material_override = Materials.material(Materials.PLASTIC, Color(0.1, 0.1, 0.1))
			Materials.lod(wing, Materials.RANGE_SMALL)
			add_child(wing)
	var col := CollisionShape3D.new()
	var cs := CylinderShape3D.new()
	cs.radius = r
	cs.height = h
	col.shape = cs
	add_child(col)


func _ready() -> void:
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("fuse", global_position, 0.5)


func _physics_process(delta: float) -> void:
	if _done:
		return
	_spark_t -= delta
	var up := global_basis.y.normalized()
	var half := (ROCKET_H if kind == "firework" else CRACKER_H) * 0.5
	if _spent >= 0.0: # огарок пчёлки
		_spent += delta
		if _spent > SPENT_TIME:
			_done = true
			remove_from_group("props")
			queue_free()
		return
	if kind == "spinner" and _burn >= 0.0:
		_spin(delta, up)
		return
	if _burn >= 0.0: # ракета летит: тяга и искристый хвост
		_burn += delta
		sleeping = false
		apply_central_force(up * ROCKET_THRUST)
		if _spark_t <= 0.0:
			_spark_t = 0.05
			_sparks(global_position - up * half, -up, 0.35)
		if _burn >= ROCKET_BURN:
			_firework_burst()
		return
	fuse -= delta
	if _spark_t <= 0.0: # тлеющий фитиль
		_spark_t = 0.15
		_sparks(global_position + (up if kind == "firecracker" else -up) * half, up, 0.0)
	if fuse <= 0.0:
		explode()


## Зовут и bomb.detonate (через fuse), и сам фитиль.
func explode() -> void:
	if _done or not is_inside_tree():
		return
	if kind == "spinner":
		if _burn < 0.0: # фитиль догорел — закрутилась
			_burn = 0.0
			_start_buzz()
		return
	if kind == "firework":
		if _burn < 0.0: # фитиль догорел — старт
			_burn = 0.0
			var sfx = get_tree().get_first_node_in_group("sfx")
			if sfx:
				sfx.play("shot_rocket", global_position, 0.6)
		return
	_done = true
	var pos := global_position
	bang(self, pos, CRACKER_RADIUS, CRACKER_POWER, [get_rid()])
	remove_from_group("props")
	queue_free()


## Пчёлка горит: крутится вокруг своей оси, искры веером по кругу, взлетает и жужжит всё выше.
func _spin(delta: float, up: Vector3) -> void:
	_burn += delta
	sleeping = false
	var k := clampf(_burn / 0.4, 0.0, 1.0) # раскручивается за 0.4 с
	angular_velocity = angular_velocity.lerp(up * SPIN_SPEED * k, 0.25)
	if _burn > SPIN_LIFT_AFTER:
		apply_central_force(Vector3.UP * mass * 9.8 * SPIN_LIFT + up * mass * 2.0)
	if _buzz:
		_buzz.pitch_scale = 3.2 + 1.2 * k + 0.4 * sin(_burn * 9.0)
	if _spark_t <= 0.0:
		_spark_t = 0.04
		var side := global_basis.x.normalized()
		var tang := global_basis.z.normalized()
		_sparks(global_position + side * SPIN_R, tang, 0.25)
		_sparks(global_position - side * SPIN_R, -tang, 0.25)
	if _glow:
		_glow.light_energy = 1.5 + randf() * 0.8
	if _burn >= SPIN_BURN: # догорела — без взрыва
		_spent = 0.0
		if _buzz:
			_buzz.queue_free()
			_buzz = null
		if _glow:
			_glow.queue_free()
			_glow = null
		var mi := get_node_or_null("Mesh") as MeshInstance3D
		if mi:
			mi.material_override = Materials.material(Materials.PLASTIC, Color(0.15, 0.12, 0.1)) # обугленная


var _glow: OmniLight3D


func _start_buzz() -> void:
	Bee._build_shared()
	_buzz = AudioStreamPlayer3D.new()
	_buzz.stream = Bee._buzz
	_buzz.pitch_scale = 3.2
	_buzz.unit_size = 2.0
	_buzz.max_distance = 30.0
	_buzz.volume_db = -4.0
	var st = get_tree().get_first_node_in_group("settings")
	if st:
		var v := float(st.get_value("sfx_volume"))
		_buzz.volume_db = -80.0 if v <= 0.001 else _buzz.volume_db + linear_to_db(v)
	add_child(_buzz)
	_buzz.play()
	_glow = OmniLight3D.new()
	_glow.light_color = _spin_col
	_glow.light_energy = 2.0
	_glow.omni_range = 3.5
	_glow.shadow_enabled = false
	add_child(_glow)


## Хлопок петарды: звук, искры, вспышка, толчок и поджиг соседних фитилей.
static func bang(node: Node3D, pos: Vector3, radius: float, power: float, exclude: Array[RID], volume := 1.0) -> void:
	var tree := node.get_tree()
	var sfx = tree.get_first_node_in_group("sfx")
	if sfx:
		sfx.play("firecracker", pos, volume)
	var fx = tree.get_first_node_in_group("fx")
	if fx:
		fx.burst("sparks", pos, Vector3.UP, 1.0)
		fx.burst("dust", pos, Vector3.UP, 0.4, Color(0.6, 0.6, 0.6, 1.0))
		fx.shake(pos, 0.25)
	_flash(node, pos, Color(1.0, 0.85, 0.6), 8.0, 6.0, 0.15)
	var q := PhysicsShapeQueryParameters3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = radius
	q.shape = sphere
	q.transform = Transform3D(Basis(), pos)
	q.exclude = exclude
	var seen := {}
	for hit in node.get_world_3d().direct_space_state.intersect_shape(q, 32):
		var b := hit["collider"] as RigidBody3D
		if b == null or seen.has(b):
			continue
		seen[b] = true
		var d := b.global_position - pos
		if b.has_method("explode") and "fuse" in b:
			b.set("fuse", minf(b.get("fuse"), 0.1 + d.length() * 0.1))
		if b.freeze:
			continue
		var k := 1.0 - clampf(d.length() / radius, 0.0, 1.0)
		b.sleeping = false
		b.apply_central_impulse((d + Vector3.UP * 0.4).normalized() * power * k * b.mass)


## Салют: цветной шар искр, вспышка, хлопок и треск следом.
func _firework_burst() -> void:
	_done = true
	Missions.report(get_tree(), "firework", 1)
	var pos := global_position
	var c := BURST_COLORS[randi() % BURST_COLORS.size()]
	var tree := get_tree()
	var sfx = tree.get_first_node_in_group("sfx")
	if sfx:
		sfx.play("firecracker", pos, 1.0)
		for i in 8: # треск рассыпающихся звёздочек
			tree.create_timer(0.35 + i * 0.09 + randf() * 0.06).timeout.connect(
					sfx.play.bind("snap", pos + Vector3(randf_range(-3, 3), randf_range(-3, 1), randf_range(-3, 3)), 0.5))
	_flash(self, pos, c, 14.0, 30.0, 0.9)
	_star_burst(get_parent(), pos, c)
	remove_from_group("props")
	queue_free()


func _sparks(pos: Vector3, dir: Vector3, k: float) -> void:
	var fx = get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("sparks", pos, dir, k)


static func _flash(node: Node, pos: Vector3, color: Color, energy: float, rng: float, time: float) -> void:
	var parent := node.get_parent()
	if parent == null:
		return
	var l := OmniLight3D.new()
	l.light_color = color
	l.light_energy = energy
	l.omni_range = rng
	l.shadow_enabled = false
	parent.add_child(l)
	l.global_position = pos
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, time)
	tw.tween_callback(l.queue_free)


## Шар цветных искр (свои частицы: пул fx.gd рисует искры только оранжевыми).
static func _star_burst(parent: Node, pos: Vector3, color: Color) -> void:
	if parent == null:
		return
	if _burst_mat == null:
		_burst_mat = StandardMaterial3D.new()
		_burst_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_burst_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_burst_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_burst_mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
		_burst_mat.vertex_color_use_as_albedo = true
		_burst_mesh = QuadMesh.new()
		_burst_mesh.size = Vector2(0.18, 0.18)
		_burst_mesh.material = _burst_mat
	var p := CPUParticles3D.new()
	p.one_shot = true
	p.explosiveness = 1.0
	p.amount = 40 if OS.has_feature("mobile") else 80
	p.lifetime = 1.8
	p.mesh = _burst_mesh
	p.direction = Vector3.UP
	p.spread = 180.0
	p.initial_velocity_min = 6.0
	p.initial_velocity_max = 8.5
	p.gravity = Vector3(0, -2.5, 0)
	p.damping_min = 2.0
	p.damping_max = 3.0
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1).lerp(color, 0.3))
	g.set_color(1, Color(color.r, color.g, color.b, 0.0))
	g.add_point(0.6, color)
	p.color_ramp = g
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(p)
	p.global_position = pos
	p.emitting = true
	p.finished.connect(p.queue_free)

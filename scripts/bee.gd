extends RigidBody3D
## Пчела: летает вокруг места, где появилась (рой), жужжит. Игрок подошёл ближе AGGRO_RANGE —
## рой летит за ним и жалит (немного урона, если у игрока есть take_damage). Сильный удар
## (взрыв, бросок, выстрел, хлопушка рядом) сбивает пчелу: падает и через DEAD_TIME исчезает.
##   Bee.swarm(parent, pos) — рой (main.spawn("bees"))
##   Props.spawn("bees")    — одна пчела (загрузка сохранения)

const Materials := preload("res://scripts/materials.gd")

const COUNT := 10 ## пчёл в рое на ПК
const COUNT_MOBILE := 6
const R := 0.03
const SPEED := 2.2 ## м/с, когда кружит
const CHASE_SPEED := 4.0
const AGGRO_RANGE := 6.0
const CALM_RANGE := 12.0 ## дальше — отстаёт и возвращается к улью
const STING_DIST := 0.6
const STING_DAMAGE := 1.5
const STING_COOLDOWN := 3.0
const KILL_DV := 4.5 ## м/с за кадр — сбита
const DEAD_TIME := 10.0

var home := Vector3.ZERO
var _phase := 0.0
var _target: Node3D
var _scan := 0.0
var _sting := 0.0
var _prev_v := Vector3.ZERO
var _dead := false
var _dead_t := 0.0
var _wings: Array[Node3D] = []
var _audio: AudioStreamPlayer3D

static var _body_mesh: CapsuleMesh
static var _stripe_mesh: CylinderMesh
static var _wing_mesh: QuadMesh
static var _mat_body: StandardMaterial3D
static var _mat_stripe: StandardMaterial3D
static var _mat_wing: StandardMaterial3D
static var _shape: SphereShape3D
static var _buzz: AudioStreamWAV


static func count() -> int:
	return COUNT_MOBILE if OS.has_feature("mobile") else COUNT


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "bees")
	_build_shared()
	mass = 0.05
	gravity_scale = 0.0
	lock_rotation = true
	linear_damp = 1.0
	continuous_cd = true
	_phase = randf() * TAU
	var root := Node3D.new()
	root.name = "Mesh"
	add_child(root)
	var body := MeshInstance3D.new()
	body.mesh = _body_mesh
	body.material_override = _mat_body
	body.rotation = Vector3(PI * 0.5, 0.0, 0.0) # капсула вдоль -Z (вперёд)
	root.add_child(body)
	for z in [-0.005, 0.02]:
		var s := MeshInstance3D.new()
		s.mesh = _stripe_mesh
		s.material_override = _mat_stripe
		s.rotation = Vector3(PI * 0.5, 0.0, 0.0)
		s.position = Vector3(0, 0, z)
		root.add_child(s)
	for side in [-1.0, 1.0]:
		var pivot := Node3D.new()
		pivot.position = Vector3(0.008 * side, 0.016, -0.004)
		root.add_child(pivot)
		var w := MeshInstance3D.new()
		w.mesh = _wing_mesh
		w.material_override = _mat_wing
		w.position = Vector3(0.022 * side, 0, 0)
		w.rotation = Vector3(-PI * 0.5, 0, 0)
		pivot.add_child(w)
		_wings.append(pivot)
	for n in root.find_children("*", "MeshInstance3D", true, false):
		var mi := n as MeshInstance3D
		mi.layers = Materials.PROP_LAYERS
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		Materials.lod(mi, Materials.RANGE_SMALL)
	var cs := CollisionShape3D.new()
	cs.shape = _shape
	add_child(cs)


func _ready() -> void:
	if home == Vector3.ZERO:
		home = global_position
	_audio = AudioStreamPlayer3D.new()
	_audio.stream = _buzz
	_audio.unit_size = 0.8
	_audio.max_distance = 12.0
	_audio.pitch_scale = randf_range(0.9, 1.15)
	_audio.volume_db = -10.0
	var st = get_tree().get_first_node_in_group("settings")
	if st:
		var v := float(st.get_value("sfx_volume"))
		if v <= 0.001:
			_audio.volume_db = -80.0
		else:
			_audio.volume_db += linear_to_db(v)
	add_child(_audio)
	_audio.play(randf() * 0.5)


func _process(delta: float) -> void:
	if _dead:
		return
	var flap := sin(Time.get_ticks_msec() * 0.25 + _phase) * 0.7
	for i in _wings.size():
		_wings[i].rotation.z = flap * (1.0 if i == 0 else -1.0)


func _physics_process(delta: float) -> void:
	var v := linear_velocity
	if _dead:
		_dead_t += delta
		if _dead_t > DEAD_TIME:
			remove_from_group("props")
			queue_free()
		return
	if (v - _prev_v).length() > KILL_DV:
		_die()
		return
	_phase += delta
	_sting -= delta
	_scan -= delta
	if _scan <= 0.0:
		_scan = 0.4
		_target = _find_player()
	var pos := global_position
	var goal: Vector3
	var speed := SPEED
	if _target:
		goal = _target.global_position + Vector3.UP * 1.4 \
				+ Vector3(cos(_phase * 3.0), sin(_phase * 5.0) * 0.4, sin(_phase * 3.0)) * 0.5
		speed = CHASE_SPEED
		var head := _target.global_position + Vector3.UP * 1.3
		if _sting <= 0.0 and pos.distance_to(head) < STING_DIST and _target.has_method("take_damage"):
			_sting = STING_COOLDOWN
			_target.take_damage(STING_DAMAGE)
			var sfx = get_tree().get_first_node_in_group("sfx")
			if sfx:
				sfx.play("snap", pos, 0.25)
	else: # кружит у дома по «восьмёркам» с дрожью
		goal = home + Vector3(cos(_phase * 0.9) * 1.2, 0.6 + sin(_phase * 1.7) * 0.4, sin(_phase * 1.3) * 1.2)
	var want := (goal - pos).limit_length(1.0) * speed
	want += Vector3(randf_range(-1, 1), randf_range(-1, 1), randf_range(-1, 1)) * 0.8
	apply_central_force((want - v) * mass * 6.0)
	sleeping = false
	_prev_v = linear_velocity
	if v.length_squared() > 0.04:
		var mesh := get_node("Mesh") as Node3D
		var f := v.normalized()
		if absf(f.y) < 0.98:
			mesh.global_basis = Basis.looking_at(f, Vector3.UP)


func _find_player() -> Node3D:
	var best: Node3D = null
	var best_d := INF
	var keep := _target != null
	for p in get_tree().get_nodes_in_group("player"):
		var n := p as Node3D
		if n == null or (n.get("dead") == true):
			continue
		var d := n.global_position.distance_to(global_position)
		var lim := CALM_RANGE if keep else AGGRO_RANGE
		if d < lim and d < best_d:
			best = n
			best_d = d
	return best


func _die() -> void:
	_dead = true
	gravity_scale = 1.0
	lock_rotation = false
	linear_damp = 0.1
	if _audio:
		_audio.stop()


static func _build_shared() -> void:
	if _body_mesh:
		return
	_body_mesh = CapsuleMesh.new()
	_body_mesh.radius = 0.016
	_body_mesh.height = 0.062
	_body_mesh.radial_segments = 8
	_body_mesh.rings = 3
	_stripe_mesh = CylinderMesh.new()
	_stripe_mesh.top_radius = 0.0168
	_stripe_mesh.bottom_radius = 0.0168
	_stripe_mesh.height = 0.008
	_stripe_mesh.radial_segments = 8
	_stripe_mesh.rings = 1
	_wing_mesh = QuadMesh.new()
	_wing_mesh.size = Vector2(0.04, 0.022)
	_mat_body = StandardMaterial3D.new()
	_mat_body.albedo_color = Color(1.0, 0.75, 0.08)
	_mat_body.roughness = 0.6
	_mat_stripe = StandardMaterial3D.new()
	_mat_stripe.albedo_color = Color(0.06, 0.05, 0.03)
	_mat_stripe.roughness = 0.7
	_mat_wing = StandardMaterial3D.new()
	_mat_wing.albedo_color = Color(0.9, 0.95, 1.0, 0.45)
	_mat_wing.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_mat_wing.cull_mode = BaseMaterial3D.CULL_DISABLED
	_mat_wing.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_shape = SphereShape3D.new()
	_shape.radius = R
	_buzz = _make_buzz()


## Жужжание: пилообразный тон ~190 Гц с вибрато и дрожью громкости, петля 0.5 с.
static func _make_buzz() -> AudioStreamWAV:
	const RATE := 22050
	var n := RATE / 2
	var data := PackedByteArray()
	data.resize(n * 2)
	var ph := 0.0
	for i in n:
		var t := float(i) / RATE
		# частоты кратны 2 Гц — петля без щелчка на стыке
		var f := 190.0 + 6.0 * sin(TAU * 8.0 * t)
		ph = fmod(ph + f / RATE, 1.0)
		var saw := ph * 2.0 - 1.0
		var amp := 0.55 + 0.25 * sin(TAU * 26.0 * t)
		data.encode_s16(i * 2, int(clampf(saw * amp, -1.0, 1.0) * 12000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_end = n
	return w


static func spawn_one(parent: Node, pos: Vector3, home_pos := Vector3.ZERO) -> RigidBody3D:
	var b: RigidBody3D = load("res://scripts/bee.gd").new()
	b.home = home_pos
	b.position = pos
	parent.add_child(b)
	return b


static func swarm(parent: Node, pos: Vector3) -> Array:
	var out: Array = []
	var home_pos := pos + Vector3.UP * 0.3
	for i in count():
		var off := Vector3(randf_range(-0.4, 0.4), randf_range(0.2, 0.8), randf_range(-0.4, 0.4))
		out.append(spawn_one(parent, pos + off, home_pos))
	return out

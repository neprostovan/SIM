extends RigidBody3D
## Двигатель: металлический цилиндр с соплом снизу, тянет вдоль своей +Y.
## Появляется выключенным (успеть приварить); толчок (ПКМ на ПК, толчок в XR) вызывает toggle().
## Тяга прикладывается в точке сопла: кривая установка на конструкции даёт крутящий момент.
## Меш ("Mesh"), форма, пламя, свет и звук строятся в _init — props.gd только ставит transform.
## Состояние вкл/выкл не сохраняется (после загрузки двигатель выключен).
## С проводом (power.gd) им управляет сеть: set_powered(), а toggle() только сообщает об этом.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const RADIUS := 0.08
const HEIGHT := 0.3
const NOZZLE_H := 0.07
## Полый корпус: 0.15 стали -> ~2.1 кг (Materials.mass). 80 Н: один поднимает себя с ускорением ~3 g,
## два — ящик 4.9 кг (суммарно ~9 кг, вес ~89 Н против 160 Н тяги).
const FILL := 0.15
const THRUST := 60.0
## Пока работает — сопротивление воздуха/«дроссель»: связка не уходит в небо за секунды
## (без него одиночный двигатель за 3 с улетал на 120 м). Выключенный падает как обычный металл.
const ON_DAMP := 0.8
const NOZZLE := Vector3(0, -HEIGHT * 0.5 - NOZZLE_H, 0) # точка приложения тяги, локально
const HUM_RATE := 11025
const HUM_SEC := 0.5

var on := false

var _flame: CPUParticles3D
var _light: OmniLight3D
var _hum: AudioStreamPlayer3D
var _glow_mat: StandardMaterial3D
var _nozzle: MeshInstance3D

## Общие на все двигатели ресурсы
static var _body_mesh: ArrayMesh
static var _nozzle_mesh: CylinderMesh
## Сопло: два общих материала (холодное / раскалённое) — при вкл/выкл меняем ссылку, без своих копий.
## Цвета побежалости — GradientTexture2D по UV CylinderMesh: боковая поверхность — v 0..0.5
## (сверху вниз, 0 — у корпуса), торцы — v 0.5..1 (нижний торец — срез сопла, закопчённый).
static var _nozzle_cold: StandardMaterial3D
static var _nozzle_hot: StandardMaterial3D
static var _shape: CylinderShape3D
static var _flame_mesh: QuadMesh
static var _flame_ramp: Gradient
static var _flame_curve: Curve
static var _hum_stream: AudioStreamWAV


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "thruster")
	Materials.setup_body(self, Materials.METAL, PI * RADIUS * RADIUS * HEIGHT, FILL)
	continuous_cd = true
	if _body_mesh == null:
		_build_shared()

	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	mi.mesh = _body_mesh
	# корпус — шлифованная сталь (свой материал: "Mesh" подсвечивают и красят)
	var body_mat := Materials.material(Materials.METAL, Color(0.72, 0.74, 0.78))
	body_mat.roughness = 0.8
	mi.material_override = body_mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)

	var nz := MeshInstance3D.new()
	nz.layers = Materials.PROP_LAYERS
	nz.name = "Nozzle"
	nz.mesh = _nozzle_mesh
	nz.material_override = _nozzle_cold
	Materials.lod(nz, Materials.RANGE_SMALL)
	_nozzle = nz
	nz.position = Vector3(0, -HEIGHT * 0.5 - NOZZLE_H * 0.5, 0)
	add_child(nz)

	# полоса-индикатор у верха: красная — выкл, голубая — работает (материал свой: меняем цвет)
	var band := MeshInstance3D.new()
	band.layers = Materials.PROP_LAYERS
	band.name = "Band"
	band.mesh = Meshes.cylinder(RADIUS + 0.004, RADIUS + 0.004, 0.03, 16, 1)
	_glow_mat = StandardMaterial3D.new()
	_glow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	band.material_override = _glow_mat
	Materials.lod(band, Materials.RANGE_SMALL, false)
	band.position = Vector3(0, HEIGHT * 0.32, 0)
	add_child(band)

	var col := CollisionShape3D.new()
	col.shape = _shape
	col.position = Vector3(0, -NOZZLE_H * 0.5, 0) # форма охватывает и сопло
	add_child(col)

	_flame = CPUParticles3D.new()
	_flame.name = "Flame"
	_flame.emitting = false
	_flame.amount = 20
	_flame.lifetime = 0.22
	_flame.local_coords = false # хвост остаётся позади при полёте
	_flame.mesh = _flame_mesh
	_flame.position = NOZZLE
	_flame.direction = Vector3.DOWN
	_flame.spread = 8.0
	_flame.gravity = Vector3.ZERO
	_flame.initial_velocity_min = 3.0
	_flame.initial_velocity_max = 4.5
	_flame.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_flame.emission_sphere_radius = 0.025
	_flame.scale_amount_min = 0.8
	_flame.scale_amount_max = 1.2
	_flame.scale_amount_curve = _flame_curve
	_flame.color_ramp = _flame_ramp
	_flame.visibility_aabb = AABB(Vector3(-1, -2, -1), Vector3(2, 3, 2))
	add_child(_flame)

	_light = OmniLight3D.new()
	_light.light_color = Color(1.0, 0.6, 0.3)
	_light.light_energy = 0.8
	_light.omni_range = 2.5
	_light.shadow_enabled = false
	_light.position = NOZZLE + Vector3(0, -0.15, 0)
	_light.visible = false
	add_child(_light)

	_hum = AudioStreamPlayer3D.new()
	_hum.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_SQUARE_DISTANCE
	_hum.unit_size = 2.0
	_hum.max_distance = 40.0
	add_child(_hum)
	_apply_state()


## Включить/выключить. Возвращает текст для строки состояния.
func toggle() -> String:
	var pw: Node = get_tree().get_first_node_in_group("power") if is_inside_tree() else null
	if pw and pw.has_wires(self):
		return "Двигатель: управляется проводом"
	on = not on
	sleeping = false
	_apply_state()
	return "Двигатель: %s" % ("вкл" if on else "выкл")


## Электросеть (power.gd): пока к двигателю подключён провод, он работает, только когда есть ток.
func set_powered(p: bool) -> void:
	if on == p:
		return
	on = p
	sleeping = false
	_apply_state()


func _apply_state() -> void:
	if on and not _flame.emitting and is_inside_tree():
		var _mm = get_tree().get_first_node_in_group("memes")
		if _mm:
			_mm.play_at("vint", global_position) # «От винта!»
	_flame.emitting = on
	_light.visible = on
	can_sleep = not on # в Jolt сила не будит спящее тело
	linear_damp = ON_DAMP if on else Materials.LINEAR_DAMP
	_glow_mat.albedo_color = Color(0.3, 0.85, 1.0) if on else Color(0.8, 0.12, 0.08)
	var nzm := _nozzle_hot if on else _nozzle_cold
	if _nozzle.material_override != nzm: # сеттер шлёт команду в RenderingServer
		_nozzle.material_override = nzm
	set_physics_process(on)
	if on:
		if _hum_stream == null:
			_hum_stream = _gen_hum()
		_hum.stream = _hum_stream
		_hum.volume_db = linear_to_db(maxf(0.25 * _sfx_volume(), 0.0001))
		if is_inside_tree():
			_hum.play(randf() * HUM_SEC) # разные фазы: несколько двигателей не гудят в унисон
	elif _hum.playing:
		_hum.stop()


func _ready() -> void:
	set_physics_process(on) # Godot сам включает _physics_process в READY


func _enter_tree() -> void:
	if on and not _hum.playing:
		_hum.play()


func _physics_process(_delta: float) -> void:
	if not on or freeze:
		return
	var b := global_basis
	apply_force(b.y.normalized() * THRUST, b * NOZZLE)


func _sfx_volume() -> float:
	if not is_inside_tree():
		return 1.0
	var s := get_tree().get_first_node_in_group("settings")
	return float(s.get_value("sfx_volume")) if s and s.has_method("get_value") else 1.0


static func _build_shared() -> void:
	_body_mesh = Meshes.rounded_cylinder(RADIUS, HEIGHT)
	_nozzle_mesh = Meshes.cylinder(RADIUS * 0.6, RADIUS * 0.85, NOZZLE_H, 12, 1)
	_shape = CylinderShape3D.new()
	_shape.radius = RADIUS
	_shape.height = HEIGHT + NOZZLE_H
	# побежалость стали: у корпуса серая -> соломенная -> бронзово-фиолетовая -> синяя у среза
	var tint := _vgrad([0.0, 0.16, 0.3, 0.42, 0.5, 0.52, 1.0], [Color(0.45, 0.45, 0.48), Color(0.66, 0.54, 0.32),
			Color(0.5, 0.3, 0.36), Color(0.24, 0.3, 0.52), Color(0.16, 0.16, 0.2), Color(0.05, 0.05, 0.05), Color(0.05, 0.05, 0.05)])
	_nozzle_cold = _nozzle_mat(tint)
	_nozzle_hot = _nozzle_mat(tint)
	# работает: срез и низ раструба светятся оранжевым (emission по той же UV), верх у корпуса — холодный
	_nozzle_hot.emission_enabled = true
	_nozzle_hot.emission_texture = _vgrad([0.0, 0.25, 0.5, 0.52, 1.0], [Color(0, 0, 0), Color(0.05, 0.01, 0.0),
			Color(1.0, 0.42, 0.12), Color(1.0, 0.6, 0.25), Color(1.0, 0.6, 0.25)])
	_nozzle_hot.emission = Color(1, 1, 1)
	_nozzle_hot.emission_energy_multiplier = 1.4
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.no_depth_test = false
	m.disable_receive_shadows = true
	_flame_mesh = QuadMesh.new()
	_flame_mesh.size = Vector2(0.11, 0.11)
	_flame_mesh.material = m
	_flame_ramp = Gradient.new()
	_flame_ramp.offsets = PackedFloat32Array([0.0, 0.25, 0.7, 1.0])
	_flame_ramp.colors = PackedColorArray([Color(0.55, 0.8, 1.0, 1.0), Color(1.0, 0.75, 0.35, 0.95),
			Color(1.0, 0.35, 0.08, 0.6), Color(0.6, 0.1, 0.02, 0.0)])
	_flame_curve = Curve.new()
	_flame_curve.add_point(Vector2(0.0, 0.6))
	_flame_curve.add_point(Vector2(0.3, 1.0))
	_flame_curve.add_point(Vector2(1.0, 0.3))


## Материал сопла: металл с цветом из вертикального градиента (без шумовых текстур Materials —
## у них свой uv1_scale, а градиенту нужна UV меша 1:1).
static func _nozzle_mat(tint: Texture2D) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_texture = tint
	m.metallic = 0.85
	m.roughness = 0.42
	m.texture_repeat = false # градиент по краям не заворачивается
	return m


## Вертикальная текстура-градиент 4x64 (v сверху вниз).
static func _vgrad(offsets: Array, colors: Array) -> GradientTexture2D:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offsets)
	g.colors = PackedColorArray(colors)
	var t := GradientTexture2D.new()
	t.gradient = g
	t.width = 4
	t.height = 64
	t.fill_from = Vector2(0, 0)
	t.fill_to = Vector2(0, 1)
	return t


## Гул: низкочастотный шум + 90/180 Гц (целое число периодов на петлю), стык петли — кроссфейд.
## Один поток на все двигатели, создаётся при первом включении (~6 тыс. сэмплов).
static func _gen_hum() -> AudioStreamWAV:
	var n := int(HUM_RATE * HUM_SEC)
	var xf := int(HUM_RATE * 0.08)
	var raw := PackedFloat32Array()
	raw.resize(n + xf)
	var lo := 0.0
	var lo2 := 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	for i in raw.size():
		lo += (rng.randf_range(-1.0, 1.0) - lo) * 0.12
		lo2 += (lo - lo2) * 0.2
		raw[i] = lo2 * 3.0
	var data := PackedByteArray()
	data.resize(n * 2)
	var peak := 0.0001
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		var s := raw[i]
		if i < xf: # начало петли плавно переходит из её «продолжения» — без щелчка на стыке
			var k := float(i) / xf
			s = raw[i] * k + raw[n + i] * (1.0 - k)
		var t := float(i) / HUM_RATE
		s += 0.35 * sin(TAU * 90.0 * t) + 0.15 * sin(TAU * 180.0 * t)
		out[i] = s
		peak = maxf(peak, absf(s))
	var g := 0.8 / peak * 32767.0
	for i in n:
		data.encode_s16(i * 2, int(clampf(out[i] * g, -32767.0, 32767.0)))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = HUM_RATE
	w.stereo = false
	w.data = data
	w.loop_mode = AudioStreamWAV.LOOP_FORWARD
	w.loop_begin = 0
	w.loop_end = n
	return w

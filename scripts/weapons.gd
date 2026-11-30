extends Node3D
## Оружие: пистолет, АК-47, дробовик, снайперка (мгновенный луч) и базука с гранатомётом (снаряды).
## Один узел на игрока (ребёнок игрока). Оружие выбирается как инструмент (tools.gd: PISTOL…GRENADE),
## игрок зовёт trigger() — темп стрельбы, звук, трассер, вспышку, попадание считает этот узел.
##
## Подключение:
##   var weapons := Weapons.new(); add_child(weapons)
##   weapons.set_view_parent(camera)            # модель в руках (ПК/телефон — камера, шлем — контроллер)
##   weapons.show_tool(tools.tool)              # каждый кадр или при смене инструмента
##   var kick := weapons.trigger(tools.tool, origin, dir, [get_rid()])   # > 0 — выстрел был, это отдача
##
## Попадание пули: импульс в точку; take_damage(урон) — босс и игроки; стекло и ломкий ящик
## разбиваются (smash); бомба и светошумовая взрываются сразу.
## Сеть (net.gd): на клиенте trigger() не стреляет сам, а шлёт запрос хосту (remote_fire).

const Tools := preload("res://scripts/tools.gd")
const Bomb := preload("res://scripts/bomb.gd")
const Materials := preload("res://scripts/materials.gd")

## rate — выстрелов в секунду; spread — разброс, рад; kick — отдача (рад вверх); auto — огонь, пока держат.
const DEFS := {
	Tools.PISTOL: {"rate": 4.0, "dmg": 18.0, "impulse": 5.0, "spread": 0.01, "pellets": 1, "range": 80.0,
		"auto": false, "sound": "shot_pistol", "kick": 0.02},
	Tools.AK47: {"rate": 10.0, "dmg": 14.0, "impulse": 6.0, "spread": 0.018, "pellets": 1, "range": 120.0,
		"auto": true, "sound": "shot_ak", "kick": 0.012},
	Tools.SHOTGUN: {"rate": 1.3, "dmg": 9.0, "impulse": 5.0, "spread": 0.07, "pellets": 9, "range": 35.0,
		"auto": false, "sound": "shot_shotgun", "kick": 0.06},
	Tools.SNIPER: {"rate": 0.8, "dmg": 150.0, "impulse": 45.0, "spread": 0.0, "pellets": 1, "range": 300.0,
		"auto": false, "sound": "shot_sniper", "kick": 0.08},
	Tools.BAZOOKA: {"rate": 0.7, "projectile": "rocket", "auto": false, "sound": "shot_rocket", "kick": 0.05},
	Tools.GRENADE: {"rate": 1.2, "projectile": "grenade", "auto": false, "sound": "shot_grenade", "kick": 0.03},
}
const TRACERS := 10
const TRACER_TIME := 0.06
const VIEW_OFFSET := Vector3(0.2, -0.19, -0.42) # модель относительно камеры

var _cool := 0.0
var _view_parent: Node3D
var _view: Node3D # модель текущего оружия
var _view_tool := -1
var _view_kick := 0.0
var _tracers: Array[MeshInstance3D] = []
var _tracer_age := PackedFloat32Array()
var _next_tracer := 0
var _flash: OmniLight3D
var _flash_t := 0.0
var _flash_mesh: MeshInstance3D
var _flash_n := 0
static var _tracer_mesh: BoxMesh
static var _tracer_mat: StandardMaterial3D


func _ready() -> void:
	add_to_group("weapons")
	if _tracer_mesh == null:
		_tracer_mesh = BoxMesh.new()
		_tracer_mesh.size = Vector3(0.012, 0.012, 1.0)
		# трассер — аддитивный «горячий» штрих: на тёмном фоне светится, на светлом не выглядит
		# плоской жёлтой палкой; без теней и без приёма теней
		_tracer_mat = StandardMaterial3D.new()
		_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_tracer_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_tracer_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_tracer_mat.disable_receive_shadows = true
		_tracer_mat.albedo_color = Color(1.0, 0.78, 0.38, 0.9)
	for i in TRACERS:
		var t := MeshInstance3D.new()
		t.mesh = _tracer_mesh
		t.material_override = _tracer_mat
		t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		t.top_level = true
		t.visible = false
		add_child(t)
		_tracers.append(t)
		_tracer_age.append(1.0)
	_flash = OmniLight3D.new()
	_flash.light_color = Color(1.0, 0.8, 0.45)
	_flash.omni_range = 5.0
	_flash.light_energy = 0.0
	_flash.top_level = true
	_flash.visible = false
	add_child(_flash)
	# видимая вспышка: билборд-звёздочка ребёнком света — показывается и прячется вместе с ним
	_flash_mesh = MeshInstance3D.new()
	_flash_mesh.mesh = Projectile.flash_quad()
	_flash_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_flash.add_child(_flash_mesh)


static func is_auto(tool: int) -> bool:
	return DEFS.has(tool) and DEFS[tool]["auto"]


## Куда крепить модель оружия (камера или контроллер). offset — положение модели в осях родителя.
func set_view_parent(parent: Node3D) -> void:
	_view_parent = parent
	_view_tool = -1


## Показать модель оружия для инструмента (не оружие — убрать).
func show_tool(tool: int) -> void:
	if tool == _view_tool:
		return
	_view_tool = tool
	if is_instance_valid(_view):
		_view.queue_free()
	_view = null
	if not DEFS.has(tool) or not is_instance_valid(_view_parent):
		return
	_view = build_model(tool)
	_view_parent.add_child(_view)
	_view.position = VIEW_OFFSET if _view_parent is Camera3D and not (_view_parent is XRCamera3D) else Vector3(0, -0.02, -0.05)


## Дульный срез в мире (если модели нет — origin).
func muzzle(origin: Vector3) -> Vector3:
	if is_instance_valid(_view) and _view.is_inside_tree():
		var m := _view.get_node_or_null("Muzzle") as Node3D
		if m:
			return m.global_position
	return origin


## Нажатие спуска. Возвращает отдачу (> 0), если выстрел произошёл; 0 — оружие не готово или tool не оружие.
func trigger(tool: int, origin: Vector3, dir: Vector3, exclude: Array[RID] = []) -> float:
	if not DEFS.has(tool) or _cool > 0.0 or dir.length_squared() < 0.0001:
		return 0.0
	var d: Dictionary = DEFS[tool]
	_cool = 1.0 / float(d["rate"])
	dir = dir.normalized()
	var net := get_tree().get_first_node_in_group("net")
	if net and net.is_client():
		net.request_fire(tool, origin, dir) # стреляет хост; у нас — только звук, вспышка и отдача
		_local_fx(d, muzzle(origin), dir)
		return float(d["kick"])
	fire(tool, origin, dir, exclude, muzzle(origin))
	if net:
		net.broadcast_shot(tool, origin, dir) # хост: остальным — звук и трассер
	return float(d["kick"])


## Сам выстрел (без проверки темпа): хост зовёт его и для запросов клиентов.
func fire(tool: int, origin: Vector3, dir: Vector3, exclude: Array[RID], from: Vector3) -> void:
	if not DEFS.has(tool):
		return
	var d: Dictionary = DEFS[tool]
	_local_fx(d, from, dir)
	if d.has("projectile"):
		_launch(str(d["projectile"]), from + dir * 0.3, dir, exclude)
		if tool == Tools.BAZOOKA:
			var mm := get_tree().get_first_node_in_group("memes")
			if mm:
				mm.play_at("adjara", from)
		return
	var space := get_world_3d().direct_space_state
	for i in int(d["pellets"]):
		var sd := dir
		var spread: float = d["spread"]
		if spread > 0.0:
			var side := dir.cross(Vector3.UP)
			if side.length_squared() < 0.001:
				side = dir.cross(Vector3.RIGHT)
			side = side.normalized()
			var up := side.cross(dir)
			var a := randf() * TAU
			var r := sqrt(randf()) * spread
			sd = (dir + (side * cos(a) + up * sin(a)) * r).normalized()
		var to := origin + sd * float(d["range"])
		var q := PhysicsRayQueryParameters3D.create(origin, to)
		q.exclude = exclude
		var hit := space.intersect_ray(q)
		_tracer(from, hit["position"] if not hit.is_empty() else to)
		if not hit.is_empty():
			_bullet_hit(hit, sd, float(d["dmg"]), float(d["impulse"]))


## Чужой выстрел в сетевой игре: только звук, вспышка и трассер (попадания считает хост).
func show_remote(tool: int, origin: Vector3, dir: Vector3) -> void:
	if not DEFS.has(tool) or not is_inside_tree():
		return
	var d: Dictionary = DEFS[tool]
	dir = dir.normalized()
	_local_fx(d, origin + dir * 0.4, dir)
	if d.has("projectile"):
		return
	var to := origin + dir * float(d["range"])
	var hit := get_world_3d().direct_space_state.intersect_ray(PhysicsRayQueryParameters3D.create(origin + dir * 0.6, to))
	_tracer(origin + dir * 0.4, hit["position"] if not hit.is_empty() else to)


func _bullet_hit(hit: Dictionary, dir: Vector3, dmg: float, impulse: float) -> void:
	var pos: Vector3 = hit["position"]
	var normal: Vector3 = hit["normal"]
	var fx := get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("sparks", pos, normal, 0.35)
	var sfx := get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("impact", pos, 0.6)
	var col: Object = hit["collider"]
	if col == null:
		return
	if col.has_method("take_damage"): # босс, другие игроки
		col.take_damage(dmg, dir * minf(impulse * 0.15, 3.0))
	var body := col as RigidBody3D
	if body == null:
		return
	if body.has_method("smash") and body.get_meta("smashable", true): # стекло, бутылка, ломкий ящик, арбуз
		body.smash()
		return
	if body.has_method("explode") and "fuse" in body: # бомба, светошумовая — детонируют от пули
		body.set("fuse", minf(float(body.get("fuse")), 0.03))
	if not body.freeze:
		body.sleeping = false
		body.apply_impulse(dir * impulse, pos - body.global_position)


func _launch(kind: String, from: Vector3, dir: Vector3, exclude: Array[RID]) -> void:
	var p := Projectile.new()
	p.kind = kind
	p.dir = dir
	p.shooter_exclude = exclude
	var root: Node = get_tree().current_scene
	if root and root.get("props_root") is Node:
		root = root.get("props_root")
	root.add_child(p)
	p.global_position = from
	if kind == "rocket":
		p.global_basis = Basis.looking_at(dir, Vector3.UP if absf(dir.y) < 0.99 else Vector3.RIGHT)


## Звук, вспышка и откат модели (общие для своего выстрела и для запроса хосту).
func _local_fx(d: Dictionary, from: Vector3, dir: Vector3) -> void:
	var sfx := get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play(str(d["sound"]), from, 1.0)
	_flash.global_position = from + dir * 0.15
	_flash.light_energy = 3.0
	_flash.visible = true
	_flash_t = 0.05
	# каждая вспышка чуть другого размера; не randf() — не сдвигаем общую последовательность (разброс дроби)
	_flash_n += 1
	_flash_mesh.scale = Vector3.ONE * (0.75 + 0.5 * fposmod(_flash_n * 0.618034, 1.0))
	_view_kick = 1.0


func _tracer(from: Vector3, to: Vector3) -> void:
	var d := to - from
	var l := d.length()
	if l < 0.3:
		return
	var t := _tracers[_next_tracer]
	_tracer_age[_next_tracer] = 0.0
	_next_tracer = (_next_tracer + 1) % TRACERS
	var z := d / l
	var up := Vector3.UP if absf(z.y) < 0.99 else Vector3.RIGHT
	var b := Basis.looking_at(z, up)
	t.global_transform = Transform3D(b.scaled_local(Vector3(1, 1, l)), from + d * 0.5)
	t.visible = true


func _physics_process(delta: float) -> void:
	if _cool > 0.0:
		_cool -= delta


func _process(delta: float) -> void:
	var real := delta / maxf(Engine.time_scale, 0.01)
	for i in TRACERS:
		if _tracers[i].visible:
			_tracer_age[i] += real
			if _tracer_age[i] > TRACER_TIME:
				_tracers[i].visible = false
	if _flash.visible:
		_flash_t -= real
		if _flash_t <= 0.0:
			_flash.visible = false
			_flash.light_energy = 0.0
	if is_instance_valid(_view) and _view_kick > 0.0:
		_view_kick = maxf(_view_kick - real * 9.0, 0.0)
		var base := VIEW_OFFSET if _view_parent is Camera3D and not (_view_parent is XRCamera3D) else Vector3(0, -0.02, -0.05)
		_view.position = base + Vector3(0, 0.01, 0.05) * _view_kick
		_view.rotation.x = 0.12 * _view_kick


# --- Модели из примитивов (ствол вдоль -Z, узел "Muzzle" — дульный срез) ---

static func build_model(tool: int) -> Node3D:
	var root := Node3D.new()
	root.name = "WeaponModel"
	# материалы общие на все модели (модель в руках никто не красит и не подсвечивает) — создаются один раз
	if _mats.is_empty():
		_build_mats()
	var steel: StandardMaterial3D = _mats["steel"] # воронёная сталь
	var wood: StandardMaterial3D = _mats["wood"] # лакированный орех
	var green: StandardMaterial3D = _mats["green"] # оливковый полимер / краска
	var poly: StandardMaterial3D = _mats["poly"] # чёрный полимер рукоятей
	var len := 0.3
	match tool:
		Tools.PISTOL:
			len = 0.18
			_box(root, Vector3(0.03, 0.04, 0.18), Vector3(0, 0, -0.09), steel)
			_box(root, Vector3(0.028, 0.1, 0.04), Vector3(0, -0.06, -0.01), poly, 0.25)
		Tools.AK47:
			len = 0.62
			_box(root, Vector3(0.04, 0.06, 0.3), Vector3(0, 0, -0.15), steel) # ствольная коробка
			_cyl(root, 0.011, 0.32, Vector3(0, 0.012, -0.46), steel) # ствол
			_cyl(root, 0.008, 0.2, Vector3(0, 0.035, -0.38), steel) # газовая трубка
			_box(root, Vector3(0.036, 0.04, 0.17), Vector3(0, 0.005, -0.37), wood) # цевьё
			_box(root, Vector3(0.034, 0.07, 0.24), Vector3(0, -0.02, 0.12), wood, -0.12) # приклад
			_box(root, Vector3(0.03, 0.09, 0.04), Vector3(0, -0.07, 0.0), wood, 0.3) # рукоять
			_box(root, Vector3(0.03, 0.17, 0.055), Vector3(0, -0.1, -0.16), steel, -0.35) # изогнутый магазин
		Tools.SHOTGUN:
			len = 0.6
			_box(root, Vector3(0.045, 0.06, 0.22), Vector3(0, 0, -0.11), steel)
			_cyl(root, 0.016, 0.4, Vector3(0, 0.012, -0.4), steel)
			_cyl(root, 0.014, 0.3, Vector3(0, -0.02, -0.36), steel)
			_box(root, Vector3(0.045, 0.045, 0.14), Vector3(0, -0.02, -0.34), wood) # цевьё-помпа
			_box(root, Vector3(0.036, 0.07, 0.24), Vector3(0, -0.025, 0.12), wood, -0.15)
		Tools.SNIPER:
			len = 0.85
			_box(root, Vector3(0.04, 0.055, 0.34), Vector3(0, 0, -0.17), green)
			_cyl(root, 0.012, 0.52, Vector3(0, 0.01, -0.59), steel)
			_cyl(root, 0.022, 0.24, Vector3(0, 0.06, -0.16), steel) # прицел
			_box(root, Vector3(0.036, 0.08, 0.28), Vector3(0, -0.02, 0.14), green, -0.1)
			_box(root, Vector3(0.03, 0.09, 0.04), Vector3(0, -0.07, -0.02), poly, 0.3)
		Tools.BAZOOKA:
			len = 0.55
			_cyl(root, 0.05, 0.95, Vector3(0, 0.03, -0.08), green) # труба (выступает назад, как на плече)
			_cyl(root, 0.058, 0.06, Vector3(0, 0.03, -0.53), steel)
			_box(root, Vector3(0.03, 0.1, 0.04), Vector3(0, -0.06, -0.1), poly, 0.2)
			_box(root, Vector3(0.02, 0.07, 0.07), Vector3(0.06, 0.07, -0.2), steel) # прицел
		Tools.GRENADE:
			len = 0.4
			_cyl(root, 0.035, 0.26, Vector3(0, 0.01, -0.27), steel)
			_cyl(root, 0.05, 0.1, Vector3(0, 0.0, -0.1), steel) # барабан
			_box(root, Vector3(0.036, 0.06, 0.2), Vector3(0, -0.02, 0.08), wood, -0.12)
			_box(root, Vector3(0.03, 0.09, 0.04), Vector3(0, -0.07, -0.03), poly, 0.3)
	var m := Node3D.new()
	m.name = "Muzzle"
	m.position = Vector3(0, 0.012, -len)
	root.add_child(m)
	return root


## Общие материалы моделей оружия: текстуры (шум, normal map) — из Materials, поля правим под оружие.
## Свой кэш, а не Materials.shared_material: поля меняются после создания.
static var _mats := {}


static func _build_mats() -> void:
	# воронёная сталь: тёмная, металл, шлифовка из текстуры METAL (шероховатость ~0.18..0.42)
	var steel := Materials.material(Materials.METAL, Color(0.15, 0.155, 0.17))
	steel.roughness = 0.7
	# орех под лаком: волокна WOOD + гладкий блик сверху
	var wood := Materials.material(Materials.WOOD, Color(0.5, 0.28, 0.12))
	wood.roughness = 0.55
	wood.clearcoat_enabled = true
	wood.clearcoat = 0.5
	wood.clearcoat_roughness = 0.25
	# оливковый полимер (ложа снайперки, труба базуки): матовый пластик
	var green := Materials.material(Materials.PLASTIC, Color(0.24, 0.3, 0.17))
	green.roughness = 0.68
	# чёрный полимер рукоятей: чуть шершавый
	var poly := Materials.material(Materials.PLASTIC, Color(0.07, 0.07, 0.08))
	poly.roughness = 0.75
	_mats = {"steel": steel, "wood": wood, "green": green, "poly": poly}


static func _box(root: Node3D, size: Vector3, pos: Vector3, mat: Material, tilt := 0.0) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	mi.rotation.x = tilt
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)


## Цилиндр вдоль Z (ствол).
static func _cyl(root: Node3D, radius: float, length: float, pos: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var cm := CylinderMesh.new()
	cm.top_radius = radius
	cm.bottom_radius = radius
	cm.height = length
	cm.radial_segments = 10
	cm.rings = 1
	mi.mesh = cm
	mi.material_override = mat
	mi.position = pos
	mi.rotation.x = PI / 2.0
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)


## Снаряд: ракета (летит прямо, взрывается от касания) или граната (летит по дуге, отскакивает, взрыв по таймеру).
class Projectile extends RigidBody3D:
	const ROCKET_SPEED := 38.0
	const GRENADE_SPEED := 17.0

	var kind := "rocket"
	var dir := Vector3.FORWARD
	var shooter_exclude: Array[RID] = []
	## Как у бомбы: соседний взрыв пишет сюда задержку волны — снаряд детонирует
	var fuse := INF:
		set(v):
			if v < INF:
				_boom.call_deferred()
	var _life := 0.0
	var _trail := 0.0
	var _done := false

	## Общие ресурсы снарядов и вспышек (снаряды не "Mesh" — их никто не красит/не подсвечивает)
	static var _rocket_mat: StandardMaterial3D
	static var _grenade_mat: StandardMaterial3D
	static var _flash_mat: StandardMaterial3D
	static var _flash_quad: QuadMesh

	## Билборд-вспышка: радиальный градиент (белое ядро -> оранжевый -> прозрачный), аддитивно, без
	## освещения. Один меш/материал на все вспышки выстрелов и на «факел» ракеты.
	static func flash_quad() -> QuadMesh:
		if _flash_quad == null:
			var g := Gradient.new()
			g.offsets = PackedFloat32Array([0.0, 0.18, 0.5, 1.0])
			g.colors = PackedColorArray([Color(1.0, 0.97, 0.85, 1.0), Color(1.0, 0.82, 0.45, 0.95),
					Color(1.0, 0.45, 0.12, 0.45), Color(1.0, 0.25, 0.05, 0.0)])
			var tex := GradientTexture2D.new()
			tex.gradient = g
			tex.width = 32
			tex.height = 32
			tex.fill = GradientTexture2D.FILL_RADIAL
			tex.fill_from = Vector2(0.5, 0.5)
			tex.fill_to = Vector2(1.0, 0.5)
			_flash_mat = StandardMaterial3D.new()
			_flash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			_flash_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_flash_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
			_flash_mat.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
			_flash_mat.billboard_keep_scale = true
			_flash_mat.disable_receive_shadows = true
			_flash_mat.albedo_texture = tex
			_flash_quad = QuadMesh.new()
			_flash_quad.size = Vector2(0.16, 0.16)
			_flash_quad.material = _flash_mat
		return _flash_quad

	static func _body_mats() -> void:
		if _rocket_mat != null:
			return
		_rocket_mat = Materials.material(Materials.PAINT, Color(0.25, 0.3, 0.2)) # оливковая краска
		_rocket_mat.metallic = 0.2
		_rocket_mat.roughness = 0.55
		_grenade_mat = Materials.material(Materials.PAINT, Color(0.2, 0.25, 0.15)) # крашеный чугун
		_grenade_mat.metallic = 0.4
		_grenade_mat.roughness = 0.7

	func _init() -> void:
		add_to_group("props") # «Очистить» убирает и летящие снаряды; meta "kind" нет — не сохраняются
		add_to_group("projectiles")

	func _ready() -> void:
		var rocket := kind == "rocket"
		mass = 2.0 if rocket else 0.4
		gravity_scale = 0.03 if rocket else 1.0
		continuous_cd = true
		contact_monitor = true
		max_contacts_reported = 2
		linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
		linear_damp = 0.0
		collision_layer = 1
		collision_mask = 1
		var cs := CollisionShape3D.new()
		var mi := MeshInstance3D.new()
		mi.layers = Materials.PROP_LAYERS
		_body_mats()
		if rocket:
			var cap := CapsuleShape3D.new()
			cap.radius = 0.045
			cap.height = 0.36
			cs.shape = cap
			cs.rotation.x = PI / 2.0
			var cm := CylinderMesh.new()
			cm.top_radius = 0.01
			cm.bottom_radius = 0.045
			cm.height = 0.36
			cm.radial_segments = 8
			mi.mesh = cm
			mi.rotation.x = -PI / 2.0 # острый конец вперёд (-Z)
			mi.material_override = _rocket_mat
			var glow := OmniLight3D.new()
			glow.light_color = Color(1.0, 0.6, 0.2)
			glow.omni_range = 4.0
			glow.light_energy = 2.0
			glow.position.z = 0.25
			add_child(glow)
			# видимый факел двигателя у хвоста — та же билборд-вспышка, крупнее
			var torch := MeshInstance3D.new()
			torch.mesh = flash_quad()
			torch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			torch.scale = Vector3.ONE * 1.4
			torch.position.z = 0.21
			add_child(torch)
		else:
			var sp := SphereShape3D.new()
			sp.radius = 0.045
			cs.shape = sp
			var sm := SphereMesh.new()
			sm.radius = 0.045
			sm.height = 0.09
			sm.radial_segments = 10
			sm.rings = 5
			mi.mesh = sm
			mi.material_override = _grenade_mat
			var pm := PhysicsMaterial.new()
			pm.bounce = 0.35
			pm.friction = 0.8
			physics_material_override = pm
		add_child(cs)
		add_child(mi)
		for rid in shooter_exclude:
			PhysicsServer3D.body_add_collision_exception(get_rid(), rid)
		linear_velocity = dir * (ROCKET_SPEED if rocket else GRENADE_SPEED)
		if not rocket:
			linear_velocity += Vector3.UP * 2.5
			angular_velocity = Vector3(randf_range(-8, 8), 0, randf_range(-8, 8))
		body_entered.connect(_on_hit)

	func _on_hit(_other: Node) -> void:
		if kind == "rocket":
			_boom()

	func _physics_process(delta: float) -> void:
		_life += delta
		if kind == "rocket":
			_trail -= delta
			if _trail <= 0.0:
				_trail = 0.03
				var fx := get_tree().get_first_node_in_group("fx")
				if fx:
					fx.burst("dust", global_position - dir * 0.25, -dir, 0.4, Color(0.8, 0.8, 0.8, 1.0))
			if _life > 6.0:
				_boom()
		elif _life > 2.2:
			_boom()

	## Совместимость с бомбой (цепная реакция, пуля по гранате).
	func explode() -> void:
		_boom()

	func _boom() -> void:
		if _done or not is_inside_tree():
			return
		_done = true
		var ex: Array[RID] = [get_rid()]
		if kind == "rocket":
			Bomb.detonate(self, global_position, ex, 4.5, 16.0)
		else:
			Bomb.detonate(self, global_position, ex, 3.5, 12.0)
		remove_from_group("props")
		queue_free()

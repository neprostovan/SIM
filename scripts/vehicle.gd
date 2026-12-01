extends VehicleBody3D
## Машина из мастерской (builder.gd): одно тело, детали — формы и меши, колёса — VehicleWheel3D.
##   Vehicle.create(parent, xform, blueprint) — собрать по чертежу (vehicle_parts.gd).
## Управление (drive от игрока, сидящего на ядре): W/S — газ/назад, A/D — руль, Shift — ускорители,
## S на ходу — тормоз. Сильный удар отрывает детали у точки удара (обломки), оторванное от ядра — тоже.
## В "props" как конструкция "vehicle": чертёж в meta "blueprint" (сохранение, отмена, сеть).
## Предметы песочницы из чертежа ("item:…") ставит и приваривает builder.gd; их список — meta "items".

const Parts := preload("res://scripts/vehicle_parts.gd")
const Materials := preload("res://scripts/materials.gd")
const Missions := preload("res://scripts/missions.gd")

const ACCEL := 7.0 ## м/с² на ровном при полном газе
const TOP_SPEED := 22.0 ## м/с — выше газ не добавляет
const STEER := 0.5 ## рад
const THRUST := 9.0 ## «g-доли»: сила ускорителя = THRUST × 9.8 × 5 кг
const WING_LIFT := 0.22 ## Н на (м/с)² вдоль вперёд
const WING_DRAG := 0.8 ## сопротивление поперёк плоскости крыла
const BREAK_DV := 8.0 ## м/с — потеря скорости за кадр (удар), отрывающая деталь
const DEBRIS_TIME := 15.0
## Знак «вперёд» VehicleBody3D: колёса катят его вдоль +Z, а у нас нос — -Z.
const FWD := -1.0

var blueprint: Array = []
var occupied := false
var controls := Vector3.ZERO ## x — руль (-1 лево … 1 право), y — газ (-1 … 1), z — ускорители 0/1
var _wheels: Array[VehicleWheel3D] = []
var _thrusters: Array = [] ## [индекс детали, узел визуала, пламя]
var _wings: Array = [] ## [индекс, позиция в осях машины]
var _nodes := {} ## индекс детали -> [визуал, форма или колесо, свет?]
var _core := -1
var _break_cd := 0.0
var max_hit := 0.0 ## сильнейший удар (м/с) — для тестов
var _prev_v := Vector3.ZERO
var _odo := 0.0 ## м пробега с водителем, ещё не отправленные в задания
var _air := 0.0 ## с — все колёса в воздухе
var _alt_sent := 0.0

static var _flame_mat: StandardMaterial3D
static var _flame_mesh: CylinderMesh


static func create(parent: Node, xform: Transform3D, bp: Array) -> VehicleBody3D:
	var v: VehicleBody3D = load("res://scripts/vehicle.gd").new()
	v.build(bp)
	v.transform = xform
	parent.add_child(v)
	return v


func build(bp: Array) -> void:
	add_to_group("props")
	set_meta("contraption", "vehicle")
	blueprint = bp.duplicate(true)
	# предметы на машине (радио, шарики…) — отдельные тела, приваренные при сборке (builder.gd):
	# в чертёж машины для сохранения не входят, иначе после загрузки удвоились бы
	var own: Array = []
	for d in blueprint:
		if not Parts.is_item(str(d["p"])):
			own.append(d)
	set_meta("blueprint", own)
	continuous_cd = true
	physics_material_override = Materials.physics(Materials.METAL)
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	var keep := Parts.connected(blueprint)
	for i in blueprint.size():
		if keep.has(i) and not Parts.is_item(str(blueprint[i]["p"])):
			_add_part(i)
	_recompute()


func _add_part(i: int) -> void:
	var d: Dictionary = blueprint[i]
	var part := str(d["p"])
	var pos := Vector3(Parts.cell_of(d)) * Parts.CELL
	var b := Parts.basis_of(part, int(d.get("d", 2)), int(d.get("r", 0)))
	var vis := Parts.make_visual(part)
	var entry: Array = [vis, null, null]
	if part == "wheel" or part == "steer_wheel":
		var w := VehicleWheel3D.new()
		w.position = pos
		w.wheel_radius = Parts.WHEEL_R
		w.wheel_rest_length = 0.1
		w.suspension_travel = 0.15
		w.suspension_stiffness = 45.0
		w.suspension_max_force = 20000.0
		w.damping_compression = 2.5
		w.damping_relaxation = 3.5
		w.wheel_friction_slip = 2.5
		w.wheel_roll_influence = 0.3
		w.use_as_traction = true
		w.use_as_steering = part == "steer_wheel"
		w.set_meta("part", i)
		vis.basis = b # шина вдоль оси X машины; колесо само крутит детей (руль и качение)
		w.add_child(vis)
		add_child(w)
		_wheels.append(w)
		entry[1] = w
	else:
		vis.transform = Transform3D(b, pos)
		add_child(vis)
		var sh := Parts.shape(part)
		if sh:
			var cs := CollisionShape3D.new()
			cs.shape = sh
			cs.transform = Transform3D(b, pos)
			add_child(cs)
			entry[1] = cs
		match part:
			"core":
				_core = i
			"thruster":
				var fl := _flame()
				fl.position = Vector3(0, 0.42, 0)
				vis.add_child(fl)
				_thrusters.append([i, vis, fl])
			"wing":
				_wings.append([i, pos])
			"lamp":
				if not OS.has_feature("mobile") or _lamp_count() < 2:
					var l := SpotLight3D.new()
					l.spot_range = 16.0
					l.spot_angle = 35.0
					l.light_energy = 3.0
					l.light_color = Color(1.0, 0.95, 0.8)
					l.shadow_enabled = false
					# прожектор светит вдоль своей -Z; деталь смотрит наружу +Y
					l.basis = Basis(Vector3.RIGHT, -PI * 0.5)
					l.position = Vector3(0, 0.08, 0)
					vis.add_child(l)
					entry[2] = l
	_nodes[i] = entry


func _lamp_count() -> int:
	var n := 0
	for e in _nodes.values():
		if e[2] != null:
			n += 1
	return n


## Масса, центр масс и сила моторов — по оставшимся деталям.
func _recompute() -> void:
	var m := 0.0
	var com := Vector3.ZERO
	for i in _nodes:
		var d: Dictionary = blueprint[i]
		var pm := float(Parts.INFO[str(d["p"])]["mass"])
		m += pm
		com += Vector3(Parts.cell_of(d)) * Parts.CELL * pm
	mass = maxf(m, 1.0)
	center_of_mass = com / mass + Vector3.DOWN * 0.15 # чуть ниже — меньше кувыркается


func _flame() -> MeshInstance3D:
	if _flame_mat == null:
		_flame_mat = StandardMaterial3D.new()
		_flame_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_flame_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_flame_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_flame_mat.albedo_color = Color(1.0, 0.55, 0.15, 0.85)
		_flame_mesh = CylinderMesh.new()
		_flame_mesh.top_radius = 0.02
		_flame_mesh.bottom_radius = 0.12
		_flame_mesh.height = 0.5
	var f := MeshInstance3D.new()
	f.mesh = _flame_mesh
	f.material_override = _flame_mat
	f.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	f.basis = Basis(Vector3.RIGHT, PI) # широкая часть у сопла
	f.position = Vector3(0, 0.45, 0)
	f.visible = false
	return f


## Ввод игрока: steer -1..1 (вправо +), throttle -1..1, boost — ускорители.
func drive(steer: float, throttle: float, boost: bool) -> void:
	controls = Vector3(clampf(steer, -1, 1), clampf(throttle, -1, 1), 1.0 if boost else 0.0)


## Задания: пробег, прыжки (все колёса в воздухе), высота над полом.
func _stunts(delta: float) -> void:
	if not occupied:
		_air = 0.0
		return
	_odo += Vector2(linear_velocity.x, linear_velocity.z).length() * delta
	if _odo >= 10.0:
		Missions.report(get_tree(), "drive_m", _odo)
		_odo = 0.0
	var touching := false
	for w in _wheels:
		if is_instance_valid(w) and w.is_in_contact():
			touching = true
			break
	if not _wheels.is_empty() and not touching:
		_air += delta
	elif _air > 0.0:
		if _air >= 0.6:
			Missions.report(get_tree(), "air_time", _air)
			var main = get_tree().current_scene
			if main and main.has_signal("status_changed"):
				main.status_changed.emit("Прыжок: %.1f с в воздухе!" % _air)
		_air = 0.0
	if global_position.y > _alt_sent + 1.0:
		_alt_sent = floorf(global_position.y)
		Missions.report(get_tree(), "car_altitude", global_position.y)


func _physics_process(delta: float) -> void:
	_break_cd -= delta
	# удар: резкая потеря скорости (у Jolt импульсы контактов неточные). Рвём деталь с той стороны,
	# куда машина летела: самую дальнюю вдоль прежней скорости — ею и ударились.
	var dv := linear_velocity - _prev_v
	max_hit = maxf(max_hit, dv.length())
	if dv.length() > BREAK_DV and _break_cd <= 0.0 and _prev_v.length() > 1.0:
		_break_cd = 0.2
		var dir := global_basis.inverse() * _prev_v.normalized()
		var best := -INF
		var at := Vector3.ZERO
		for i in _nodes:
			var lp := Vector3(Parts.cell_of(blueprint[i])) * Parts.CELL
			if i != _core and lp.dot(dir) > best:
				best = lp.dot(dir)
				at = lp
		if best > -INF:
			_break_near(global_transform * at)
			if dv.length() > BREAK_DV * 2.0: # очень сильный удар — ещё одна
				_break_near(global_transform * at)
	_prev_v = linear_velocity
	_stunts(delta)
	var steer := controls.x if occupied else 0.0
	var throttle := controls.y if occupied else 0.0
	var fwd := -global_basis.z
	var speed := linear_velocity.dot(fwd)
	var n_drive := maxi(_wheels.size(), 1)
	var force := mass * ACCEL / n_drive
	for w in _wheels:
		if not is_instance_valid(w):
			continue
		var braking := (throttle < -0.1 and speed > 1.0) or (throttle > 0.1 and speed < -1.0)
		if braking:
			w.engine_force = 0.0
			w.brake = mass * 0.12 / n_drive
		else:
			var lim := 1.0 if absf(speed) < TOP_SPEED else 0.0
			w.engine_force = throttle * force * lim * FWD
			w.brake = 0.0 if absf(throttle) > 0.1 or not occupied else mass * 0.004 / n_drive
		if w.use_as_steering:
			var front := w.position.z < center_of_mass.z
			# на скорости руль меньше — не опрокидываемся
			var k := STEER / (1.0 + absf(speed) * 0.08)
			w.steering = move_toward(w.steering, -steer * k * (1.0 if front else -1.0), delta * 3.0)
	var boost := controls.z > 0.5 and occupied
	for t in _thrusters:
		var fl: MeshInstance3D = t[2]
		if not is_instance_valid(fl):
			continue
		fl.visible = boost
		if boost:
			var vis: Node3D = t[1]
			var dir := vis.global_basis.y.normalized() # сопло наружу — толкает внутрь
			apply_force(-dir * THRUST * 9.8 * 5.0, vis.global_position - global_position)
			fl.scale = Vector3.ONE * randf_range(0.85, 1.15)
	for wg in _wings:
		var p: Vector3 = global_basis * (wg[1] as Vector3)
		var v := linear_velocity + angular_velocity.cross(p)
		var n := global_basis.y
		var vn := v.dot(n)
		var vf := v.dot(fwd)
		var f := -n * vn * absf(vn) * WING_DRAG + n * vf * absf(vf) * WING_LIFT
		apply_force(f.limit_length(mass * 30.0), p)


## Отрывает деталь ближе всего к точке удара (кроме ядра) и всё, что без неё не держится.
func _break_near(world_pt: Vector3) -> void:
	var lp := global_transform.affine_inverse() * world_pt
	var best := -1
	var best_d := INF
	for i in _nodes:
		if i == _core:
			continue
		var d := (Vector3(Parts.cell_of(blueprint[i])) * Parts.CELL).distance_to(lp)
		if d < best_d:
			best_d = d
			best = i
	if best < 0 or best_d > Parts.CELL * 1.6:
		return
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("metal", world_pt, 1.0, 1.0)
	_detach(best)
	# то, что держалось через оторванную деталь
	var alive: Array = []
	for i in blueprint.size():
		alive.append(blueprint[i] if _nodes.has(i) else {"p": "_gone", "c": [9999, 9999, i]})
	var keep := Parts.connected(alive)
	for i in _nodes.keys():
		if not keep.has(i):
			_detach(i)
	_recompute()
	var left: Array = []
	for i in blueprint.size():
		if _nodes.has(i):
			left.append(blueprint[i])
	set_meta("blueprint", left) # сохранение и отмена — уже без оторванного


## Деталь -> отдельный обломок с той же скоростью; удаляется через DEBRIS_TIME.
func _detach(i: int) -> void:
	var e: Array = _nodes[i]
	_nodes.erase(i)
	Missions.report(get_tree(), "car_parts_lost", 1)
	var part := str(blueprint[i]["p"])
	var vis: Node3D = e[0]
	var xf := vis.global_transform
	for n in [e[1], e[0]]:
		if n is Node and is_instance_valid(n):
			if n is VehicleWheel3D:
				_wheels.erase(n)
			(n as Node).queue_free()
	for t in _thrusters.duplicate():
		if t[0] == i:
			_thrusters.erase(t)
	for wg in _wings.duplicate():
		if wg[0] == i:
			_wings.erase(wg)
	var parent := get_parent()
	if parent == null:
		return
	var deb := RigidBody3D.new()
	deb.mass = float(Parts.INFO[part]["mass"])
	var v2 := Parts.make_visual(part)
	deb.add_child(v2)
	var cs := CollisionShape3D.new()
	var sh := Parts.shape(part)
	if sh == null: # колесо
		var cy := CylinderShape3D.new()
		cy.radius = Parts.WHEEL_R
		cy.height = Parts.WHEEL_W
		sh = cy
	cs.shape = sh
	deb.add_child(cs)
	deb.add_to_group("props") # без "kind" — обломок: вытесняется первым, не сохраняется
	parent.add_child(deb)
	deb.global_transform = xf
	deb.linear_velocity = linear_velocity + (xf.origin - global_position).normalized() * 2.0
	deb.angular_velocity = Vector3(randf_range(-4, 4), randf_range(-4, 4), randf_range(-4, 4))
	# связь с методом самого обломка: если его раньше убрали («Очистить»), Godot сам её снимет
	get_tree().create_timer(DEBRIS_TIME).timeout.connect(deb.queue_free)


# --- Для игрока (desktop_player.sit / _ride) ---

func rider_point() -> Vector3:
	var c := Vector3.ZERO
	if _core >= 0:
		c = Vector3(Parts.cell_of(blueprint[_core])) * Parts.CELL
	return global_transform * (c + Vector3(0, Parts.CELL * 0.5 + 0.05, 0))


func toggle() -> String:
	var p = get_tree().get_first_node_in_group("player")
	if p == null or not p.has_method("sit"):
		return "Сесть можно только в режиме ПК/телефона"
	return p.sit(self)

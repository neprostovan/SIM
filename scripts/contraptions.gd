extends RefCounted
## Составные штуки песочницы: манекен, машинка, воздушный шар, качели.
## Все тела — в группе "props" (их убирает «Очистить»), у каждого тела меш-ребёнок "Mesh".
## Джоинты живут детьми одного из своих тел, поэтому удаляются вместе с ним.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const DUMMY_COLOR := Color(0.96, 0.78, 0.12) # жёлтый краш-тест-манекен
const DUMMY_DARK := Color(0.15, 0.15, 0.17)
const DUMMY_HEAD := Color(0.86, 0.66, 0.42) # голова — светлое дерево (как у шарнирного манекена)

## Повороты кадра джоинта (локально, относительно basis всей конструкции):
## у ConeTwist ось кручения — X кадра, у Hinge ось вращения — Z кадра.
const TWIST_UP := Basis(Vector3(0, 0, 1), PI * 0.5) # X кадра -> вверх
const HINGE_SIDE := Basis(Vector3(0, 1, 0), PI * 0.5) # Z кадра -> вправо (+X)


# --- Манекен ---

## Масса манекена: человек 70 кг × DENSITY_SCALE 0.3 (materials.gd) = 21 кг.
## Доли по антропометрии: голова 8%, торс 50% (таз 19% + грудь 31%), рука 5% (плечо 2.9% + предплечье
## с кистью 2.1%), нога 16% (бедро 10.5% + голень со стопой 5.5%).
const DUMMY_MASS := 21.0
## «Мышечный тонус»: angular_damp частей (REPLACE) и трение локтей/коленей (мотор с нулевой
## скоростью и малым моментом: гасит болтание, но под весом сустав всё равно сгибается).
const DUMMY_TORSO_DAMP := 1.2
const DUMMY_LIMB_DAMP := 2.0
const JOINT_FRICTION_IMPULSE := 0.012 # Н·м·с за шаг (Jolt: ≈0.7 Н·м при 60 Гц)


## Манекен ~1.6 м и 21 кг. pos — точка на земле под стопами, «лицо» смотрит в -Z basis.
## Возвращает части; первая — таз (главное тело).
static func ragdoll(parent: Node, pos: Vector3, basis: Basis) -> Array[RigidBody3D]:
	var root := Transform3D(basis, pos)
	var parts: Array[RigidBody3D] = []
	var m := DUMMY_MASS

	var pelvis := _dummy_part(parent, root, Vector3(0, 0.98, 0), _box(Vector3(0.32, 0.16, 0.18)), m * 0.19, DUMMY_COLOR)
	var chest := _dummy_part(parent, root, Vector3(0, 1.25, 0), _box(Vector3(0.36, 0.34, 0.2)), m * 0.31, DUMMY_COLOR)
	var head := _dummy_part(parent, root, Vector3(0, 1.53, 0), _sphere(0.1), m * 0.08, DUMMY_HEAD, true)
	parts.append_array([pelvis, chest, head])

	# поясница: небольшой изгиб/кручение; шея: конус 40°, поворот головы ±40°
	_cone(chest, pelvis, root, Vector3(0, 1.07, 0), 20.0, 15.0)
	_cone(head, chest, root, Vector3(0, 1.43, 0), 40.0, 40.0)

	for side: float in [-1.0, 1.0]:
		var upper := _dummy_part(parent, root, Vector3(side * 0.24, 1.24, 0), _capsule(0.05, 0.3), m * 0.029, DUMMY_COLOR)
		# предплечье с кистью: 0.72..1.08 — кончики пальцев на середине бедра
		var fore := _dummy_part(parent, root, Vector3(side * 0.24, 0.90, 0), _capsule(0.045, 0.36), m * 0.021, DUMMY_DARK)
		var thigh := _dummy_part(parent, root, Vector3(side * 0.09, 0.68, 0), _capsule(0.07, 0.44), m * 0.105, DUMMY_COLOR)
		var shin := _dummy_part(parent, root, Vector3(side * 0.09, 0.23, 0), _capsule(0.055, 0.42), m * 0.055, DUMMY_DARK)
		parts.append_array([upper, fore, thigh, shin])
		# деревянные шарниры (только визуал, без коллизии): плечо и локоть — на плече, колено — на бедре
		var joint_mat := _deco_mat("dummy_joint")
		_add_deco(upper, Meshes.sphere(0.056, 12, 6), Vector3(0, 0.16, 0), joint_mat, Materials.RANGE_SMALL)
		_add_deco(upper, Meshes.sphere(0.05, 12, 6), Vector3(0, -0.16, 0), joint_mat, Materials.RANGE_SMALL)
		_add_deco(thigh, Meshes.sphere(0.064, 12, 6), Vector3(0, -0.23, 0), joint_mat, Materials.RANGE_SMALL)

		# плечо: конус 90°, кручение ±30°
		_cone(upper, chest, root, Vector3(side * 0.24, 1.40, 0), 90.0, 30.0)
		# бедро: конус 60° с центром, наклонённым на 30° вперёд: сгибание до 90°,
		# разгибание назад 30°, отведение в сторону ~55°; кручение ±20°
		_cone(thigh, pelvis, root, Vector3(side * 0.09, 0.91, 0), 60.0, 20.0, 30.0)
		# Угол Hinge в Godot = -(поворот node_b относительно node_a вокруг +Z кадра).
		# Локоть: предплечье сгибается только вперёд (-Z) -> угол 0..-140°.
		_hinge(upper, fore, root, Vector3(side * 0.24, 1.08, 0), deg_to_rad(-140.0), 0.0)
		# Колено: голень сгибается только назад (+Z) -> угол 0..140°.
		_hinge(thigh, shin, root, Vector3(side * 0.09, 0.45, 0), 0.0, deg_to_rad(140.0))

	var skin := _dummy_physics()
	for p in parts:
		p.physics_material_override = skin
		p.angular_damp = DUMMY_TORSO_DAMP if p == pelvis or p == chest else DUMMY_LIMB_DAMP
		p.set_meta("contraption_part", true)
	_mark_main(pelvis, "ragdoll", root, pelvis.global_transform)
	pelvis.remove_meta("contraption_part")
	pelvis.set_meta("contraption_parts", parts.duplicate()) # для сохранения позы (ragdoll_pose)
	return parts


## Число собственных суставов манекена: поясница, шея + на сторону плечо, бедро, локоть, колено.
const DUMMY_JOINTS := 10


## Поза манекена для сохранения/отмены: глобальные transform частей в порядке ragdoll().
## Пусто — поза не восстановима (часть удалена или суставы сняты «Снять связи»): тогда манекен
## пересоздаётся прямым по тазу. Без позы сидящий/скрюченный манекен вставал бы ногами в пол.
static func ragdoll_pose(pelvis: Node) -> Array:
	var parts: Array = pelvis.get_meta("contraption_parts", [])
	var out: Array = []
	var joints := 0
	for p: Variant in parts:
		if not is_instance_valid(p) or (p as Node).is_queued_for_deletion() or not (p as Node).is_in_group("props"):
			return []
		var body := p as RigidBody3D
		out.append(body.global_transform)
		for c in body.get_children():
			var j := c as Joint3D
			if j != null and not j.is_queued_for_deletion() and j.get_node_or_null(j.node_a) != null and j.get_node_or_null(j.node_b) != null:
				joints += 1
	return out if joints == DUMMY_JOINTS else []


## Ставит части свежего манекена в сохранённую позу. Суставы уже настроены по исходной позе
## (кадры джоинтов локальны к телам), а сохранённая поза им удовлетворяет — рывка нет.
static func apply_ragdoll_pose(parts: Array, pose: Array) -> void:
	if pose.size() != parts.size():
		return
	for i in parts.size():
		var b := parts[i] as RigidBody3D
		if b != null and pose[i] is Transform3D:
			b.global_transform = pose[i]


# --- Машинка ---

const CAR_MASS := 8.0
const CAR_MAX_SPEED := 1.2 # м/с: выше — двигатель не тянет
const CAR_ENGINE := 5.0 # Н на каждое ведущее колесо на месте; линейно падает до 0 к CAR_MAX_SPEED
const CAR_ROLL_RESIST := 0.015 # коэффициент сопротивления качению резины по полу
## Подвеска (у VehicleBody3D сила пружины и демпфера умножается на массу шасси):
## частота sqrt(4·k) ≈ 2.5 Гц, статическая просадка g / 4k ≈ 4 см из 10 см хода;
## демпфирование ζ = c / sqrt(k): сжатие ≈ 0.3, отбой ≈ 0.45 — одна-две затухающие раскачки.
const CAR_SPRING := 60.0
const CAR_DAMP_COMPRESSION := 2.3
const CAR_DAMP_RELAXATION := 3.5


## Игрушечная машинка ~1 м, сама катится вперёд (-Z basis). pos — точка на земле.
static func car(parent: Node, pos: Vector3, basis: Basis) -> VehicleBody3D:
	var body := VehicleBody3D.new()
	body.add_to_group("props")
	body.mass = CAR_MASS
	# крашеный корпус; линейный демпфинг — штатный 0.05: скорость ограничивает двигатель,
	# а в полёте/при падении машинка не «вязнет» в воздухе
	Materials.setup_body(body, Materials.PAINT)
	# центр масс низко (тяжёлое шасси и колёса) — на уровне осей: не опрокидывается на кочках
	body.center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	body.center_of_mass = Vector3(0, -0.1, 0)
	body.continuous_cd = true

	# свой материал (его красят tools/save_load), поверх краски — лак: блик clearcoat поверх
	# цветного «металлика»; цвет по-прежнему задаёт albedo_color
	var paint := Materials.material(Materials.PAINT, Color.from_hsv(randf(), 0.75, 0.95))
	paint.metallic = 0.45
	paint.roughness = 0.32
	paint.clearcoat_enabled = true
	paint.clearcoat = 0.8
	paint.clearcoat_roughness = 0.12
	_add_box(body, "Mesh", Vector3(0.44, 0.12, 0.9), Vector3.ZERO, paint)
	_add_box(body, "Cabin", Vector3(0.36, 0.14, 0.4), Vector3(0, 0.13, -0.08), paint)
	# стёкла — тёмный глянцевый пояс чуть больше кабины (только визуал, общий на все машинки)
	_add_deco(body, _car_glass_mesh(), Vector3(0, 0.143, -0.08), _deco_mat("car_glass"), Materials.RANGE_MEDIUM)
	# фары спереди (+Z шасси — ход машинки) и стоп-сигналы сзади
	_add_deco(body, _car_light_mesh(), Vector3(0, 0.02, 0.452), _deco_mat("car_head"), Materials.RANGE_SMALL)
	_add_deco(body, _car_light_mesh(), Vector3(0, 0.02, -0.452), _deco_mat("car_tail"), Materials.RANGE_SMALL)

	var tyre := _deco_mat("tyre")
	var hub := _deco_mat("hub")
	var cm := Meshes.cylinder(0.11, 0.11, 0.07, 12, 1) # один меш на все 4 колеса
	var hm := Meshes.cylinder(0.062, 0.062, 0.074, 12, 1) # колпак: чуть шире шины, торцы видны с обеих сторон
	for i in 4:
		var front := i < 2
		var side := -1.0 if i % 2 == 0 else 1.0
		var w := VehicleWheel3D.new()
		w.position = Vector3(side * 0.27, -0.02, 0.32 if front else -0.32)
		w.wheel_radius = 0.11
		w.wheel_rest_length = 0.12
		w.suspension_travel = 0.1
		w.suspension_stiffness = CAR_SPRING
		w.damping_compression = CAR_DAMP_COMPRESSION
		w.damping_relaxation = CAR_DAMP_RELAXATION
		w.wheel_friction_slip = 1.0 # резина по полу: сцепление ~1 g
		w.wheel_roll_influence = 0.1 # меньше крена в поворотах/на кочках
		w.use_as_traction = not front
		w.use_as_steering = false # руля нет
		if front:
			# сопротивление качению свободных колёс: brake — импульс за шаг физики
			w.brake = CAR_ROLL_RESIST * CAR_MASS * 9.8 * 0.5 / float(Engine.physics_ticks_per_second)
		# меш — ребёнок колеса: transform самого колеса движок перезаписывает каждый кадр
		var wm := MeshInstance3D.new()
		wm.layers = Materials.PROP_LAYERS
		wm.mesh = cm
		wm.material_override = tyre
		Materials.lod(wm, Materials.RANGE_MEDIUM)
		wm.rotation = Vector3(0, 0, PI * 0.5)
		# колпак — ребёнок меша шины (та же ось), тень не нужна: её отбрасывает шина
		var hmi := MeshInstance3D.new()
		hmi.layers = Materials.PROP_LAYERS
		hmi.mesh = hm
		hmi.material_override = hub
		Materials.lod(hmi, Materials.RANGE_SMALL, false)
		wm.add_child(hmi)
		w.add_child(wm)
		body.add_child(w)

	# VehicleBody3D едет в свой +Z, поэтому разворачиваем на 180°, чтобы ехать в -Z basis
	body.transform = Transform3D(basis, pos) * Transform3D(Basis(Vector3.UP, PI), Vector3(0, 0.3, 0))
	parent.add_child(body)
	# только после входа в дерево: колёса регистрируются в машине в ENTER_TREE
	body.engine_force = CAR_ENGINE
	_drive(body)
	_mark_main(body, "car", Transform3D(basis, pos), Transform3D(basis, pos) * Transform3D(Basis(Vector3.UP, PI), Vector3(0, 0.3, 0)))
	return body


## Ограничитель скорости: каждый шаг физики тяга = CAR_ENGINE·(1 − v / CAR_MAX_SPEED), v — скорость
## вдоль хода машинки (+Z шасси). Подписка на SceneTree.physics_frame живёт, пока машинка в дереве:
## снимается в tree_exiting (удаление, «Очистить», выход из игры — иначе лямбда держит скрипт и
## утекает при выходе) и ставится заново в tree_entered.
static func _drive(body: VehicleBody3D) -> void:
	var ref: WeakRef = weakref(body) # тело не захватываем напрямую: лямбда не должна его переживать
	var cb := func() -> void:
		var b := ref.get_ref() as VehicleBody3D
		if b == null or b.freeze or not b.is_inside_tree():
			return
		var v := b.linear_velocity.dot(b.global_basis.z)
		var f := CAR_ENGINE * clampf(1.0 - v / CAR_MAX_SPEED, 0.0, 1.0)
		if absf(f - b.engine_force) > 0.02:
			b.engine_force = f
	var tree_of: Array[SceneTree] = [null]
	var start := func() -> void:
		var b := ref.get_ref() as VehicleBody3D
		if b == null or not b.is_inside_tree():
			return
		tree_of[0] = b.get_tree()
		if not tree_of[0].physics_frame.is_connected(cb):
			tree_of[0].physics_frame.connect(cb)
	var stop := func() -> void:
		if tree_of[0] != null and tree_of[0].physics_frame.is_connected(cb):
			tree_of[0].physics_frame.disconnect(cb)
		tree_of[0] = null
	body.tree_entered.connect(start)
	body.tree_exiting.connect(stop)
	start.call()


# --- Воздушный шар ---

## Красный шар, медленно всплывает. pos — центр шара.
static func balloon(parent: Node, pos: Vector3) -> RigidBody3D:
	var body := RigidBody3D.new()
	body.add_to_group("props")
	body.mass = 0.05
	body.gravity_scale = -0.3
	Materials.setup_body(body, Materials.RUBBER) # латекс
	# REPLACE (setup_body): подъёмное ускорение 0.3 g / демпфинг 2.4 -> всплывает ~1.2 м/с,
	# как настоящий гелиевый шарик; вращение быстро гасит воздух
	body.linear_damp = 2.4
	body.angular_damp = 2.1

	var mat := Materials.material(Materials.RUBBER, Color(0.9, 0.08, 0.1))
	mat.roughness = 0.25 # надутый латекс блестит
	mat.rim_enabled = true # мягкий ореол по краю, как у тонкой плёнки
	mat.rim = 0.35
	mat.rim_tint = 0.6
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	var sm := SphereMesh.new() # вытянутый шар (height 0.6 != 2r): свой меш, но 16x8
	sm.radius = 0.25
	sm.height = 0.6
	sm.radial_segments = 16
	sm.rings = 8
	mi.mesh = sm
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	body.add_child(mi)
	var col := CollisionShape3D.new()
	var ss := SphereShape3D.new()
	ss.radius = 0.27
	col.shape = ss
	body.add_child(col)

	# ниточка — только визуал
	var thread := MeshInstance3D.new()
	thread.layers = Materials.PROP_LAYERS
	thread.mesh = Meshes.cylinder(0.004, 0.004, 0.6, 4, 1)
	thread.material_override = Materials.shared_material(Materials.PLASTIC, Color(0.95, 0.95, 0.95))
	Materials.lod(thread, Materials.RANGE_SMALL, false) # нитка: без тени
	thread.position = Vector3(0, -0.6, 0)
	body.add_child(thread)

	body.position = pos
	parent.add_child(body)
	_mark_main(body, "balloon", Transform3D(Basis(), pos), Transform3D(Basis(), pos))
	return body


## Супер-шарик: золотой, ~1.2 м, тянет вверх постоянной силой SUPER_LIFT (constant_force, а не
## gravity_scale) — эта сила через верёвку поднимает груз: ящик 4.9 кг (48 Н) с запасом.
## Воздух — линейный демпфинг: сам по себе всплывает ~4 м/с, с ящиком на верёвке — ~3–4 м/с.
const SUPER_LIFT := 80.0 # Н (ящик ~5 кг поднимает плавно)
const SUPER_MASS := 1.0 # кг: не слишком лёгкий — верёвка (импульсы по эффективной массе) и демпфинг устойчивы
const SUPER_DAMP := 22.0
static var _super_mesh: SphereMesh
static var _super_shape: SphereShape3D


static func super_balloon(parent: Node, pos: Vector3) -> RigidBody3D:
	var body := RigidBody3D.new()
	body.add_to_group("props")
	Materials.setup_body(body, Materials.RUBBER)
	body.mass = SUPER_MASS
	body.linear_damp = SUPER_DAMP # REPLACE (setup_body)
	body.angular_damp = 3.0
	body.can_sleep = false # в равновесии на привязи не засыпает: иначе после «Снять связи» висел бы в воздухе
	body.add_constant_central_force(Vector3.UP * SUPER_LIFT)

	if _super_mesh == null:
		_super_mesh = SphereMesh.new() # чуть вытянутый, 24x12
		_super_mesh.radius = 0.6
		_super_mesh.height = 1.4
		_super_mesh.radial_segments = 24
		_super_mesh.rings = 12
		_super_shape = SphereShape3D.new()
		_super_shape.radius = 0.62
	var mat := Materials.material(Materials.PAINT, Color(1.0, 0.76, 0.18)) # золотая фольга
	mat.metallic = 0.85
	mat.roughness = 0.22
	mat.clearcoat_enabled = true # плёнка поверх фольги: второй, более резкий блик
	mat.clearcoat = 0.6
	mat.clearcoat_roughness = 0.08
	mat.emission_enabled = true # лёгкое свечение — видно издалека
	mat.emission = Color(0.35, 0.22, 0.02)
	mat.emission_energy_multiplier = 0.6
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	mi.mesh = _super_mesh
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	body.add_child(mi)
	var col := CollisionShape3D.new()
	col.shape = _super_shape
	body.add_child(col)

	var thread := MeshInstance3D.new()
	thread.layers = Materials.PROP_LAYERS
	thread.mesh = Meshes.cylinder(0.006, 0.006, 1.0, 4, 1)
	thread.material_override = Materials.shared_material(Materials.PLASTIC, Color(0.95, 0.95, 0.95))
	Materials.lod(thread, Materials.RANGE_SMALL, false)
	thread.position = Vector3(0, -1.2, 0)
	body.add_child(thread)

	body.position = pos
	parent.add_child(body)
	_mark_main(body, "super_balloon", Transform3D(Basis(), pos), Transform3D(Basis(), pos))
	return body


# --- Качели ---

## Качели-балансир: доска 2.4 м вдоль X basis на шарнире, опора статическая.
## pos — точка на земле под осью. Возвращает [доска, опора].
static func seesaw(parent: Node, pos: Vector3, basis: Basis) -> Array:
	var root := Transform3D(basis, pos)

	var support := StaticBody3D.new()
	support.add_to_group("props")
	Materials.setup_body(support, Materials.METAL)
	var smat := Materials.material(Materials.METAL, Color(0.55, 0.57, 0.6))
	smat.roughness = 0.75 # шлифованная сталь: шероховатость текстуры 0.25..0.6 -> ~0.2..0.45
	_add_box(support, "Mesh", Vector3(0.15, 0.4, 0.5), Vector3.ZERO, smat)
	support.transform = root * Transform3D(Basis(), Vector3(0, 0.2, 0))
	parent.add_child(support)

	# доска 2.4 x 0.06 x 0.35 м, дерево -> ~9 кг
	var board := _part(parent, root, Vector3(0, 0.45, 0), _box(Vector3(2.4, 0.06, 0.35)), Materials.mass(Materials.WOOD, 2.4 * 0.06 * 0.35), Color(0.78, 0.56, 0.35), Materials.WOOD)
	# ручки на концах
	var hmat := _deco_mat("seesaw_grip") # ручки — красные резиновые накладки
	for x: float in [-0.95, 0.95]:
		_add_box(board, "Handle", Vector3(0.04, 0.2, 0.3), Vector3(x, 0.13, 0), hmat)

	var j := HingeJoint3D.new()
	j.set_flag(HingeJoint3D.FLAG_USE_LIMIT, true)
	j.set_param(HingeJoint3D.PARAM_LIMIT_LOWER, deg_to_rad(-25.0))
	j.set_param(HingeJoint3D.PARAM_LIMIT_UPPER, deg_to_rad(25.0))
	_joint(j, board, support, root * Transform3D(Basis(), Vector3(0, 0.45, 0)))
	# трение оси и воздух: пустые качели после толчка затухают за несколько качаний, а не вечно
	board.angular_damp = 0.4
	support.set_meta("contraption_part", true)
	_mark_main(board, "seesaw", root, root * Transform3D(Basis(), Vector3(0, 0.45, 0)))
	return [board, support]


# --- Вспомогательное ---

## Помечает главное тело конструкции для сохранения: имя, исходные аргументы создания
## и смещение главного тела относительно origin (origin.affine_inverse() * initial_global).
static func _mark_main(body: Node, cname: String, origin: Transform3D, initial_global: Transform3D) -> void:
	body.set_meta("contraption", cname)
	body.set_meta("contraption_origin", origin)
	body.set_meta("contraption_offset", origin.affine_inverse() * initial_global)

## Тело-часть: offset — локально относительно root.
## Материал по умолчанию — пластик (краш-тест-манекен); масса задаётся явно.
static func _part(parent: Node, root: Transform3D, offset: Vector3, ms: Array, mass: float, color: Color, mat_name := Materials.PLASTIC) -> RigidBody3D:
	var body := RigidBody3D.new()
	body.add_to_group("props")
	Materials.setup_body(body, mat_name)
	body.mass = mass
	var mat := Materials.material(mat_name, color)
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	mi.mesh = ms[0]
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	var col := CollisionShape3D.new()
	col.shape = ms[1]
	body.add_child(mi)
	body.add_child(col)
	body.transform = root * Transform3D(Basis(), offset)
	parent.add_child(body)
	return body


## Часть манекена: ткань (резина как основа, без металла, матовая) или дерево (голова).
## Материал "Mesh" остаётся своим — его подсвечивают tools/xr_player и красит save_load.
## Физматериал всё равно заменяет _dummy_physics(), масса задана явно — физика та же.
static func _dummy_part(parent: Node, root: Transform3D, offset: Vector3, ms: Array, mass: float, color: Color, wood := false) -> RigidBody3D:
	var b := _part(parent, root, offset, ms, mass, color, Materials.WOOD if wood else Materials.RUBBER)
	var m := (b.get_node("Mesh") as MeshInstance3D).material_override as StandardMaterial3D
	m.metallic = 0.0
	m.roughness = 0.6 if wood else 0.9 # дерево — лакированное, ткань — совсем матовая
	if wood:
		m.clearcoat_enabled = true
		m.clearcoat = 0.35
		m.clearcoat_roughness = 0.35
	return b


## Общие материалы декоративных деталей (их никто не перекрашивает и не подсвечивает: это не "Mesh").
## Свой кэш, а не Materials.shared_material: поля (лак, шероховатость) меняем после создания,
## а общий материал из Materials могут взять другие предметы с тем же тинтом.
static var _deco := {}


static func _deco_mat(key: String) -> StandardMaterial3D:
	if _deco.has(key):
		return _deco[key]
	var m: StandardMaterial3D
	match key:
		"tyre": # почти чёрная матовая резина
			m = Materials.material(Materials.RUBBER, Color(0.07, 0.07, 0.075))
			m.roughness = 0.92
		"hub": # хромированный колпак
			m = Materials.material(Materials.METAL, Color(0.82, 0.84, 0.88))
			m.roughness = 0.45
		"car_glass": # тонированное стекло: непрозрачное (дёшево), тёмное и гладкое
			m = Materials.material(Materials.PLASTIC, Color(0.05, 0.07, 0.09))
			m.metallic = 0.3
			m.roughness = 0.05
			m.metallic_specular = 0.8
		"car_head": # фары: без освещения — всегда светлые
			m = StandardMaterial3D.new()
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			m.albedo_color = Color(1.0, 0.96, 0.82)
		"car_tail":
			m = StandardMaterial3D.new()
			m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			m.albedo_color = Color(0.85, 0.06, 0.05)
		"dummy_joint": # шарниры манекена — тёмное лакированное дерево
			m = Materials.material(Materials.WOOD, Color(0.55, 0.36, 0.2))
			m.roughness = 0.55
		"seesaw_grip":
			m = Materials.material(Materials.RUBBER, Color(0.8, 0.16, 0.12))
			m.roughness = 0.8
	_deco[key] = m
	return m


## Декоративный меш без коллизии (ребёнок тела, общий материал, без тени).
static func _add_deco(body: Node3D, mesh: Mesh, offset: Vector3, mat: Material, lod_range: float) -> void:
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = mesh
	mi.material_override = mat
	Materials.lod(mi, lod_range, false)
	mi.position = offset
	body.add_child(mi)


static var _glass_mesh: BoxMesh
static var _light_mesh: BoxMesh


## Пояс стёкол: на 3 мм шире кабины с каждой стороны (без z-fighting), по высоте — верхняя часть кабины.
static func _car_glass_mesh() -> BoxMesh:
	if _glass_mesh == null:
		_glass_mesh = BoxMesh.new()
		_glass_mesh.size = Vector3(0.366, 0.075, 0.406)
	return _glass_mesh


## Полоса фар/стоп-сигналов на торце корпуса.
static func _car_light_mesh() -> BoxMesh:
	if _light_mesh == null:
		_light_mesh = BoxMesh.new()
		_light_mesh.size = Vector3(0.34, 0.03, 0.006)
	return _light_mesh


## Пары [меш, форма] кэшируются по размеру: у всех манекенов/качелей части одинаковые,
## их никто не меняет (материал у каждой части свой) — меньше аллокаций и форм в Jolt.
static var _ms_cache := {}


static func _box(size: Vector3) -> Array:
	var key := "b%s" % size
	if not _ms_cache.has(key):
		var m := BoxMesh.new()
		m.size = size
		var s := BoxShape3D.new()
		s.size = size
		_ms_cache[key] = [m, s]
	return _ms_cache[key]


static func _sphere(r: float) -> Array:
	var key := "s%s" % r
	if not _ms_cache.has(key):
		var m := Meshes.sphere(r, 16, 8)
		var s := SphereShape3D.new()
		s.radius = r
		_ms_cache[key] = [m, s]
	return _ms_cache[key]


## Вертикальная капсула; height — полная высота, включая полусферы.
static func _capsule(r: float, height: float) -> Array:
	var key := "c%s,%s" % [r, height]
	if not _ms_cache.has(key):
		var m := Meshes.capsule(r, height, 12, 3)
		var s := CapsuleShape3D.new()
		s.radius = r
		s.height = height
		_ms_cache[key] = [m, s]
	return _ms_cache[key]


## Меш + коллизия коробкой в локальных координатах тела.
static func _add_box(body: Node3D, mesh_name: String, size: Vector3, offset: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = mesh_name
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	mi.position = offset
	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = size
	col.shape = bs
	col.position = offset
	body.add_child(mi)
	body.add_child(col)


## Сустав-конус: ось кручения смотрит вверх (вдоль опущенной конечности/позвоночника).
## tilt_deg — центр конуса наклонён вперёд (поворот a вокруг +X basis): Joint3D берёт локальные
## кадры обоих тел из текущей позы, поэтому a на время настройки поворачиваем вокруг сустава,
## а потом возвращаем — в исходной позе сустав уже отклонён на tilt_deg от центра конуса.
static func _cone(a: RigidBody3D, b: RigidBody3D, root: Transform3D, at: Vector3, swing_deg: float, twist_deg: float, tilt_deg := 0.0) -> void:
	var j := ConeTwistJoint3D.new()
	j.set_param(ConeTwistJoint3D.PARAM_SWING_SPAN, deg_to_rad(swing_deg))
	j.set_param(ConeTwistJoint3D.PARAM_TWIST_SPAN, deg_to_rad(twist_deg))
	var xf := root * Transform3D(TWIST_UP, at)
	if is_zero_approx(tilt_deg):
		_joint(j, a, b, xf)
		return
	var keep := a.global_transform
	var pivot := xf.origin
	var r := Basis(root.basis.x.normalized(), deg_to_rad(tilt_deg))
	a.global_transform = Transform3D(r, pivot - r * pivot) * keep
	_joint(j, a, b, xf)
	a.global_transform = keep


## Шарнир с осью влево-вправо (локоть, колено). Пределы — в радианах.
## Мотор с нулевой скоростью и малым моментом — трение сустава («мышцы»), без пружинящих колебаний.
static func _hinge(a: RigidBody3D, b: RigidBody3D, root: Transform3D, at: Vector3, lower: float, upper: float) -> void:
	var j := HingeJoint3D.new()
	j.set_flag(HingeJoint3D.FLAG_USE_LIMIT, true)
	j.set_param(HingeJoint3D.PARAM_LIMIT_LOWER, lower)
	j.set_param(HingeJoint3D.PARAM_LIMIT_UPPER, upper)
	j.set_flag(HingeJoint3D.FLAG_ENABLE_MOTOR, true)
	j.set_param(HingeJoint3D.PARAM_MOTOR_TARGET_VELOCITY, 0.0)
	j.set_param(HingeJoint3D.PARAM_MOTOR_MAX_IMPULSE, JOINT_FRICTION_IMPULSE)
	_joint(j, a, b, root * Transform3D(HINGE_SIDE, at))


## Физматериал «кожи» манекена: винил цепкий и почти не пружинит (у пластика bounce 0.3 —
## манекен подпрыгивал и дребезжал на полу). Один на все манекены.
static var _skin: PhysicsMaterial


static func _dummy_physics() -> PhysicsMaterial:
	if _skin == null:
		_skin = PhysicsMaterial.new()
		_skin.friction = 0.8
		_skin.bounce = 0.0
		_skin.absorbent = true
	return _skin


## Вешает джоинт ребёнком тела a (уже в дереве) с глобальным кадром xf и связывает a и b.
## Пути задаём после входа в дерево — get_path_to требует общего дерева;
## global_transform — до node_a/node_b, по нему считаются опорные точки.
static func _joint(j: Joint3D, a: PhysicsBody3D, b: PhysicsBody3D, xf: Transform3D) -> void:
	a.add_child(j)
	j.global_transform = xf
	j.node_a = j.get_path_to(a)
	j.node_b = j.get_path_to(b)

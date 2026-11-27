extends RefCounted
## Ткань на SoftBody3D (Jolt): флаг на флагштоке и простыня, которую можно бросить на предметы.
##
##   const Cloth := preload("res://scripts/cloth.gd")
##   Cloth.flag(main, Vector3(12, 0, 1))      # StaticBody3D-флагшток + полотно (декор, не "props")
##   Cloth.sheet(props_root, pos)             # SoftBody3D 1×1 м, падает и облегает предметы
##
## Простыня — в группе "props" («Очистить», отмена создания, вытеснение по лимиту),
## meta "kind" не ставится: save_load/history их не сохраняют, инструменты и руки берут только
## RigidBody3D — ткань не хватается. Fan/вода/магнит/мишень фильтруют RigidBody3D — ткань не трогают.
##
## Ветер флага — силы по точкам (SoftBody3D.apply_force, есть в 4.7 и в Jolt): ровный поток вдоль
## полотна + бегущая поперечная волна (растёт к свободному краю) + порывы. Простыня — без скрипта
## в физике, кроме редкой проверки «упала за край».
## SoftBody3D держит вершины в мировых координатах (свой transform сбрасывает в единичный),
## поэтому global_position простыни всегда ~0 — уборку «за краем» делает сама простыня.

const Materials := preload("res://scripts/materials.gd")

const FLAG_SIZE := Vector2(1.2, 0.8)
## Квадов по длине × высоте. ПК: 12×8 (117 точек), мобильные (телефон, Quest/Pico — фича "mobile"): 9×6 (70).
## Бенч (ПК, x10, velocity_steps 15), полная / малая сетка: флаг ~0.10 / ~0.08 мс, простыня ~0.10 / ~0.07 мс
## шага физики (простыня не засыпает, флаг на ветру — тоже);
## на мобильном CPU в 4–5 раз медленнее — полная сетка упиралась бы в ~0.5 мс, отсюда меньшая.
const FLAG_SEGS := Vector2i(12, 8)
const FLAG_SEGS_MOBILE := Vector2i(9, 6)
const SHEET_SIZE := 1.0
const SHEET_SEGS := 10 # 10×10 квадов, 121 точка
const SHEET_SEGS_MOBILE := 8 # 81 точка
const POLE_HEIGHT := 3.0
const POLE_RADIUS := 0.03

static var _noise: NoiseTexture2D


## Флагшток с флагом. pos — точка на полу; полотно уходит вдоль локальной +X (ветер туда же).
## Корень — сам флагшток (StaticBody3D, полотно — его ребёнок «Cloth»), поэтому его можно
## положить в main.decor: в AR он скроется и отключит коллизию, как остальная площадка.
static func flag(parent: Node, pos: Vector3) -> Node3D:
	var pole := StaticBody3D.new()
	pole.name = "Flag"
	pole.position = pos # не в "props": часть площадки (main.decor), «Очистить»/лимит его не трогают
	var cs := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = POLE_RADIUS
	cyl.height = POLE_HEIGHT
	cs.shape = cyl
	cs.position.y = POLE_HEIGHT * 0.5
	pole.add_child(cs)
	var metal := Materials.shared_material(Materials.METAL, Color(0.78, 0.79, 0.82))
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	var cm := CylinderMesh.new()
	cm.top_radius = POLE_RADIUS
	cm.bottom_radius = POLE_RADIUS * 1.3
	cm.height = POLE_HEIGHT
	cm.radial_segments = 10
	cm.rings = 1
	mi.mesh = cm
	mi.material_override = metal
	mi.position.y = POLE_HEIGHT * 0.5
	pole.add_child(mi)
	var knob := MeshInstance3D.new()
	knob.layers = Materials.PROP_LAYERS
	var sm := SphereMesh.new()
	sm.radius = 0.05
	sm.height = 0.1
	sm.radial_segments = 10
	sm.rings = 5
	knob.mesh = sm
	knob.material_override = metal
	knob.position.y = POLE_HEIGHT + 0.03
	pole.add_child(knob)
	parent.add_child(pole)

	var cloth := FlagCloth.new()
	cloth.name = "Cloth"
	var pm := PlaneMesh.new()
	pm.orientation = PlaneMesh.FACE_Z # полотно в плоскости XY корня, нормаль +Z
	pm.size = FLAG_SIZE
	var segs := FLAG_SEGS_MOBILE if OS.has_feature("mobile") else FLAG_SEGS
	pm.subdivide_width = segs.x - 1
	pm.subdivide_depth = segs.y - 1
	cloth.mesh = pm
	cloth.material_override = _material(Color(0.86, 0.22, 0.2), Vector3(6.0, 4.0, 1.0))
	cloth.layers = Materials.PROP_LAYERS
	cloth.total_mass = 0.15 # ~150 г/м² — лёгкий флажный полиэстер
	cloth.linear_stiffness = 0.9
	cloth.damping_coefficient = 0.02
	cloth.simulation_precision = 4
	cloth.position = Vector3(POLE_RADIUS + 0.01 + FLAG_SIZE.x * 0.5, POLE_HEIGHT - 0.08 - FLAG_SIZE.y * 0.5, 0.0)
	pole.add_child(cloth)
	cloth.add_collision_exception_with(pole)
	# закрепляем край у древка (минимальный локальный X меша)
	var arrays := pm.get_mesh_arrays()
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var x0 := -FLAG_SIZE.x * 0.5
	var pinned := {}
	for i in verts.size():
		if (verts[i].x - x0) / FLAG_SIZE.x < 0.001:
			cloth.set_point_pinned(i, true)
			pinned[i] = true
	# Баг Jolt-модуля 4.7: apply_force(i) переводит индекс меша i в индекс точки физики p и
	# проверяет «закреплена ли» p по списку индексов МЕША — ложная ошибка, сила не приложена.
	# Точки физики Jolt нумерует по первому появлению вершины в индекс-буфере; такие i пропускаем.
	var phys := {}
	for vi in arrays[Mesh.ARRAY_INDEX]:
		if not phys.has(vi):
			phys[vi] = phys.size()
	for i in verts.size():
		if pinned.has(i) or pinned.has(phys.get(i, i)):
			continue
		cloth.free_points.append(i)
		cloth.free_u.append((verts[i].x - x0) / FLAG_SIZE.x)
		cloth.free_v.append(verts[i].y / FLAG_SIZE.y + 0.5)
	cloth.wind_dir = pole.global_basis.x.normalized()
	cloth.side_dir = pole.global_basis.z.normalized()
	cloth.phase = randf() * TAU
	return pole


## Простыня 1×1 м горизонтально в pos: падает и ложится на то, что под ней.
static func sheet(parent: Node, pos: Vector3) -> SoftBody3D:
	var s := SheetCloth.new()
	s.name = "Sheet"
	var pm := PlaneMesh.new() # FACE_Y: горизонтально
	pm.size = Vector2(SHEET_SIZE, SHEET_SIZE)
	var segs := SHEET_SEGS_MOBILE if OS.has_feature("mobile") else SHEET_SEGS
	pm.subdivide_width = segs - 1
	pm.subdivide_depth = segs - 1
	s.mesh = pm
	s.material_override = _material(Color.from_hsv(randf(), 0.25, 0.95), Vector3(5.0, 5.0, 1.0))
	s.layers = Materials.PROP_LAYERS
	s.total_mass = 0.3 # хлопок ~150–200 г/м², с запасом на устойчивость контактов
	s.linear_stiffness = 0.9
	s.damping_coefficient = 0.03
	s.simulation_precision = 5
	s.position = pos
	s.rotation.y = randf() * TAU
	s.add_to_group("props")
	parent.add_child(s)
	return s


## Двусторонняя матовая ткань с лёгким шумом (одна общая текстура 64², свой материал на полотно).
static func _material(color: Color, uv: Vector3) -> StandardMaterial3D:
	if _noise == null:
		var n := FastNoiseLite.new()
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.frequency = 0.12
		n.fractal_octaves = 2
		_noise = NoiseTexture2D.new()
		_noise.width = 64
		_noise.height = 64
		_noise.seamless = true
		_noise.noise = n
		var ramp := Gradient.new()
		ramp.set_color(0, Color(0.82, 0.82, 0.82))
		ramp.set_color(1, Color(1, 1, 1))
		_noise.color_ramp = ramp
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.albedo_texture = _noise
	m.uv1_scale = uv
	m.roughness = 0.92
	m.metallic_specular = 0.3
	m.cull_mode = BaseMaterial3D.CULL_DISABLED # обратная сторона: Godot сам разворачивает нормаль
	return m


## Полотно флага: ветер силами по точкам (каждый шаг физики, ~117 вызовов apply_force).
class FlagCloth extends SoftBody3D:
	const WIND := 1.6 # средний поток, в долях веса полотна
	const FLUTTER := 1.1 # амплитуда поперечной волны, в долях веса
	var free_points: PackedInt32Array = []
	var free_u: PackedFloat32Array = []
	var free_v: PackedFloat32Array = []
	var wind_dir := Vector3.RIGHT
	var side_dir := Vector3.BACK
	var phase := 0.0
	var _t := 0.0

	func _physics_process(delta: float) -> void:
		_t += delta
		var n := free_points.size()
		if n == 0:
			return
		var w := total_mass * 9.8 / n
		# порывы: сумма несоизмеримых синусов, 0.55…1.45
		var gust := 1.0 + 0.3 * sin(_t * 0.7 + phase) + 0.15 * sin(_t * 1.9 + phase * 2.0)
		var base := wind_dir * (WIND * w * gust)
		var fl := FLUTTER * w * gust
		var t := _t * 9.0
		for k in n:
			var u: float = free_u[k]
			var s := sin(u * 7.0 - t + free_v[k] * 1.5) * u
			apply_force(free_points[k], base + side_dir * (fl * s))


## Простыня: раз в секунду проверяет, не упала ли за край (как main._physics_process для предметов).
class SheetCloth extends SoftBody3D:
	var _t := 0.0

	func _physics_process(delta: float) -> void:
		_t += delta
		if _t < 1.0:
			return
		_t = 0.0
		var y := get_point_transform(0).y
		if y < -30.0 or y > 80.0:
			remove_from_group("props")
			queue_free()

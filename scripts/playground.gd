extends RefCounted
## Стартовая площадка: горка-трамплин, боулинг, башня, полупайп, мишень, столы и бортики.
## Всё статичное и процедурное; кегли — обычные физические предметы через main.spawn.

const WOOD := Color(0.74, 0.56, 0.38)
const DARK_WOOD := Color(0.48, 0.34, 0.23)
const CREAM := Color(0.90, 0.87, 0.80)
const PINK := Color(0.88, 0.58, 0.60)
const MINT := Color(0.56, 0.78, 0.66)
const SKY := Color(0.50, 0.68, 0.86)
const BUTTER := Color(0.94, 0.82, 0.50)
const LAVENDER := Color(0.68, 0.63, 0.82)
const CORAL := Color(0.86, 0.40, 0.36)
const GRAY := Color(0.62, 0.63, 0.66)
const CONCRETE := Color(0.62, 0.61, 0.58)

## Текстуры дерева/металла/камня берём у Materials (общие 256², уже в памяти ради предметов).
const Materials := preload("res://scripts/materials.gd")

## Типы поверхностей: краска (полуматовая), дерево (лак, волокна вдоль X), бетон (матовый),
## металл (шлифовка вдоль Z), дорожка (глянцевый лак, волокна вдоль Z), стойка (волокна вдоль Y).
enum { PAINT, WOOD_FINISH, CONCRETE_FINISH, METAL, LANE, POST }

## Кэш материалов: один материал на пару (цвет, тип).
static var _mats: Dictionary = {}
## Одна общая шумовая текстура (пятна бетона / неровность краски), 128x128.
static var _noise: NoiseTexture2D
static var _soft_noise: NoiseTexture2D # тот же шум, слабее (для краски)
## Карты нормалей только на ПК: на телефоне/Quest triplanar-нормаль — ещё 3 выборки на пиксель
## на больших площадях площадки, а на маленьком экране её почти не видно.
static var _hi := not OS.has_feature("mobile")


## Строит площадку и возвращает все статические тела (для decor).
static func build(main: Node3D) -> Array[StaticBody3D]:
	var out: Array[StaticBody3D] = []
	_build_border(main, out)
	_build_ramp(main, out, Vector3(10, 0, -9.5))
	_build_bowling(main, out, Vector3(-9, 0, 2))
	_build_tower(main, out, Vector3(5.5, 0, -12))
	_build_halfpipe(main, out, Vector3(-4.5, 0, -11))
	_build_target(main, out, Vector3(0, 0, -14.2))
	_build_table(main, out, Vector3(-4, 0, 2), Vector3(1.4, 0.75, 0.8), WOOD)
	_build_table(main, out, Vector3(4.5, 0, 1), Vector3(1.0, 0.7, 1.0), MINT)
	# main.props_root создаётся до вызова build (см. main._build_world)
	_spawn_pins(main, Vector3(-9, 0.32, -11.8))
	return out


# --- Помощники ---

## Тип по цвету (вызовы _part не меняются): дерево — дерево, серый — металл, CONCRETE — бетон.
static func _finish_for(color: Color) -> int:
	if color == WOOD or color == DARK_WOOD:
		return WOOD_FINISH
	if color == GRAY:
		return METAL
	if color == CONCRETE:
		return CONCRETE_FINISH
	return PAINT


## Шумовая текстура-множитель цвета: от lo до 1 (бетон 0.78 — заметные пятна, краска 0.93 — еле-еле).
## Один FastNoiseLite на все, по текстуре 128² на каждый lo.
static func _noise_tex(lo := 0.78) -> NoiseTexture2D:
	if _noise == null:
		var n := FastNoiseLite.new()
		n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n.frequency = 0.03
		n.fractal_octaves = 3
		_noise = _make_noise_tex(n, 0.78)
	if is_equal_approx(lo, 0.78):
		return _noise
	if _soft_noise == null:
		_soft_noise = _make_noise_tex(_noise.noise, lo)
	return _soft_noise


static func _make_noise_tex(n: FastNoiseLite, lo: float) -> NoiseTexture2D:
	var t := NoiseTexture2D.new()
	t.width = 128
	t.height = 128
	t.seamless = true
	t.noise = n
	# узкий диапазон яркости: текстура лишь слегка модулирует цвет
	var ramp := Gradient.new()
	ramp.set_color(0, Color(lo, lo, lo))
	ramp.set_color(1, Color(1, 1, 1))
	t.color_ramp = ramp
	return t


## Общий материал площадки по цвету (тип — по _finish_for). Для статичных коробок из main.
static func surface(color: Color) -> StandardMaterial3D:
	return _mat(color)


## Материалы площадки. Все — triplanar (у BoxMesh UV-атлас растягивал бы текстуру на 15 м
## дорожки), в локальных координатах меша: текстура «приклеена» к повёрнутым деталям
## (трамплин, сегменты полупайпа). Масштаб uv1_scale = повторов на метр; ось с малым
## масштабом — направление волокон. Текстуры общие с Materials, материалы — по одному на (цвет, тип).
static func _mat(color: Color, finish := -1) -> StandardMaterial3D:
	if finish < 0:
		finish = _finish_for(color)
	var key := "%s|%d" % [color.to_html(), finish]
	var m: StandardMaterial3D = _mats.get(key)
	if m == null:
		match finish:
			WOOD_FINISH, LANE, POST:
				# копия шаблона дерева Materials: полосатый albedo (кольца) + нормали волокон
				m = Materials.material(Materials.WOOD, color)
				if finish == LANE:
					# лакированный клён дорожки: глянец, волокна вдоль Z (вдоль броска)
					m.roughness = 0.28
					m.metallic_specular = 0.6
					m.uv1_scale = Vector3(1.4, 1.4, 0.12)
				elif finish == POST:
					# ножки/стойки: волокна вертикально
					m.roughness = 0.6
					m.metallic_specular = 0.45
					m.uv1_scale = Vector3(1.4, 0.15, 1.4)
				else:
					# столешницы, стенка мишени, упор: доски вдоль X, матовый лак
					m.roughness = 0.5
					m.metallic_specular = 0.5
					m.uv1_scale = Vector3(0.15, 1.2, 1.2)
				m.normal_scale = 0.6
			CONCRETE_FINISH:
				# бетон: мягкие пятна (свой шум) + «заполнитель» — ячеистые нормали камня, слабо
				m = StandardMaterial3D.new()
				m.albedo_color = color
				m.roughness = 0.93
				m.metallic_specular = 0.35
				m.albedo_texture = _noise_tex()
				m.normal_enabled = true
				m.normal_texture = Materials.material(Materials.STONE, color).normal_texture
				m.normal_scale = 0.35
				m.uv1_scale = Vector3(0.5, 0.5, 0.5)
				# мировые координаты: соседние бортики продолжают рисунок друг друга
				m.uv1_world_triplanar = true
			METAL:
				# оцинковка/алюминий: шлифовка вдоль Z (жёлоб), пятна шероховатости 0.25..0.6;
				# отражения из ReflectionProbe (или неба на телефоне)
				m = Materials.material(Materials.METAL, color)
				m.metallic = 0.85
				m.uv1_scale = Vector3(3.0, 3.0, 0.4)
				m.normal_scale = 0.5
			_:
				# полуматовая краска по фанере: еле заметная неровность тона + «апельсиновая корка»
				# (нормали краски Materials); на телефоне — ровный цвет, как раньше
				m = StandardMaterial3D.new()
				m.albedo_color = color
				m.roughness = 0.55
				m.metallic_specular = 0.45
				if _hi:
					m.albedo_texture = _noise_tex(0.93)
					m.normal_enabled = true
					m.normal_texture = Materials.material(Materials.PAINT, color).normal_texture
					m.normal_scale = 0.5
					m.uv1_scale = Vector3(0.7, 0.7, 0.7)
		if not _hi:
			m.normal_enabled = false
			m.normal_texture = null
			if finish == METAL:
				m.albedo_texture = null # тонкий жёлоб: хватит пятен шероховатости
		if m.albedo_texture or m.normal_texture or m.roughness_texture:
			m.uv1_triplanar = true
			m.uv1_triplanar_sharpness = 4.0 # у коробок грани и так по осям — без размытых переходов
		_mats[key] = m
	return m


## Пустое статическое тело в мире (позиция и поворот в градусах).
static func _body(main: Node3D, out: Array[StaticBody3D], pos: Vector3, rot_deg := Vector3.ZERO) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = pos
	body.rotation_degrees = rot_deg
	main.add_child(body)
	out.append(body)
	return body


## Добавляет к телу коробку (меш + коллизия) в локальных координатах.
static func _part(body: StaticBody3D, size: Vector3, pos: Vector3, rot_deg: Vector3, color: Color, collide := true, finish := -1) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = _mat(color, finish)
	mi.position = pos
	mi.rotation_degrees = rot_deg
	body.add_child(mi)
	if collide:
		var col := CollisionShape3D.new()
		var shape := BoxShape3D.new()
		shape.size = size
		col.shape = shape
		col.position = pos
		col.rotation_degrees = rot_deg
		body.add_child(col)


## Отдельное тело из одной коробки. finish < 0 — тип по цвету (_finish_for).
static func _box(main: Node3D, out: Array[StaticBody3D], size: Vector3, pos: Vector3, rot_deg: Vector3, color: Color, finish := -1) -> StaticBody3D:
	var body := _body(main, out, pos, rot_deg)
	_part(body, size, Vector3.ZERO, Vector3.ZERO, color, true, finish)
	return body


# --- Элементы ---

## Низкие бетонные бортики по краю 30x30.
static func _build_border(main: Node3D, out: Array[StaticBody3D]) -> void:
	var h := 0.5
	var t := 0.3
	var half := 15.0 + t * 0.5
	_box(main, out, Vector3(30.0 + t * 2.0, h, t), Vector3(0, h * 0.5, -half), Vector3.ZERO, CONCRETE)
	# юг, восток, запад: стена из двух кусков и заглушки GAP м посередине (группа "border_gap").
	# Включённая трасса (race.gd) убирает заглушки — машины выезжают на неё; без трассы бортик сплошной.
	const GAP := 6.0
	var seg := (30.0 + t * 2.0 - GAP) * 0.5
	var off := GAP * 0.5 + seg * 0.5
	for sx in [-1.0, 1.0]:
		_box(main, out, Vector3(seg, h, t), Vector3(sx * off, h * 0.5, half), Vector3.ZERO, CONCRETE)
		_box(main, out, Vector3(t, h, seg), Vector3(-half, h * 0.5, sx * off), Vector3.ZERO, CONCRETE)
		_box(main, out, Vector3(t, h, seg), Vector3(half, h * 0.5, sx * off), Vector3.ZERO, CONCRETE)
	for plug: StaticBody3D in [
			_box(main, out, Vector3(GAP, h, t), Vector3(0, h * 0.5, half), Vector3.ZERO, CONCRETE),
			_box(main, out, Vector3(t, h, GAP), Vector3(-half, h * 0.5, 0), Vector3.ZERO, CONCRETE),
			_box(main, out, Vector3(t, h, GAP), Vector3(half, h * 0.5, 0), Vector3.ZERO, CONCRETE)]:
		plug.add_to_group("border_gap")


## Горка-трамплин с бортиками: поднимается к -Z.
static func _build_ramp(main: Node3D, out: Array[StaticBody3D], pos: Vector3) -> void:
	var length := 7.0
	var width := 3.0
	var thick := 0.3
	var angle := 18.0
	var rad := deg_to_rad(angle)
	var center_y := length * 0.5 * sin(rad) + thick * 0.5 * cos(rad)
	var body := _body(main, out, Vector3(pos.x, center_y, pos.z), Vector3(angle, 0, 0))
	_part(body, Vector3(width, thick, length), Vector3.ZERO, Vector3.ZERO, PINK)
	for side in [-1.0, 1.0]:
		_part(body, Vector3(0.14, 0.45, length), Vector3(side * (width * 0.5 - 0.07), thick * 0.5 + 0.225, 0), Vector3.ZERO, CREAM)
	# площадка на верху, чтобы было куда выехать
	var top_y := center_y + length * 0.5 * sin(rad) - 0.05
	var top_z := pos.z - length * 0.5 * cos(rad) - 0.8
	_box(main, out, Vector3(width, 0.2, 1.6), Vector3(pos.x, top_y - 0.1, top_z), Vector3.ZERO, PINK)
	# опора под площадкой
	_box(main, out, Vector3(width - 0.4, top_y - 0.2, 0.3), Vector3(pos.x, (top_y - 0.2) * 0.5, top_z - 0.6), Vector3.ZERO, DARK_WOOD)


## Дорожка с жёлобами и упором. origin — ближний конец (вдоль -Z).
static func _build_bowling(main: Node3D, out: Array[StaticBody3D], origin: Vector3) -> void:
	var length := 15.6
	var cz := origin.z - length * 0.5
	_box(main, out, Vector3(1.0, 0.1, length), Vector3(origin.x, 0.05, cz), Vector3.ZERO, WOOD, LANE)
	for side in [-1.0, 1.0]:
		# жёлоб (плоская тёмная полоса) и внешний бортик
		_box(main, out, Vector3(0.3, 0.02, length), Vector3(origin.x + side * 0.65, 0.01, cz), Vector3.ZERO, GRAY)
		_box(main, out, Vector3(0.2, 0.35, length), Vector3(origin.x + side * 0.9, 0.175, cz), Vector3.ZERO, CREAM)
	_box(main, out, Vector3(2.2, 0.7, 0.3), Vector3(origin.x, 0.35, origin.z - length - 0.15), Vector3.ZERO, DARK_WOOD)


## 10 кеглей треугольником (физические, не декор). first — центр первого (ближнего) ряда.
static func _spawn_pins(main: Node3D, first: Vector3) -> void:
	if not is_instance_valid(main):
		return
	for row in 4:
		for i in row + 1:
			var p := first + Vector3((i - row * 0.5) * 0.32, 0.0, -row * 0.28)
			main.spawn("cylinder", p)


## Башня-платформа с лестницей спереди (со стороны +Z).
static func _build_tower(main: Node3D, out: Array[StaticBody3D], pos: Vector3) -> void:
	var size := 3.0
	var height := 3.0
	var steps := 12
	var rise := height / steps
	var run := 0.45
	var stair_w := 1.4
	var half := size * 0.5
	# платформа и ножки
	_box(main, out, Vector3(size, 0.2, size), Vector3(pos.x, height - 0.1, pos.z), Vector3.ZERO, SKY)
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_box(main, out, Vector3(0.25, height - 0.2, 0.25), Vector3(pos.x + sx * (half - 0.15), (height - 0.2) * 0.5, pos.z + sz * (half - 0.15)), Vector3.ZERO, DARK_WOOD, POST)
	# бортики: сзади и по бокам целиком, спереди с проёмом под лестницу
	var rail := 0.45
	var ry := height + rail * 0.5
	_box(main, out, Vector3(size, rail, 0.15), Vector3(pos.x, ry, pos.z - half + 0.075), Vector3.ZERO, CREAM)
	for sx in [-1.0, 1.0]:
		_box(main, out, Vector3(0.15, rail, size), Vector3(pos.x + sx * (half - 0.075), ry, pos.z), Vector3.ZERO, CREAM)
	var seg := (size - stair_w) * 0.5
	for sx in [-1.0, 1.0]:
		_box(main, out, Vector3(seg, rail, 0.15), Vector3(pos.x + sx * (stair_w * 0.5 + seg * 0.5), ry, pos.z + half - 0.075), Vector3.ZERO, CREAM)
	# ступени (сплошные блоки от пола), верхняя примыкает к краю платформы
	var edge_z := pos.z + half
	for i in steps:
		var h := rise * (i + 1)
		var z := edge_z + run * 0.5 + (steps - 1 - i) * run
		_box(main, out, Vector3(stair_w, h, run), Vector3(pos.x, h * 0.5, z), Vector3.ZERO, MINT if i % 2 == 0 else BUTTER)


## Полупайп: профиль в плоскости XY, вытянут вдоль Z. pos — центр на полу.
static func _build_halfpipe(main: Node3D, out: Array[StaticBody3D], pos: Vector3) -> void:
	var radius := 2.2
	var length := 6.0
	var thick := 0.2
	var segs := 12
	var step := 180.0 / segs
	var chord := 2.0 * radius * sin(deg_to_rad(step * 0.5)) + 0.05
	var body := _body(main, out, Vector3(pos.x, 0, pos.z))
	for i in segs:
		var a := 180.0 + step * (i + 0.5)
		var dir := Vector2(cos(deg_to_rad(a)), sin(deg_to_rad(a)))
		var c := dir * (radius + thick * 0.5)
		_part(body, Vector3(chord, thick, length), Vector3(c.x, radius + c.y, 0), Vector3(0, 0, a + 90.0), LAVENDER if i % 2 == 0 else PINK)
	# площадки по краям
	for side in [-1.0, 1.0]:
		_part(body, Vector3(0.8, thick, length), Vector3(side * (radius + thick + 0.4), radius - thick * 0.5, 0), Vector3.ZERO, CREAM)


## Мишень: стена с концентрическими кольцами (только меши) на лицевой стороне (+Z).
static func _build_target(main: Node3D, out: Array[StaticBody3D], pos: Vector3) -> void:
	var w := 5.0
	var h := 3.6
	var t := 0.4
	var body := _body(main, out, Vector3(pos.x, h * 0.5, pos.z))
	_part(body, Vector3(w, h, t), Vector3.ZERO, Vector3.ZERO, DARK_WOOD)
	var radii := [1.0, 0.8, 0.6, 0.4, 0.2]
	var colors := [CREAM, CORAL, CREAM, SKY, BUTTER]
	for i in radii.size():
		var mi := MeshInstance3D.new()
		var cm := CylinderMesh.new()
		cm.top_radius = radii[i]
		cm.bottom_radius = radii[i]
		cm.height = 0.02
		cm.radial_segments = 24
		cm.rings = 1
		mi.mesh = cm
		mi.material_override = _mat(colors[i])
		mi.rotation_degrees = Vector3(90, 0, 0)
		mi.position = Vector3(0, 0.3, t * 0.5 + 0.01 + i * 0.008)
		body.add_child(mi)


## Стол: столешница + четыре ножки. size = (длина, высота, ширина).
static func _build_table(main: Node3D, out: Array[StaticBody3D], pos: Vector3, size: Vector3, color: Color) -> void:
	var top_t := 0.06
	var leg := 0.07
	var body := _body(main, out, pos)
	_part(body, Vector3(size.x, top_t, size.z), Vector3(0, size.y - top_t * 0.5, 0), Vector3.ZERO, color)
	var leg_h := size.y - top_t
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_part(body, Vector3(leg, leg_h, leg), Vector3(sx * (size.x * 0.5 - leg), leg_h * 0.5, sz * (size.z * 0.5 - leg)), Vector3.ZERO, DARK_WOOD, true, POST)

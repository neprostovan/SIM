extends RefCounted
## Процедурные меши предметов (только визуал — формы столкновения остаются BoxShape3D/CylinderShape3D).
## Всё статическое и кэшируется по (размер, радиус, сегменты): один ArrayMesh на все предметы одного размера.
##
##   const Meshes := preload("res://scripts/meshes.gd")
##   mi.mesh = Meshes.rounded_box(Vector3(0.3, 0.3, 0.3))     # скруглённые рёбра, 108 треугольников
##   mi.mesh = Meshes.rounded_cylinder(0.12, 0.4)             # скруглённые торцы, radial 16, 192 треугольника
##   mi.mesh = Meshes.sphere(0.15)                            # SphereMesh 24x12 (было 64x32 по умолчанию)
##
## Скруглённый бокс: на каждой грани сетка (2 + 2k)² вершин, точка p на поверхности исходного бокса
## «надувается» вокруг внутреннего бокса (размер - 2r): inner = clamp(p), n = (p - inner).normalized(),
## pos = inner + n·r. На плоской части грани нормаль ровно нормаль грани (плоское освещение),
## на скруглении — гладкая; грани стыкуются по 45°-линии ребра с одинаковыми позициями и нормалями.
## k = 1 -> 2 сегмента на скругление (по одному с каждой грани), 9 квадов на грань, 108 треугольников
## (k = 2 -> 4 сегмента, 300 треугольников). AABB — ровно size, как у BoxMesh (water.gd считает по нему).
## UV — box-проекция по граням в масштабе, совпадающем с BoxMesh для куба 0.3 м (BoxMesh кладёт грань
## в 1/3 × 1/2 атласа): у досок/домино текстура больше не растягивается по длинной стороне.
## Tangents — аналитические (см. _tan), по тем же соглашениям, что у BoxMesh/mikktspace (normal map в materials.gd).

## Радиус скругления — доля меньшей стороны.
const BEVEL := 0.07
## Шаг UV: метров на единицу UV по u и v (куб 0.3 м -> 1/3 × 1/2, как атлас BoxMesh).
const UV_M := Vector2(0.9, 0.6)

static var _cache := {}
## Суммарное время генерации мешей, мкс (для бенча/профиля).
static var gen_usec := 0
## Соглашения Godot, снятые с BoxMesh (чтобы не гадать с CW/CCW и знаком бинормали):
## ориентация лицевых треугольников, знак tangent относительно dP/du, знак w относительно dP/dv.
static var _front := 0.0
static var _tsign := 1.0
static var _wsign := 1.0


## Бокс со скруглёнными рёбрами. radius < 0 — BEVEL от меньшей стороны.
static func rounded_box(size: Vector3, radius := -1.0, k := 1) -> ArrayMesh:
	if radius < 0.0:
		radius = BEVEL * minf(size.x, minf(size.y, size.z))
	var key := "box|%.5f|%.5f|%.5f|%.5f|%d" % [size.x, size.y, size.z, radius, k]
	if _cache.has(key):
		return _cache[key]
	var t0 := Time.get_ticks_usec()
	var m := _build_box(size, radius, k)
	gen_usec += Time.get_ticks_usec() - t0
	_cache[key] = m
	return m


## Цилиндр вдоль Y со скруглёнными кромками торцов. radius_edge < 0 — BEVEL от min(2R, h).
static func rounded_cylinder(r: float, h: float, radius_edge := -1.0, radial := 16, arc := 2) -> ArrayMesh:
	if radius_edge < 0.0:
		radius_edge = BEVEL * minf(2.0 * r, h)
	var key := "cyl|%.5f|%.5f|%.5f|%d|%d" % [r, h, radius_edge, radial, arc]
	if _cache.has(key):
		return _cache[key]
	var t0 := Time.get_ticks_usec()
	var m := _build_cylinder(r, h, radius_edge, radial, arc)
	gen_usec += Time.get_ticks_usec() - t0
	_cache[key] = m
	return m


## Сфера: SphereMesh с умеренной сеткой (по умолчанию у SphereMesh 64x32 ≈ 4k треугольников, 24x12 — 576).
static func sphere(r: float, radial := 24, rings := 12) -> SphereMesh:
	var key := "sph|%.5f|%d|%d" % [r, radial, rings]
	if _cache.has(key):
		return _cache[key]
	var sm := SphereMesh.new()
	sm.radius = r
	sm.height = r * 2.0
	sm.radial_segments = radial
	sm.rings = rings
	_cache[key] = sm
	return sm


## Число треугольников меша (для бенча/отладки).
static func triangle_count(mesh: Mesh) -> int:
	if mesh == null:
		return 0
	var n := 0
	for s in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(s)
		var idx = a[Mesh.ARRAY_INDEX]
		if idx != null and idx.size() > 0:
			n += floori(idx.size() / 3.0)
		else:
			n += floori((a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3.0)
	return n


## Капсула (height — полная высота): CapsuleMesh с малой сеткой (по умолчанию 64x8 ≈ 1.1k треугольников).
static func capsule(r: float, h: float, radial := 12, rings := 3) -> CapsuleMesh:
	var key := "cap|%.5f|%.5f|%d|%d" % [r, h, radial, rings]
	if _cache.has(key):
		return _cache[key]
	var cm := CapsuleMesh.new()
	cm.radius = r
	cm.height = h
	cm.radial_segments = radial
	cm.rings = rings
	_cache[key] = cm
	return cm


## Тор: TorusMesh с малой сеткой (по умолчанию 64x32 = 4k треугольников).
static func torus(inner: float, outer: float, rings := 16, segs := 6) -> TorusMesh:
	var key := "tor|%.5f|%.5f|%d|%d" % [inner, outer, rings, segs]
	if _cache.has(key):
		return _cache[key]
	var tm := TorusMesh.new()
	tm.inner_radius = inner
	tm.outer_radius = outer
	tm.rings = rings
	tm.ring_segments = segs
	_cache[key] = tm
	return tm


## Простой цилиндр/конус с малой сеткой (по умолчанию radial 64).
static func cylinder(top_r: float, bottom_r: float, h: float, radial := 12, rings := 1) -> CylinderMesh:
	var key := "scyl|%.5f|%.5f|%.5f|%d|%d" % [top_r, bottom_r, h, radial, rings]
	if _cache.has(key):
		return _cache[key]
	var cm := CylinderMesh.new()
	cm.top_radius = top_r
	cm.bottom_radius = bottom_r
	cm.height = h
	cm.radial_segments = radial
	cm.rings = rings
	_cache[key] = cm
	return cm


# --- Внутреннее ---

static func _learn_conventions() -> void:
	if _front != 0.0:
		return
	var a := BoxMesh.new().get_mesh_arrays()
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var nn: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
	var tg: PackedFloat32Array = a[Mesh.ARRAY_TANGENT]
	var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
	var i0 := idx[0]
	var e1 := v[idx[1]] - v[i0]
	var e2 := v[idx[2]] - v[i0]
	_front = 1.0 if e1.cross(e2).dot(nn[i0]) > 0.0 else -1.0
	# dP/du, dP/dv первого треугольника BoxMesh
	var d1 := uv[idx[1]] - uv[i0]
	var d2 := uv[idx[2]] - uv[i0]
	var det := d1.x * d2.y - d2.x * d1.y
	if absf(det) < 1e-12:
		return
	var pu := (e1 * d2.y - e2 * d1.y) / det
	var pv := (e2 * d1.x - e1 * d2.x) / det
	var t0 := Vector3(tg[i0 * 4], tg[i0 * 4 + 1], tg[i0 * 4 + 2])
	_tsign = 1.0 if t0.dot(pu) > 0.0 else -1.0
	var hs := signf(nn[i0].cross(t0).dot(pv))
	_wsign = tg[i0 * 4 + 3] * (hs if hs != 0.0 else 1.0)



## Tangent вершины аналитически: du/dv — направления роста u/v по поверхности (dP/du, dP/dv),
## tangent — проекция du на касательную плоскость, w — знак бинормали. Это то же, что даёт
## SurfaceTool.generate_tangents на этих мешах, но без него генерация вдвое быстрее (Quest/телефон).
static func _tan(tans: PackedFloat32Array, n: Vector3, du: Vector3, dv: Vector3) -> void:
	var t := (du - n * n.dot(du)).normalized()
	var w := _wsign * signf(n.cross(t).dot(dv))
	t *= _tsign
	tans.append(t.x)
	tans.append(t.y)
	tans.append(t.z)
	tans.append(w if w != 0.0 else 1.0)


static func _commit(verts: PackedVector3Array, norms: PackedVector3Array, uvs: PackedVector2Array, tans: PackedFloat32Array, idx: PackedInt32Array) -> ArrayMesh:
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TANGENT] = tans
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


static func _build_box(size: Vector3, r: float, k: int) -> ArrayMesh:
	_learn_conventions()
	var h := size * 0.5
	r = minf(r, minf(h.x, minf(h.y, h.z)))
	var inner := (h - Vector3.ONE * r).max(Vector3.ZERO)
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var tans := PackedFloat32Array()
	var idx := PackedInt32Array()
	# смещения от края плоской части: e_i = r·tan(45°·i/k) -> равные углы на скруглении
	var offs: Array[float] = []
	for i in range(1, k + 1):
		offs.append(r * tan(PI * 0.25 * float(i) / float(k)))
	# оси (u, v) текстуры для грани с нормалью по оси a
	var uv_axes := [Vector2i(2, 1), Vector2i(0, 2), Vector2i(0, 1)]
	for a in 3:
		var b := (a + 1) % 3
		var c := (a + 2) % 3
		var cb := _grid(inner[b], offs)
		var cc := _grid(inner[c], offs)
		var ua: int = uv_axes[a].x
		var va: int = uv_axes[a].y
		for s: float in [1.0, -1.0]:
			var fn := Vector3.ZERO
			fn[a] = s
			var base := verts.size()
			# смещение атласа по граням, как у BoxMesh (на бесшовной текстуре — просто разнообразие)
			var face := a * 2 + (0 if s > 0.0 else 1)
			var uv0 := Vector2(float(face % 3) / 3.0, 0.0 if face < 3 else 0.5)
			var su := s if a != 1 else 1.0 # чтобы на противоположных гранях текстура не была зеркальной
			var du := Vector3.ZERO
			du[ua] = su
			var dv := Vector3.ZERO
			dv[va] = -1.0
			var eb := Vector3.ZERO
			eb[b] = 1.0
			var ec := Vector3.ZERO
			ec[c] = 1.0
			var pa := fn * h[a]
			var uvu := Vector3.ZERO # p -> u, v через скалярные произведения (без поштучной индексации)
			uvu[ua] = su / UV_M.x
			var uvv := Vector3.ZERO
			uvv[va] = -1.0 / UV_M.y
			for j in cc.size():
				var pj := pa + ec * cc[j]
				for i in cb.size():
					var p := pj + eb * cb[i]
					var q := p.clamp(-inner, inner)
					var dq := p - q
					# r ≈ 0 (нулевая сторона/radius 0): p == q, normalized() дал бы нулевую нормаль
					var n := dq / sqrt(dq.length_squared()) if dq.length_squared() > 1e-16 else fn
					verts.append(q + n * r)
					norms.append(n)
					uvs.append(uv0 + Vector2(p.dot(uvu), p.dot(uvv)))
					_tan(tans, n, du, dv)
			# ориентация одинакова для всей грани — определяем по первому квадру
			var w := cb.size()
			var v0 := base
			var g := (verts[v0 + 1] - verts[v0]).cross(verts[v0 + w + 1] - verts[v0])
			var flip := g.dot(fn) * _front < 0.0
			for j in cc.size() - 1:
				for i in w - 1:
					var v00 := base + j * w + i
					if flip:
						idx.append_array([v00, v00 + w + 1, v00 + 1, v00, v00 + w, v00 + w + 1])
					else:
						idx.append_array([v00, v00 + 1, v00 + w + 1, v00, v00 + w + 1, v00 + w])
	return _commit(verts, norms, uvs, tans, idx)


## Координаты сетки вдоль оси: край скругления, плоская часть [-in, in], край с другой стороны.
static func _grid(inn: float, offs: Array[float]) -> PackedFloat32Array:
	var g := PackedFloat32Array()
	for i in range(offs.size() - 1, -1, -1):
		g.append(-inn - offs[i])
	g.append(-inn)
	if inn > 0.0:
		g.append(inn)
	for o in offs:
		g.append(inn + o)
	return g


static func _build_cylinder(r: float, h: float, re: float, radial: int, arc: int) -> ArrayMesh:
	_learn_conventions()
	re = minf(re, minf(r, h * 0.5))
	var hy := h * 0.5
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var tans := PackedFloat32Array()
	var idx := PackedInt32Array()
	# профиль боковины (радиус, y, нормаль в плоскости r-y): нижняя дуга -90°..0°, верхняя 0°..90°
	var prof: Array[Vector4] = []
	for i in arc + 1:
		var f := -PI * 0.5 + PI * 0.5 * float(i) / float(arc)
		prof.append(Vector4(r - re + re * cos(f), -hy + re + re * sin(f), cos(f), sin(f)))
	for i in arc + 1:
		var f := PI * 0.5 * float(i) / float(arc)
		prof.append(Vector4(r - re + re * cos(f), hy - re + re * sin(f), cos(f), sin(f)))
	# v вдоль длины профиля (без растяжения на дугах)
	var lens: Array[float] = [0.0]
	for i in range(1, prof.size()):
		lens.append(lens[i - 1] + Vector2(prof[i].x - prof[i - 1].x, prof[i].y - prof[i - 1].y).length())
	var circ := TAU * r
	var w := radial + 1
	var cs_tab := PackedFloat32Array()
	var sn_tab := PackedFloat32Array()
	for i in w:
		var ang := TAU * float(i) / float(radial)
		cs_tab.append(cos(ang))
		sn_tab.append(sin(ang))
	for ri in prof.size():
		var pr := prof[ri]
		var vv := -lens[ri] / UV_M.y
		for i in w:
			var cs := cs_tab[i]
			var sn := sn_tab[i]
			verts.append(Vector3(pr.x * cs, pr.y, pr.x * sn))
			var n := Vector3(pr.z * cs, pr.w, pr.z * sn)
			norms.append(n)
			uvs.append(Vector2(float(i) / float(radial) * circ / UV_M.x, vv))
			# u растёт по углу; v убывает вверх по профилю (направление профиля — (-sin f, cos f))
			_tan(tans, n, Vector3(-sn, 0.0, cs), Vector3(pr.w * cs, -pr.z, pr.w * sn))
	for ri in prof.size() - 1:
		if absf(prof[ri + 1].y - prof[ri].y) < 1e-7 and absf(prof[ri + 1].x - prof[ri].x) < 1e-7:
			continue # стык двух дуг при h = 2·re
		# ориентация одинакова для всего пояса — проверяем по первому квадру
		var b0 := ri * w
		var mid := (norms[b0] + norms[b0 + w + 1]).normalized()
		var g := (verts[b0 + 1] - verts[b0]).cross(verts[b0 + w + 1] - verts[b0])
		if g.length_squared() < 1e-14:
			g = (verts[b0 + w + 1] - verts[b0]).cross(verts[b0 + w] - verts[b0])
		var flip := g.dot(mid) * _front < 0.0
		for i in radial:
			var v00 := b0 + i
			if flip:
				idx.append_array([v00, v00 + w + 1, v00 + 1, v00, v00 + w, v00 + w + 1])
			else:
				idx.append_array([v00, v00 + 1, v00 + w + 1, v00, v00 + w + 1, v00 + w])
	# торцы: веер от центра до кольца r - re (нормаль ±Y, планарный UV)
	var rr := r - re
	for s: float in [-1.0, 1.0]:
		var ny := Vector3(0, s, 0)
		var dv := Vector3(0, 0, s)
		var center := verts.size()
		verts.append(Vector3(0, s * hy, 0))
		norms.append(ny)
		uvs.append(Vector2(0.5, 0.5))
		_tan(tans, ny, Vector3.RIGHT, dv)
		for i in radial:
			var p := Vector3(rr * cs_tab[i], s * hy, rr * sn_tab[i])
			verts.append(p)
			norms.append(ny)
			uvs.append(Vector2(0.5, 0.5) + Vector2(p.x, p.z * s) / UV_M.x)
			_tan(tans, ny, Vector3.RIGHT, dv)
		var g := (verts[center + 1] - verts[center]).cross(verts[center + 2] - verts[center])
		var flip := g.dot(ny) * _front < 0.0
		for i in radial:
			var a := center + 1 + i
			var b := center + 1 + (i + 1) % radial
			if flip:
				idx.append_array([center, b, a])
			else:
				idx.append_array([center, a, b])
	return _commit(verts, norms, uvs, tans, idx)

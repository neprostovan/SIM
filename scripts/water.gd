extends Area3D
## Надземный бассейн с плавучестью: стенки + дно (StaticBody3D), поверхность воды с шейдером,
## объём воды (CollisionShape3D этой Area3D). Пол y=0 сплошной, поэтому бассейн стоит на полу:
## стенки высотой size.y (0.8), вода до size.y - FREEBOARD (0.6). Начало узла — центр дна на полу.
##
## Подключение (main.gd):
##   const Water := preload("res://scripts/water.gd")
##   var water: Area3D
##   # в _build_world, после decor.append_array(Playground.build(self)):
##   water = Water.new()
##   water.name = "Water"
##   add_child(water)
##   water.setup(Vector3(4, 0.8, 3))
##   water.position = Vector3(7, 0, 6) # свободно: снаружи x 4.85..9.15, z 4.35..7.65
##   decor.append(water.get_static())
##   # в set_ar(on, camera_bg) (water создаётся в _build_world, до любого вызова set_ar):
##   water.set_ar(on)
##
## Место (7, 0, 6) проверено по playground.gd: столы (-4,0,2) и (4.5,0,1) (z ≤ 1.5),
## горка/башня/полупайп/мишень/боулинг — все при z < 2.5 или x < -8; бортики на ±15;
## игрок ПК стартует в (0, 0.1, 3), стенка ящиков и мячи — около x 0, z -3..-1.5.
##
## Плотность воды игровая (WATER_DENSITY), «плотность тела» = масса / объём AABB меша "Mesh":
## ящик/доска/домино ~180, ломкий ящик ~47, мячи ~22, машинка ~170 — плавают;
## бомба ~430, гиря ~470, каменный цилиндр ~590 — тонут (массы — materials.gd).
## Шарик (gravity_scale < 0) и замороженные тела не трогаем.

const WATER_DENSITY := 300.0 ## кг/м³, подобрано под массы props.gd (настоящие 1000 держали бы и гирю)
const FREEBOARD := 0.2 ## м от уровня воды до верха стенок
const WALL_T := 0.15 ## толщина стенок
const FLOOR_T := 0.04 ## толщина дна
const LIN_DRAG := 3.0 ## 1/с при полном погружении
const ANG_DRAG := 2.5 ## 1/с при полном погружении (через грубый момент инерции m·r²)
const SPLASH_SPEED := 2.0 ## м/с — быстрее этого вход в воду даёт всплеск
const DEFAULT_R := 0.15
const WALL_COLOR := Color(0.96, 0.93, 0.86)
const BOTTOM_COLOR := Color(0.55, 0.78, 0.9)
const MAX_RIPPLES := 8
const RIPPLE_COOLDOWN := 0.3 ## с на тело между кольцами от движения
const RIPPLE_MOVE_SPEED := 0.8 ## м/с — движение у поверхности быстрее этого рисует кольцо
const SPLASH_TINT := Color(0.72, 0.9, 1.0)
const WATER_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, specular_schlick_ggx;
uniform vec3 deep : source_color = vec3(0.02, 0.17, 0.3);
uniform vec3 shallow : source_color = vec3(0.3, 0.74, 0.84);
uniform vec3 absorb = vec3(1.9, 0.75, 0.5); // 1/м по каналам — красный гаснет быстрее (только для цвета)
uniform vec2 half_size = vec2(2.0, 1.5); // полуразмеры зеркала воды (локально)
uniform float pool_depth = 0.56; // от поверхности до дна
uniform vec3 sun_dir = vec3(0.39, 0.67, 0.63); // к солнцу, мир (ставится один раз в _find_sun)
uniform float sparkle = 1.0;
uniform float wt = 0.0;
uniform vec4 ripples[8]; // xz центр (локально), время старта, сила
varying vec3 v_lp;
varying vec2 v_g;
void vertex() {
	vec2 p = VERTEX.xz;
	float t = TIME;
	vec2 d1 = vec2(0.94, 0.34);
	vec2 d2 = vec2(-0.5, 0.87);
	vec2 d3 = vec2(0.2, -0.98);
	float k1 = 3.1, k2 = 4.7, k3 = 6.3;
	float a1 = 0.010, a2 = 0.006, a3 = 0.003;
	float ph1 = dot(d1, p) * k1 + t * 1.5;
	float ph2 = dot(d2, p) * k2 + t * 1.9;
	float ph3 = dot(d3, p) * k3 + t * 2.4;
	float h = a1 * sin(ph1) + a2 * sin(ph2) + a3 * sin(ph3);
	vec2 g = d1 * (a1 * k1 * cos(ph1)) + d2 * (a2 * k2 * cos(ph2)) + d3 * (a3 * k3 * cos(ph3));
	// кольца: в вершинах только высота (сетка 0.125 м), наклон и пена — по пикселю
	for (int i = 0; i < 8; i++) {
		vec4 r = ripples[i];
		float age = wt - r.z;
		if (r.w > 0.0 && age > 0.0 && age < 2.0) {
			float dist = max(length(p - r.xy), 0.001);
			float x = dist - age * 0.9;
			h += sin(x * 28.0) * exp(-x * x * 40.0) * (1.0 - age * 0.5) * r.w * 0.035 / (1.0 + dist * 2.0);
		}
	}
	VERTEX.y += h;
	NORMAL = vec3(0.0, 1.0, 0.0);
	v_lp = VERTEX;
	v_g = g;
}
void fragment() {
	vec2 p = v_lp.xz;
	float t = TIME;
	// мелкие октавы поверх вершинных волн: три косинуса, разные направления и скорости
	vec2 g = v_g;
	g += vec2(0.71, 0.71) * (0.05 * cos(dot(vec2(0.71, 0.71), p) * 17.0 + t * 3.3));
	g += vec2(-0.87, 0.5) * (0.035 * cos(dot(vec2(-0.87, 0.5), p) * 23.0 - t * 2.7));
	g += vec2(0.26, -0.97) * (0.025 * cos(dot(vec2(0.26, -0.97), p) * 31.0 + t * 4.1));
	float foam = 0.0;
	for (int i = 0; i < 8; i++) {
		vec4 r = ripples[i];
		float age = wt - r.z;
		if (r.w > 0.0 && age > 0.0 && age < 2.0) {
			vec2 dv = p - r.xy;
			float dist = max(length(dv), 0.001);
			float x = dist - age * 0.9;
			float fade = (1.0 - age * 0.5) * r.w;
			// белое пятно в точке входа в первые полсекунды
			foam += exp(-dist * dist * 70.0) * max(1.0 - age * 1.8, 0.0) * r.w * 0.8;
			if (abs(x) < 0.4) { // дальше от фронта exp() уже ~0 — пропускаем
				float env = exp(-x * x * 40.0) * fade * 0.035 / (1.0 + dist * 2.0);
				float s = sin(x * 28.0);
				g += (28.0 * cos(x * 28.0) - 80.0 * x * s) * env * dv / dist;
				// пена: тонкое кольцо на гребне фронта, рваное по углу, гаснет с возрастом
				vec2 nd = dv / dist;
				float brk = 0.55 + 0.45 * sin(nd.x * 11.0 + r.z * 7.0) * cos(nd.y * 9.0 - r.z * 5.0);
				foam += exp(-x * x * 300.0) * fade * fade * brk * 0.9;
			}
		}
	}
	// пена у стенок: тонкая волнистая кромка
	vec2 ed = half_size - abs(p);
	float edge = min(ed.x, ed.y);
	float wob = 0.012 * sin(p.x * 13.0 + p.y * 11.0 + t * 1.7);
	foam += (1.0 - smoothstep(0.0, 0.05 + wob, edge)) * 0.45;
	foam = clamp(foam, 0.0, 1.0);

	vec3 nl = normalize(vec3(-g.x, 1.0, -g.y)); // локальная нормаль
	vec3 nw = normalize(mat3(MODEL_MATRIX) * nl);
	vec3 n = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	if (!FRONT_FACING) {
		n = -n;
	}
	NORMAL = n;
	float ndv = clamp(dot(n, VIEW), 0.0, 1.0);
	float fres = 0.02 + 0.98 * pow(1.0 - ndv, 5.0); // Шлик, F0 воды ≈ 0.02

	// «глубина» без DEPTH_TEXTURE: преломлённый луч до дна или стенки известного бассейна
	vec3 vw = (INV_VIEW_MATRIX * vec4(VIEW, 0.0)).xyz; // к камере, мир
	vec3 vl = normalize(transpose(mat3(MODEL_MATRIX)) * vw); // в локальные (масштаба у бассейна нет)
	float path = 2.5; // из-под воды смотрим сквозь толщу
	if (FRONT_FACING) {
		vec3 rd = refract(-vl, nl, 0.75);
		float tb = (pool_depth + v_lp.y) / max(-rd.y, 0.02);
		vec2 tw = (half_size - p * sign(rd.xz)) / max(abs(rd.xz), vec2(0.0001));
		path = min(tb, min(tw.x, tw.y));
	}
	vec3 tr = exp(-absorb * path);
	float tavg = dot(tr, vec3(0.3333));
	vec3 body = mix(deep, shallow, tr.g) * mix(vec3(1.0), vec3(0.85, 1.0, 1.05), tavg);

	// блёстки солнца: узкий лобовой отблеск по детальной нормали (свет сцены его размазывает)
	float gl = 0.0;
	if (FRONT_FACING) {
		float rs = max(dot(reflect(-vw, nw), sun_dir), 0.0);
		gl = pow(rs, 900.0) * 6.0 * sparkle;
	}
	ALBEDO = mix(body, vec3(0.92, 0.96, 1.0), foam);
	ALPHA = clamp(max(mix(1.0 - tavg * 0.85, 1.0, fres), foam) + min(gl, 1.0), 0.22, 0.97);
	EMISSION = vec3(gl) * (1.0 - foam);
	METALLIC = 0.0;
	ROUGHNESS = mix(0.03, 0.6, foam);
	SPECULAR = mix(0.6, 0.2, foam);
}
"""
const FLOOR_SHADER := """
shader_type spatial;
render_mode unshaded, cull_back;
uniform vec3 base : source_color = vec3(0.35, 0.62, 0.78);
uniform vec2 half_size = vec2(2.0, 1.5); // полуразмеры дна (локально)
varying vec3 wp;
varying vec2 lp;
void vertex() {
	wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	lp = VERTEX.xz;
}
float caus(vec2 p, float t) {
	vec2 q = p;
	q += 0.35 * vec2(sin(p.y * 2.3 + t * 0.9), cos(p.x * 2.1 - t * 0.8));
	float a = abs(sin(q.x * 3.7 + t * 0.6) + sin(q.y * 4.1 - t * 0.7));
	float b = abs(sin((q.x + q.y) * 3.1 - t * 0.5) + sin((q.x - q.y) * 3.3 + t * 0.4));
	return clamp(pow(1.0 - 0.25 * (a + b), 4.0), 0.0, 1.0);
}
void fragment() {
	float t = TIME;
	// два слоя разного масштаба и скорости: их пересечение даёт тонкую яркую «сетку»
	float c1 = caus(wp.xz, t);
	float c2 = caus(wp.xz * 1.37 + vec2(3.1, 1.7), t * 1.23);
	float c = clamp(0.45 * (c1 + c2) + 1.4 * c1 * c2, 0.0, 1.4);
	// лёгкая дисперсия без третьего слоя: красный ближе к первому, синий ко второму
	vec3 cc = vec3(0.75 * c + 0.25 * c1, c, 0.75 * c + 0.25 * c2);
	// затенение у стенок: угол дно/стенка и тень борта приглушают каустику
	vec2 ed = half_size - abs(lp);
	float ao = smoothstep(0.0, 0.3, min(ed.x, ed.y));
	// плитка 25 см: тонкие швы
	vec2 tq = abs(fract(lp * 4.0) - 0.5);
	float grout = smoothstep(0.465, 0.49, max(tq.x, tq.y)) * 0.12;
	ALBEDO = base * (0.7 + 0.3 * ao) * (1.0 - grout) * (0.82 + 0.35 * c) + cc * (0.28 * ao);
}
"""

var surface_y := 0.0 ## мировая высота поверхности (обновляется в _physics_process)
var _level := 0.6 ## уровень воды в локальных координатах
var _static: StaticBody3D
var _ar := false
var _mat: ShaderMaterial
var _rip := PackedVector4Array()
var _rip_i := 0
var _rip_dirty := false
## Всплески (частицы + звук) за один шаг физики: при массовом падении не больше MAX_SPLASHES.
const MAX_SPLASHES := 3
var _splash_frame := -1
var _splash_n := 0
var _last_rip := {} # instance_id -> время последнего кольца
## Тела в объёме воды по body_entered/exited — вместо get_overlapping_bodies() каждый шаг.
var _inside := {} # instance_id -> RigidBody3D


## Строит бассейн. size = (внутренняя длина по X, высота стенок, внутренняя ширина по Z).
func setup(size: Vector3) -> void:
	_level = size.y - FREEBOARD
	collision_layer = 0
	collision_mask = 1
	monitorable = false
	_build_walls(size)
	_build_surface(size)
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(size.x, _level - FLOOR_T, size.z)
	col.shape = box
	col.position = Vector3(0, FLOOR_T + (_level - FLOOR_T) * 0.5, 0)
	add_child(col)
	if not body_entered.is_connected(_on_body_entered):
		body_entered.connect(_on_body_entered)
	if not body_exited.is_connected(_on_body_exited):
		body_exited.connect(_on_body_exited)


## Статическое тело стенок и дна — для main.decor (в AR скрывается и отключает коллизию).
func get_static() -> StaticBody3D:
	return _static


## AR: прячем воду и отключаем плавучесть.
func set_ar(on: bool) -> void:
	_ar = on
	visible = not on
	set_deferred("monitoring", not on) # менять monitoring посреди шага физики нельзя
	set_physics_process(not on)
	set_process(not on)


func _process(_delta: float) -> void:
	if _mat:
		_mat.set_shader_parameter(&"wt", _now())
		if _rip_dirty: # массовое падение: один upload массива за кадр, а не на каждое тело
			_rip_dirty = false
			_mat.set_shader_parameter(&"ripples", _rip)


func _now() -> float:
	return Time.get_ticks_msec() * 0.001


## Кольцо ряби (8 слотов по кругу); центр переводится в локальные xz бассейна.
func _add_ripple(world_pos: Vector3, strength: float) -> void:
	if _mat == null:
		return
	var lp := to_local(world_pos)
	_rip[_rip_i] = Vector4(lp.x, lp.z, _now(), strength)
	_rip_i = (_rip_i + 1) % MAX_RIPPLES
	_rip_dirty = true


func _physics_process(_delta: float) -> void:
	surface_y = global_position.y + _level
	if _inside.is_empty():
		return
	var now := _now()
	var g: float = PhysicsServer3D.area_get_param(get_world_3d().space, PhysicsServer3D.AREA_PARAM_GRAVITY) # учитывает main.toggle_gravity
	for n: Variant in _inside.values():
		if not is_instance_valid(n):
			continue
		var b := n as RigidBody3D
		if b.freeze or b.gravity_scale < 0.0:
			continue
		var rv := _body_rv(b)
		var r := rv.x
		var d := surface_y - b.global_position.y
		if d <= -r:
			continue
		var frac := clampf((d + r) / (2.0 * r), 0.0, 1.0)
		if absf(d) < r * 1.2:
			var sp := b.linear_velocity.length()
			if sp > RIPPLE_MOVE_SPEED:
				var id := b.get_instance_id()
				if now - float(_last_rip.get(id, -10.0)) >= RIPPLE_COOLDOWN:
					_last_rip[id] = now
					_add_ripple(b.global_position, clampf(sp / 4.0, 0.3, 1.0))
		# Архимед: ρ_воды · V_погруж · g (масса уже «внутри» — сила не зависит от плотности тела,
		# а итог «тонет/плывёт» решает отношение WATER_DENSITY к масса/объём)
		var lift := WATER_DENSITY * rv.y * frac * g * b.gravity_scale
		b.apply_central_force(Vector3.UP * lift - b.linear_velocity * (b.mass * LIN_DRAG * frac))
		b.apply_torque(-b.angular_velocity * (b.mass * r * r * ANG_DRAG * frac))


func _on_body_exited(n: Node3D) -> void:
	_inside.erase(n.get_instance_id())
	_last_rip.erase(n.get_instance_id())


## Всплеск при быстром входе в воду (+ учёт тела в _inside).
func _on_body_entered(n: Node3D) -> void:
	var b := n as RigidBody3D
	if b == null:
		return
	_inside[b.get_instance_id()] = b
	if _ar:
		return
	var speed := b.linear_velocity.length()
	var pos := Vector3(b.global_position.x, global_position.y + _level, b.global_position.z)
	_last_rip[b.get_instance_id()] = _now()
	_add_ripple(pos, clampf(speed / 4.0, 0.4, 1.0))
	if speed <= SPLASH_SPEED:
		return
	var frame := Engine.get_physics_frames()
	if frame != _splash_frame:
		_splash_frame = frame
		_splash_n = 0
	_splash_n += 1
	if _splash_n > MAX_SPLASHES:
		return
	var k := clampf(speed / 8.0, 0.2, 1.0)
	var fx = get_tree().get_first_node_in_group("fx") # без типа: методы fx.gd/sfx.gd
	if fx:
		fx.burst("dust", pos, Vector3.UP, k, SPLASH_TINT)
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("ball", pos, k)


## (r, объём) тела по AABB меша "Mesh"; кэшируется в meta.
func _body_rv(b: RigidBody3D) -> Vector2:
	if b.has_meta("water_rv"):
		return b.get_meta("water_rv")
	var rv := Vector2(DEFAULT_R, pow(DEFAULT_R * 2.0, 3.0))
	var mi := b.get_node_or_null("Mesh") as MeshInstance3D
	if mi and mi.mesh:
		var s := mi.mesh.get_aabb().size * mi.transform.basis.get_scale().abs()
		# средний полуразмер: не зависит от поворота (для плоской доски/машинки не завышает r)
		rv = Vector2(maxf((s.x + s.y + s.z) / 6.0, 0.03), maxf(s.x * s.y * s.z, 0.0005))
	b.set_meta("water_rv", rv)
	return rv


# --- Построение ---

## Направление на солнце для блёсток — один раз (солнце в main.gd статично).
## Нет солнца — блёстки выключены, остаются обычные блики освещения.
func _find_sun() -> void:
	if _mat == null or not is_inside_tree():
		return
	var sun: DirectionalLight3D = null
	var scene := get_tree().current_scene
	for n: Node in [get_parent(), scene]:
		if n and n.get("sun") is DirectionalLight3D:
			sun = n.get("sun")
			break
	if sun == null:
		_mat.set_shader_parameter(&"sparkle", 0.0)
		return
	_mat.set_shader_parameter(&"sun_dir", sun.global_transform.basis.z.normalized()) # свет идёт по -Z
	_mat.set_shader_parameter(&"sparkle", clampf(sun.light_energy, 0.0, 1.5) if sun.visible else 0.0)


func _build_walls(size: Vector3) -> void:
	_static = StaticBody3D.new()
	_static.name = "PoolWalls"
	add_child(_static)
	var wall := StandardMaterial3D.new()
	wall.albedo_color = WALL_COLOR
	wall.roughness = 0.8
	var fsh := Shader.new()
	fsh.code = FLOOR_SHADER
	var bottom := ShaderMaterial.new()
	bottom.shader = fsh
	bottom.set_shader_parameter(&"half_size", Vector2(size.x, size.z) * 0.5)
	var h := size.y
	var ox := size.x * 0.5 + WALL_T * 0.5
	var oz := size.z * 0.5 + WALL_T * 0.5
	var long_x := size.x + WALL_T * 2.0
	_part(Vector3(long_x, h, WALL_T), Vector3(0, h * 0.5, -oz), wall)
	_part(Vector3(long_x, h, WALL_T), Vector3(0, h * 0.5, oz), wall)
	_part(Vector3(WALL_T, h, size.z), Vector3(-ox, h * 0.5, 0), wall)
	_part(Vector3(WALL_T, h, size.z), Vector3(ox, h * 0.5, 0), wall)
	_part(Vector3(size.x, FLOOR_T, size.z), Vector3(0, FLOOR_T * 0.5, 0), bottom)


func _part(size: Vector3, pos: Vector3, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	_static.add_child(mi)
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	col.shape = shape
	col.position = pos
	_static.add_child(col)


func _build_surface(size: Vector3) -> void:
	var mi := MeshInstance3D.new()
	mi.name = "Surface"
	var pm := PlaneMesh.new()
	pm.size = Vector2(size.x, size.z)
	pm.subdivide_width = clampi(int(size.x * 8.0), 8, 32)
	pm.subdivide_depth = clampi(int(size.z * 8.0), 8, 32)
	mi.mesh = pm
	var sh := Shader.new()
	sh.code = WATER_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = sh
	_rip.resize(MAX_RIPPLES)
	_rip.fill(Vector4(0, 0, -100.0, 0))
	mat.set_shader_parameter(&"ripples", _rip)
	# геометрия бассейна для «глубины» по лучу и пены у стенок — один раз, не каждый кадр
	mat.set_shader_parameter(&"half_size", Vector2(size.x, size.z) * 0.5)
	mat.set_shader_parameter(&"pool_depth", _level - FLOOR_T)
	_mat = mat
	_find_sun.call_deferred() # солнце main.gd может появиться позже setup()
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.position = Vector3(0, _level, 0)
	add_child(mi)

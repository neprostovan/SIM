extends RigidBody3D
## Стеклянные предметы: бутылка ("bottle") и оконное стекло в раме ("pane").
## От сильного удара или взрыва бомбы разбиваются на 8–14 треугольных осколков (как breakable.gd).
## Меш, рама и формы столкновения строятся в setup(kind) — его зовут ДО add_child.
##
## Подключение (props.gd):
##   1) рядом с BREAKABLE:
##        const GLASS := preload("res://scripts/glass.gd")
##   2) KINDS: вставить "bottle", "pane" после "crate" (до составных конструкций):
##        ["box", "ball", "cylinder", "plank", "bouncy", "heavy", "bomb", "crate", "bottle", "pane", "ragdoll", "car", "balloon", "seesaw", "fan"]
##      NAMES: добавить
##        "bottle": "Бутылка",
##        "pane": "Стекло",
##   3) в spawn() сразу после ветки if kind == "crate": ... return crate
##        if kind == "bottle" or kind == "pane": # стекло строит меш и форму само
##            var glass: RigidBody3D = GLASS.new()
##            glass.setup(kind)
##            glass.transform = Transform3D(basis, pos)
##            parent.add_child(glass)
##            var gs = parent.get_tree().get_first_node_in_group("sfx")
##            if gs:
##                gs.attach(glass, "metal") # звонкий удар (отдельного звука стекла в sfx нет)
##            return glass
##      (группу "props", meta "kind", массу ставит сам; save_load.gd восстановит через Props.spawn.)
##
## Меш стекла — НЕ "Mesh": материал общий на вид, а tools.gd/xr_player.gd меняют emission
## материала "Mesh" (подсветили бы все бутылки сразу). Поэтому у бутылки нет подсветки/сохранения цвета,
## размеры для water.gd — в meta "water_rv". У стекла "Mesh" — деревянная рама (свой материал).
##
## Прозрачность (Mobile): свой шейдер GLASS_SHADER — blend_mix, depth_draw_opaque (без записи глубины),
## cull back; без SCREEN_TEXTURE/DEPTH_TEXTURE (дорого на Quest): френель, кромки и блик — чистая арифметика. Объекты сортируются по расстоянию целиком, а меши выпуклые (у бутылки внутренние торцы
## частей вырезаны) — с отсечением задних граней самопересечений нет. DEPTH_DRAW_ALWAYS не берём:
## стекло писало бы глубину и «съедало» пыль/осколки, нарисованные позже за ним.
## Тени: стекло не отбрасывает (непрозрачная тень от прозрачного выглядит неправильно), рама — да.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const BOTTLE := "bottle"
const PANE := "pane"
## Пороги, Н·с за шаг (≈ m·Δv). Массы ближе к реальным, чем у Materials ×0.3: иначе 0.14-кг бутылке
## нужен удар 20+ м/с. Бутылка 0.45 кг (плавает, как закрытая пустая): порог 2.0 ≈ падение с ~1 м на пол.
## Стекло 0.8×0.6×0.01 (Materials-масштаб: 3.6 кг) + рама ≈ 4 кг: порог 5.0 ≈ Δv 1.2 м/с —
## плашмя с 10 см, опрокидывание с ребра, мяч в 8+ м/с.
const BOTTLE_MASS := 0.45
const BOTTLE_BREAK := 2.0
const PANE_BREAK := 5.0
const BLAST_DV := 2.0 # м/с — скачок скорости от бомбы (стекло ломается дальше от бомбы, чем ящик)
const BLAST_WINDOW := 3
const GRACE := 0.6 # с физического времени после появления — не бьётся (см. breakable.gd)
const SHARD_LIFETIME := 6.0
const SHARD_FADE := 0.5
const SHARD_SPREAD := 1.2 # м/с случайного разброса
const SHARD_SIZES: Array[float] = [0.035, 0.06, 0.1] # три формы осколков
const SHARD_THICK := 0.006 # толщина меша осколка
const SHARD_COL_THICK := 0.012 # толщина формы (тоньше — проваливаются сквозь пол без CCD)

## Бутылка: корпус + плечо + горлышко, низ в -0.15, верх в +0.15
const B_R := 0.038
const B_BODY_H := 0.19
const B_SHOULDER_H := 0.045
const B_NECK_R := 0.014
const B_NECK_TOP_R := 0.013
const B_NECK_H := 0.065
## Стекло в раме
const P_SIZE := Vector3(0.8, 0.6, 0.01)
const P_FRAME_W := 0.03
const P_FRAME_D := 0.025
const FRAME_COLOR := Color(0.36, 0.25, 0.15)

## Стекло: френелевская прозрачность (в лоб почти прозрачно, к краям силуэта — плотнее и отражает),
## «толщина» (кромка у рамы, дно и венчик бутылки, грани скола осколков) — зеленее и плотнее,
## студийная полоса блика на изогнутом стекле. Сэмплов текстур нет.
const GLASS_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx;
uniform vec3 tint : source_color = vec3(0.85, 0.95, 1.0);
uniform vec3 edge_tint : source_color = vec3(0.4, 0.66, 0.56); // цвет толстого стекла (оксид железа)
uniform float base_alpha = 0.1; // в лоб
uniform float rim_alpha = 0.75; // по краю силуэта
uniform float rough = 0.05;
uniform vec2 pane_half = vec2(0.0); // > 0 — стекло в раме: полуразмеры, кромка вдоль рамы
uniform float bottle = 0.0; // 1 — толстое дно и венчик бутылки
uniform float chips = 0.0; // 1 — осколок: светлые грани скола
uniform float streak = 0.0; // сила вертикальной полосы блика (изогнутое стекло)
varying vec3 v_lp;
varying vec3 v_ln;
void vertex() {
	v_lp = VERTEX;
	v_ln = NORMAL;
}
void fragment() {
	float ndv = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float fres = 0.04 + 0.96 * pow(1.0 - ndv, 5.0); // Шлик, F0 стекла ≈ 0.04
	float thick = 0.0;
	if (pane_half.x > 0.0) {
		vec2 ed = pane_half - abs(v_lp.xy);
		thick = (1.0 - smoothstep(0.0, 0.03, min(ed.x, ed.y))) * 0.8;
	}
	if (bottle > 0.0) {
		thick = max(1.0 - smoothstep(-0.15, -0.128, v_lp.y), smoothstep(0.138, 0.15, v_lp.y));
	}
	if (chips > 0.0) {
		thick = max(thick, 1.0 - abs(normalize(v_ln).z)); // торцы призмы — «зелёный» скол
	}
	// вертикальный световой короб, отражённый в цилиндре: полоса по x нормали в пространстве вида
	float st = 0.0;
	if (streak > 0.0) {
		float sx = NORMAL.x;
		st = (smoothstep(0.38, 0.48, sx) * (1.0 - smoothstep(0.56, 0.68, sx))
			+ 0.5 * smoothstep(-0.62, -0.55, sx) * (1.0 - smoothstep(-0.5, -0.44, sx))) * streak;
	}
	vec3 col = mix(tint, edge_tint, thick);
	ALBEDO = col * (1.0 - 0.3 * fres); // на краях виден не цвет, а отражение
	METALLIC = 0.0;
	ROUGHNESS = rough;
	SPECULAR = 0.9; // яркие блики/отражения неба при почти прозрачном albedo
	EMISSION = mix(vec3(1.0), col, 0.25) * (st * 0.45);
	RIM = 0.25;
	RIM_TINT = 0.6;
	ALPHA = clamp(max(mix(base_alpha, rim_alpha, fres), thick * 0.65) + st * 0.35, 0.0, 0.95);
}
"""

## Хук для bomb.gd: она пишет сюда min(fuse, 0.15). Само стекло не взрывается.
var fuse := INF:
	set = _set_fuse
var kind := BOTTLE

var _age := 0.0
var _broken := false
var _blast_steps := 0
var _prev_vel := Vector3.ZERO
var _threshold := BOTTLE_BREAK

## Общие ресурсы на все экземпляры
static var _mats := {} # вид -> материал стекла
static var _shard_mats := {} # вид -> материал осколков (чуть плотнее, иначе их не видно)
static var _shader: Shader
static var _bottle_mesh: ArrayMesh
static var _bottle_shapes: Array[CylinderShape3D] = []
static var _pane_mesh: BoxMesh
static var _frame_mesh: ArrayMesh
static var _pane_shape: BoxShape3D
static var _phys: PhysicsMaterial
static var _shard_meshes: Array[ArrayMesh] = []
static var _shard_shapes: Array[BoxShape3D] = []


func setup(k: String) -> void:
	kind = PANE if k == PANE else BOTTLE
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 4
	var glass := MeshInstance3D.new()
	glass.name = "Glass"
	glass.layers = Materials.PROP_LAYERS
	glass.material_override = _glass_mat(kind)
	if kind == BOTTLE:
		Materials.setup_body(self, Materials.STONE, 0.0, 1.0, true)
		mass = BOTTLE_MASS
		_threshold = BOTTLE_BREAK
		glass.mesh = _get_bottle_mesh()
		Materials.lod(glass, Materials.RANGE_SMALL, false)
		add_child(glass)
		var shapes := _get_bottle_shapes()
		var body_col := CollisionShape3D.new()
		body_col.shape = shapes[0]
		body_col.position.y = -0.15 + B_BODY_H * 0.5
		add_child(body_col)
		var neck_col := CollisionShape3D.new()
		neck_col.shape = shapes[1]
		var neck_bottom := -0.15 + B_BODY_H
		neck_col.position.y = (neck_bottom + 0.15) * 0.5
		add_child(neck_col)
		set_meta("water_rv", Vector2((B_R * 4.0 + 0.3) / 6.0, B_R * B_R * 4.0 * 0.3))
	else:
		Materials.setup_body(self, Materials.STONE)
		var frame_vol := 2.0 * (P_SIZE.x + 2.0 * P_FRAME_W) * P_FRAME_W * P_FRAME_D + 2.0 * P_SIZE.y * P_FRAME_W * P_FRAME_D
		mass = Materials.mass(Materials.STONE, P_SIZE.x * P_SIZE.y * P_SIZE.z) + Materials.mass(Materials.WOOD, frame_vol)
		_threshold = PANE_BREAK
		glass.mesh = _get_pane_mesh()
		Materials.lod(glass, Materials.RANGE_MEDIUM, false)
		add_child(glass)
		var frame := MeshInstance3D.new()
		frame.name = "Mesh" # рама: свой материал — её подсвечивают tools/xr, цвет сохраняет save_load
		frame.layers = Materials.PROP_LAYERS
		frame.mesh = _get_frame_mesh()
		frame.material_override = Materials.material(Materials.WOOD, FRAME_COLOR)
		Materials.lod(frame, Materials.RANGE_MEDIUM)
		add_child(frame)
		var col := CollisionShape3D.new()
		col.shape = _get_pane_shape()
		add_child(col)
		# для water.gd: реальный объём стекла + рамы (по AABB рамы «Mesh» — 0.014 м³, стекло всплывало бы)
		var outer := Vector3(P_SIZE.x + 2.0 * P_FRAME_W, P_SIZE.y + 2.0 * P_FRAME_W, P_FRAME_D)
		set_meta("water_rv", Vector2((outer.x + outer.y + outer.z) / 6.0, P_SIZE.x * P_SIZE.y * P_SIZE.z + frame_vol))
	physics_material_override = _get_phys()


func _ready() -> void:
	add_to_group("props")
	set_meta("kind", kind)
	_prev_vel = linear_velocity
	# sfx.attach() после add_child ставит max_contacts_reported = 2 — возвращаем 4 после него
	set_deferred("max_contacts_reported", 4)


func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	var v := state.linear_velocity
	var dv := (v - _prev_vel).length()
	_prev_vel = v
	var blast := _blast_steps > 0
	if blast:
		_blast_steps -= 1
	_age += state.step
	if _broken or freeze or _age < GRACE:
		return
	var impulse := 0.0
	for i in state.get_contact_count():
		impulse += state.get_contact_impulse(i).length()
	if impulse > _threshold or (blast and dv > BLAST_DV):
		_broken = true
		_shatter.call_deferred(v, state.angular_velocity)


# --- API ---

## Разбить сейчас (осколки наследуют текущую скорость).
func smash() -> void:
	if _broken or not is_inside_tree():
		return
	_broken = true
	load("res://scripts/missions.gd").report(get_tree(), "destroy", 1)
	var _mm = get_tree().get_first_node_in_group("memes")
	if _mm:
		_mm.play_at("probitie", global_position) # «есть пробитие»
	_shatter(linear_velocity, angular_velocity)


## Для bomb.gd (has_method("explode")) — то же, что smash().
func explode() -> void:
	smash()


# --- Внутреннее ---

func _set_fuse(value: float) -> void:
	if value < INF:
		# bomb.gd пишет 0.15 + задержка волны, а импульс (fx.queue_impulse) приходит через «задержку»
		# шагов — окно должно её покрыть, иначе дальнее стекло не почувствует взрыв
		_blast_steps = maxi(_blast_steps, BLAST_WINDOW + ceili(value * Engine.physics_ticks_per_second))
	fuse = INF


func _shatter(lin: Vector3, ang: Vector3) -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	var parent := get_parent()
	var xf := global_transform
	var pos := xf.origin
	var n := randi_range(8, 14)
	# лимит main.max_props: осколки — тоже "props"; при переполнении (цепочка бомб по бутылкам) — меньше
	var scene := get_tree().current_scene
	var cap: Variant = scene.get("max_props") if scene else null
	if typeof(cap) == TYPE_INT:
		n = clampi(int(cap) - get_tree().get_node_count_in_group("props") + 1, 3, n)
	var mat: ShaderMaterial = _get_shard_mat(kind)
	if kind == BOTTLE:
		# по кольцам вдоль корпуса, на поверхности цилиндра; осколок лежит в касательной плоскости
		for i in n:
			var a := TAU * (float(i) + randf_range(-0.3, 0.3)) / float(n) * 2.0
			var y := lerpf(-0.12, 0.12, (float(i) + 0.5) / float(n))
			var out := Vector3(cos(a), 0.0, sin(a))
			var local := out * B_R * 0.8 + Vector3(0, y, 0)
			# Z осколка (толщина) — по нормали поверхности, Y — вдоль бутылки
			var b := Basis(Vector3.UP.cross(out), Vector3.UP, out).rotated(out, randf_range(-PI, PI))
			_spawn_one(parent, xf, local, b, out, randi() % 2, lin, ang, mat)
	else:
		# сетка 4×3 ячеек по плоскости стекла: по осколку в ячейку, лишние — на соседних
		var cells: Array[int] = []
		for c in 12:
			cells.append(c)
		cells.shuffle()
		for i in n:
			var c := cells[i % 12]
			var cx := (float(c % 4) + 0.5) / 4.0 - 0.5
			var cy := (floorf(c / 4.0) + 0.5) / 3.0 - 0.5
			var local := Vector3(cx * P_SIZE.x, cy * P_SIZE.y, 0.0)
			if i >= 12:
				local += Vector3(randf_range(-0.05, 0.05), randf_range(-0.05, 0.05), 0.02)
			var b := Basis(Vector3.BACK, randf_range(-PI, PI))
			var side := 1.0 if randf() < 0.5 else -1.0
			_spawn_one(parent, xf, local, b, Vector3(0, 0, side), 1 + randi() % 2, lin, ang, mat)
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("glass", pos, 1.0) # звон разбитого стекла
	var fx = get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("dust", pos, Vector3.UP, 0.6, Color(1, 1, 1, 1))
	remove_from_group("props")
	queue_free()


func _spawn_one(parent: Node, xf: Transform3D, local: Vector3, b: Basis, out: Vector3, size_i: int,
		lin: Vector3, ang: Vector3, mat: ShaderMaterial) -> void:
	var world_off := xf.basis * local
	var vel := lin + ang.cross(world_off) + xf.basis * out * randf_range(0.3, 1.2)
	vel += Vector3(randf_range(-1, 1), randf_range(0, 1), randf_range(-1, 1)) * SHARD_SPREAD
	_spawn_shard(parent, Transform3D(xf.basis * b, xf.origin + world_off), size_i, vel, ang, mat)


func _spawn_shard(parent: Node, t: Transform3D, size_i: int, vel: Vector3, ang: Vector3, mat: ShaderMaterial) -> void:
	_ensure_shards()
	var s := SHARD_SIZES[size_i]
	var shard := RigidBody3D.new()
	shard.add_to_group("props") # без meta "kind" — save_load.gd осколки не сохраняет
	Materials.setup_body(shard, Materials.STONE, s * s * 0.5 * SHARD_THICK)
	shard.physics_material_override = _get_phys()
	shard.set_meta("water_rv", Vector2((s * 2.0 + SHARD_THICK) / 6.0, s * s * SHARD_THICK))
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = _shard_meshes[size_i]
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_SMALL, false)
	shard.add_child(mi)
	var col := CollisionShape3D.new()
	col.shape = _shard_shapes[size_i]
	shard.add_child(col)
	shard.transform = t
	shard.linear_velocity = vel
	shard.angular_velocity = ang + Vector3(randf_range(-8, 8), randf_range(-8, 8), randf_range(-8, 8))
	parent.add_child(shard)
	var tw := shard.create_tween()
	tw.tween_interval(SHARD_LIFETIME - SHARD_FADE)
	tw.tween_property(mi, "scale", Vector3.ONE * 0.01, SHARD_FADE)
	tw.tween_callback(shard.queue_free)


static func _glass_mat(k: String) -> ShaderMaterial:
	if not _mats.has(k):
		_mats[k] = _make_glass(k, false)
	return _mats[k]


static func _get_shard_mat(k: String) -> ShaderMaterial:
	if not _shard_mats.has(k):
		_shard_mats[k] = _make_glass(k, true)
	return _shard_mats[k]


## Один шейдер на всё стекло, отличия — в параметрах материала (материалов всего 4).
static func _make_glass(k: String, shard: bool) -> ShaderMaterial:
	if _shader == null:
		_shader = Shader.new()
		_shader.code = GLASS_SHADER
	var m := ShaderMaterial.new()
	m.shader = _shader
	if k == BOTTLE:
		# бутылочное зелёное: плотнее оконного, толстое стекло почти бутылочно-тёмное
		m.set_shader_parameter(&"tint", Color(0.5, 0.84, 0.5))
		m.set_shader_parameter(&"edge_tint", Color(0.16, 0.42, 0.2))
		m.set_shader_parameter(&"base_alpha", 0.4 if shard else 0.26)
		m.set_shader_parameter(&"rim_alpha", 0.85)
		m.set_shader_parameter(&"rough", 0.04)
		m.set_shader_parameter(&"bottle", 0.0 if shard else 1.0)
		m.set_shader_parameter(&"streak", 0.6 if shard else 1.0)
	else:
		# оконное: в лоб почти невидимо, лёгкая голубизна, кромка у рамы зеленеет
		m.set_shader_parameter(&"tint", Color(0.85, 0.95, 1.0))
		m.set_shader_parameter(&"edge_tint", Color(0.42, 0.68, 0.58))
		m.set_shader_parameter(&"base_alpha", 0.32 if shard else 0.09)
		m.set_shader_parameter(&"rim_alpha", 0.8 if shard else 0.7)
		m.set_shader_parameter(&"rough", 0.07)
		m.set_shader_parameter(&"pane_half", Vector2.ZERO if shard else Vector2(P_SIZE.x, P_SIZE.y) * 0.5)
		m.set_shader_parameter(&"streak", 0.6 if shard else 0.0) # плоскому стеклу полоса не к лицу: вспыхивало бы целиком
	m.set_shader_parameter(&"chips", 1.0 if shard else 0.0)
	return m


static func _get_phys() -> PhysicsMaterial:
	if _phys == null:
		_phys = PhysicsMaterial.new()
		_phys.friction = 0.45
		_phys.bounce = 0.1
	return _phys


## Бутылка одним мешем: три CylinderMesh (Meshes.cylinder, radial 12) без внутренних торцов на стыках —
## иначе сквозь прозрачное стекло видны «перегородки».
static func _get_bottle_mesh() -> ArrayMesh:
	if _bottle_mesh:
		return _bottle_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var y0 := -0.15
	_append_part(st, Meshes.cylinder(B_R, B_R, B_BODY_H, 12), y0 + B_BODY_H * 0.5, false, true)
	y0 += B_BODY_H
	_append_part(st, Meshes.cylinder(B_NECK_R, B_R, B_SHOULDER_H, 12), y0 + B_SHOULDER_H * 0.5, true, true)
	y0 += B_SHOULDER_H
	_append_part(st, Meshes.cylinder(B_NECK_TOP_R, B_NECK_R, B_NECK_H, 12), y0 + B_NECK_H * 0.5, true, false)
	_bottle_mesh = st.commit()
	return _bottle_mesh


## Треугольники CylinderMesh со сдвигом по Y; skip_bottom/skip_top — выбросить нижний/верхний торец.
static func _append_part(st: SurfaceTool, cm: CylinderMesh, dy: float, skip_bottom: bool, skip_top: bool) -> void:
	var a := cm.get_mesh_arrays()
	var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var nn: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
	var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX]
	for t in range(0, idx.size(), 3):
		var ny := nn[idx[t]].y
		if (skip_top and ny > 0.999) or (skip_bottom and ny < -0.999):
			continue
		for j in 3:
			var i := idx[t + j]
			st.set_normal(nn[i])
			st.set_uv(uv[i])
			st.add_vertex(v[i] + Vector3(0, dy, 0))


static func _get_bottle_shapes() -> Array[CylinderShape3D]:
	if _bottle_shapes.is_empty():
		var body := CylinderShape3D.new()
		body.radius = B_R
		body.height = B_BODY_H
		var neck := CylinderShape3D.new()
		neck.radius = (B_R + B_NECK_R) * 0.5 # плечо + горлышко одной формой
		neck.height = 0.3 - B_BODY_H
		_bottle_shapes = [body, neck]
	return _bottle_shapes


static func _get_pane_mesh() -> BoxMesh:
	if _pane_mesh == null:
		_pane_mesh = BoxMesh.new()
		_pane_mesh.size = P_SIZE
	return _pane_mesh


## Рама: 4 бруска одним мешем (один draw call).
static func _get_frame_mesh() -> ArrayMesh:
	if _frame_mesh:
		return _frame_mesh
	var st := SurfaceTool.new()
	var outer_x := P_SIZE.x + 2.0 * P_FRAME_W
	var hb := BoxMesh.new()
	hb.size = Vector3(outer_x, P_FRAME_W, P_FRAME_D)
	var vb := BoxMesh.new()
	vb.size = Vector3(P_FRAME_W, P_SIZE.y, P_FRAME_D)
	var oy := (P_SIZE.y + P_FRAME_W) * 0.5
	var ox := (P_SIZE.x + P_FRAME_W) * 0.5
	for s in [-1.0, 1.0]:
		st.append_from(hb, 0, Transform3D(Basis(), Vector3(0, s * oy, 0)))
		st.append_from(vb, 0, Transform3D(Basis(), Vector3(s * ox, 0, 0)))
	_frame_mesh = st.commit()
	return _frame_mesh


static func _get_pane_shape() -> BoxShape3D:
	if _pane_shape == null:
		_pane_shape = BoxShape3D.new()
		_pane_shape.size = Vector3(P_SIZE.x + 2.0 * P_FRAME_W, P_SIZE.y + 2.0 * P_FRAME_W, P_FRAME_D)
	return _pane_shape


## Осколок — тонкая треугольная призма (общий меш на каждую из трёх форм) и маленький BoxShape3D.
static func _ensure_shards() -> void:
	if not _shard_meshes.is_empty():
		return
	for s in SHARD_SIZES:
		var p: Array[Vector2] = [Vector2(0.0, 0.6) * s, Vector2(-0.5, -0.4) * s, Vector2(0.55, -0.3) * s]
		var h := SHARD_THICK * 0.5
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		var f := [Vector3(p[0].x, p[0].y, h), Vector3(p[1].x, p[1].y, h), Vector3(p[2].x, p[2].y, h)]
		var bk := [Vector3(p[0].x, p[0].y, -h), Vector3(p[1].x, p[1].y, -h), Vector3(p[2].x, p[2].y, -h)]
		_tri(st, f[0], f[1], f[2], Vector3.BACK)
		_tri(st, bk[0], bk[1], bk[2], Vector3.FORWARD)
		for i in 3:
			var j := (i + 1) % 3
			var e: Vector2 = p[j] - p[i]
			var n := Vector3(e.y, -e.x, 0.0).normalized()
			if n.dot(Vector3(p[i].x, p[i].y, 0.0)) < 0.0:
				n = -n
			_tri(st, f[i], f[j], bk[j], n)
			_tri(st, f[i], bk[j], bk[i], n)
		_shard_meshes.append(st.commit())
		var bs := BoxShape3D.new()
		bs.size = Vector3(s * 0.75, s * 0.7, SHARD_COL_THICK)
		_shard_shapes.append(bs)


## Треугольник с плоской нормалью n; порядок вершин — лицевой по соглашению Godot
## (по часовой при взгляде с лицевой стороны), независимо от порядка аргументов.
static func _tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, n: Vector3) -> void:
	if (b - a).cross(c - a).dot(n) > 0.0:
		var tmp := b
		b = c
		c = tmp
	for v in [a, b, c]:
		st.set_normal(n)
		st.add_vertex(v)

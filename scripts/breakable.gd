extends RigidBody3D
## Разрушаемый деревянный ящик: от сильного удара или взрыва бомбы разлетается на доски.
## Меш ("Mesh"), каркас из реек ("Frame") и форма столкновения строятся в _init,
## поэтому props.gd не должен собирать для него меш/форму сам.
##
## Подключение (props.gd):
##   1) рядом с BOMB_SCRIPT:
##        const BREAKABLE := preload("res://scripts/breakable.gd")
##   2) KINDS: вставить "crate" перед "ragdoll" (последние четыре — составные конструкции):
##        ["box", "ball", "cylinder", "plank", "bouncy", "heavy", "bomb", "crate", "ragdoll", "car", "balloon", "seesaw"]
##      NAMES: добавить "crate": "Ломкий ящик",
##   3) в spawn() самой первой строкой тела функции (до var body := ...):
##        if kind == "crate":
##            var crate: RigidBody3D = BREAKABLE.new()
##            crate.transform = Transform3D(basis, pos)
##            parent.add_child(crate)
##            var crate_sfx = parent.get_tree().get_first_node_in_group("sfx")
##            if crate_sfx:
##                crate_sfx.attach(crate, "wood")
##            return crate
##      (группу "props", meta "kind" = "crate", массу и continuous_cd ящик ставит сам;
##       save_load.gd сохранит/восстановит его как обычный предмет через Props.spawn.)
##
## Как ловится удар:
##   - столкновения: сумма state.get_contact_impulse(i) за шаг > BREAK_IMPULSE;
##   - бомба: bomb.gd для тел с методом explode() ставит fuse = 0.15 (цепная реакция) и
##     делает apply_central_impulse. Сеттер fuse открывает «окно взрыва» на несколько шагов,
##     в течение которого скачок linear_velocity > BLAST_DV ломает ящик. Вне окна скачок
##     скорости не учитывается: хват (grab.gd) и бросок задают скорость напрямую.
##   - explode() / smash() — сломать вручную.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const SIZE := 0.4
const FILL := 0.26 # полый: стенки ~2 см -> 3.0 кг (Materials.mass, дерево) — порог BREAK_IMPULSE подобран под эту массу
const BREAK_IMPULSE := 8.0 # Н·с за шаг: ~падение с 0.5 м или удар летящего предмета
const BLAST_DV := 3.0 # м/с — скачок скорости от бомбы (POWER 14 · k), ≈ ближе 3 м от бомбы
const BLAST_WINDOW := 3 # шагов физики после сигнала бомбы
## Первые 0.6 с физического времени после появления не ломается. Считаем шаги физики, а не часы:
## фриз кадра при спавне раньше «съедал» защиту, и ящики, упавшие с 1.5 м, ломались через раз.
const GRACE := 0.6
const SHARD_LIFETIME := 8.0
const SHARD_FADE := 0.6
const SHARD_SPREAD := 1.5 # м/с случайного разброса обломков
const LIGHT := Color(0.78, 0.58, 0.36)
const DARK := Color(0.45, 0.3, 0.17)

## Хук для bomb.gd: она пишет сюда min(fuse, 0.15). Сам ящик не взрывается.
var fuse := INF:
	set = _set_fuse

var _age := 0.0 # с, сумма шагов физики с появления
var _broken := false
var _blast_steps := 0
var _prev_vel := Vector3.ZERO

## Общие ресурсы на все ящики: каркас (материалы досок — общие, из Materials)
static var _frame_mesh: ArrayMesh
static var _dark_mat: StandardMaterial3D
static var _light_mat: StandardMaterial3D
static var _shard_meshes := {} # Vector3 размер -> BoxMesh
static var _shard_shapes := {} # Vector3 размер -> BoxShape3D
static var _box_shape: BoxShape3D # форма и меш самого ящика (одни на все)
static var _box_mesh: ArrayMesh # скруглённые рёбра (Meshes), форма — острый BoxShape3D


func _init() -> void:
	Materials.setup_body(self, Materials.WOOD, SIZE * SIZE * SIZE, FILL)
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 4

	if _box_mesh == null:
		_box_mesh = Meshes.rounded_box(Vector3.ONE * SIZE)
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	mi.mesh = _box_mesh
	# свой материал на экземпляр: save_load.gd восстанавливает в него цвет
	var wood := Materials.material(Materials.WOOD, LIGHT)
	# сдвиг текстуры на экземпляр: волокна у соседних ящиков не повторяются один в один (бесплатно —
	# материал и так свой; uv не сохраняется, это только вид)
	wood.uv1_offset = Vector3(randf(), randf(), 0.0)
	mi.material_override = wood
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)

	var frame := MeshInstance3D.new()
	frame.layers = Materials.PROP_LAYERS
	frame.name = "Frame"
	frame.mesh = _get_frame_mesh()
	frame.material_override = _get_dark_mat()
	Materials.lod(frame, Materials.RANGE_MEDIUM, false) # рейки: тень ящика даёт сам меш
	add_child(frame)

	if _box_shape == null:
		_box_shape = BoxShape3D.new()
		_box_shape.size = Vector3.ONE * SIZE
	var col := CollisionShape3D.new()
	col.shape = _box_shape
	add_child(col)


func _ready() -> void:
	add_to_group("props")
	set_meta("kind", "crate")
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
	if impulse > BREAK_IMPULSE or (blast and dv > BLAST_DV):
		_broken = true
		# узлы не создаём внутри физического колбэка
		_shatter.call_deferred(v, state.angular_velocity)


# --- API ---

## Сломать ящик сейчас (обломки наследуют текущую скорость).
func smash() -> void:
	if _broken or not is_inside_tree():
		return
	_broken = true
	load("res://scripts/missions.gd").report(get_tree(), "destroy", 1)
	var _mm = get_tree().get_first_node_in_group("memes")
	if _mm:
		_mm.play_at("probitie", global_position) # «есть пробитие»
	_shatter(linear_velocity, angular_velocity)


## Для совместимости с bomb.gd (has_method("explode")) — то же, что smash().
func explode() -> void:
	smash()


# --- Внутреннее ---

func _set_fuse(value: float) -> void:
	if value < INF:
		# как в glass.gd: bomb.gd пишет 0.15 + задержка волны, импульс приходит через эту задержку —
		# окно должно её покрыть, иначе ящик дальше ~1,3 м взрыв не ломал
		_blast_steps = maxi(_blast_steps, BLAST_WINDOW + ceili(value * Engine.physics_ticks_per_second))
	fuse = INF


func _shatter(lin: Vector3, ang: Vector3) -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	var parent := get_parent()
	var xf := global_transform
	var pos := xf.origin
	# по одной доске на каждую грань + 0..4 лишних: всего 6–10, грани не пересекаются
	var counts: Array[int] = [1, 1, 1, 1, 1, 1]
	for i in randi_range(0, 4):
		counts[randi() % 6] = 2
	var half := SIZE * 0.5 - 0.0125
	for face in 6:
		var a := face >> 1 # ось нормали грани
		var s := 1.0 if face % 2 == 0 else -1.0
		var b := (a + 1 + randi() % 2) % 3 # ось длины доски
		var c := 3 - a - b # ось ширины
		var n := counts[face]
		var width := 0.3 if n == 1 else 0.14
		for j in n:
			var size := Vector3.ZERO
			size[a] = 0.025
			size[b] = 0.32
			size[c] = width
			var local := Vector3.ZERO
			local[a] = s * half
			local[c] = 0.0 if n == 1 else (-0.08 if j == 0 else 0.08)
			var normal := Vector3.ZERO
			normal[a] = s
			var world_off := xf.basis * local
			var vel := lin + ang.cross(world_off) + xf.basis * normal * randf_range(0.5, 2.0)
			vel += Vector3(randf_range(-1, 1), randf_range(0, 1), randf_range(-1, 1)) * SHARD_SPREAD
			_spawn_shard(parent, Transform3D(xf.basis, pos + world_off), size, vel, ang)
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("wood", pos, 1.0)
	var fx = get_tree().get_first_node_in_group("fx")
	if fx:
		fx.burst("dust", pos)
	remove_from_group("props")
	queue_free()


func _spawn_shard(parent: Node, t: Transform3D, size: Vector3, vel: Vector3, ang: Vector3) -> void:
	var shard := RigidBody3D.new()
	shard.add_to_group("props") # без meta "kind" — save_load.gd обломки не сохраняет
	Materials.setup_body(shard, Materials.WOOD, size.x * size.y * size.z) # доска 0.2–0.4 кг
	# у обломка нет "Mesh" (общие материалы не должна подсвечивать tools.gd), поэтому размеры
	# для плавучести water.gd задаём сами — иначе DEFAULT_R 0.15 и обломки «парят» над водой
	shard.set_meta("water_rv", Vector2((size.x + size.y + size.z) / 6.0, size.x * size.y * size.z))
	# размеров досок всего несколько — меш и форма общие (масштаб при исчезании — у MeshInstance3D)
	if not _shard_meshes.has(size):
		var bm := BoxMesh.new()
		bm.size = size
		var bs := BoxShape3D.new()
		bs.size = size
		_shard_meshes[size] = bm
		_shard_shapes[size] = bs
	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = _shard_meshes[size]
	mi.material_override = _get_light_mat() if randf() < 0.7 else _get_dark_mat()
	Materials.lod(mi, Materials.RANGE_SMALL, false) # обломки: без тени, ближняя дальность
	shard.add_child(mi)
	var col := CollisionShape3D.new()
	col.shape = _shard_shapes[size]
	shard.add_child(col)
	shard.transform = t
	shard.linear_velocity = vel
	shard.angular_velocity = ang + Vector3(randf_range(-6, 6), randf_range(-6, 6), randf_range(-6, 6))
	parent.add_child(shard)
	# твин живёт на самом обломке: если его удалят раньше (загрузка слота), твин умрёт вместе с ним
	var tw := shard.create_tween()
	tw.tween_interval(SHARD_LIFETIME - SHARD_FADE)
	tw.tween_property(mi, "scale", Vector3.ONE * 0.01, SHARD_FADE)
	tw.tween_callback(shard.queue_free)


## Каркас: 12 тёмных реек по рёбрам ящика, щели между досками и диагональные укосины на боковых
## гранях — всё одним общим мешем (один draw call, ~400 треугольников на все детали).
static func _get_frame_mesh() -> ArrayMesh:
	if _frame_mesh:
		return _frame_mesh
	var t := 0.05 # сечение рейки
	var off := SIZE * 0.5 - t * 0.5 + 0.006 # чуть наружу, чтобы не мерцало с гранями
	var st := SurfaceTool.new()
	for axis in 3:
		var bm := BoxMesh.new()
		var size := Vector3.ONE * t
		size[axis] = SIZE + 0.012
		bm.size = size
		var u := (axis + 1) % 3
		var w := (axis + 2) % 3
		for su in [-1.0, 1.0]:
			for sw in [-1.0, 1.0]:
				var p := Vector3.ZERO
				p[u] = su * off
				p[w] = sw * off
				st.append_from(bm, 0, Transform3D(Basis(), p))
	# по граням: ось нормали a, ось длины досок b (вдоль волокон текстуры WOOD: u box-проекции Meshes),
	# поперечная ось c. Высоты над гранью (наружу): щель 0.002 < укосина 0.005 < рейка 0.006 — без мерцания
	var inner := SIZE - 2.0 * t + 0.012 # просвет между рейками
	for a in 3:
		var b := 0 if a != 0 else 2
		var c := 3 - a - b
		for s in [-1.0, 1.0]:
			# две тёмные щели -> три доски на грани
			var seam := BoxMesh.new()
			var ss := Vector3.ZERO
			ss[a] = 0.004
			ss[b] = inner
			ss[c] = 0.01
			seam.size = ss
			for k in [-1.0, 1.0]:
				var p := Vector3.ZERO
				p[a] = s * SIZE * 0.5
				p[c] = k * inner / 6.0
				st.append_from(seam, 0, Transform3D(Basis(), p))
			if a == 1:
				continue # крышка и дно — без укосины
			var brace := BoxMesh.new()
			var bs := Vector3.ZERO
			bs[a] = 0.007
			bs[b] = inner * sqrt(2.0)
			bs[c] = 0.045
			brace.size = bs
			var axis := Vector3.ZERO
			axis[a] = 1.0
			var p2 := Vector3.ZERO
			p2[a] = s * (SIZE * 0.5 + 0.0015)
			st.append_from(brace, 0, Transform3D(Basis(axis, s * PI * 0.25), p2))
	_frame_mesh = st.commit()
	return _frame_mesh


static func _get_dark_mat() -> StandardMaterial3D:
	if _dark_mat == null:
		_dark_mat = Materials.shared_material(Materials.WOOD, DARK)
	return _dark_mat


static func _get_light_mat() -> StandardMaterial3D:
	if _light_mat == null:
		_light_mat = Materials.shared_material(Materials.WOOD, LIGHT)
	return _light_mat

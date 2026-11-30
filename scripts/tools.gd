extends RefCounted
## Инструменты «как в Garry's Mod», не зависящие от режима ввода: сварка, верёвка, мотор, снять связи.
## Вызывающий (ПК-игрок, сенсорный HUD, XR-игрок) сам пускает луч и передаёт результат
## intersect_ray() — словарь с ключами "collider", "position", "normal". Пустой словарь = промах.
## Один экземпляр на игрока: в нём хранится «первый клик» (выбранное тело + точка) и подсветка.
##
## --- Подключение к desktop_player.gd ---
##   const Tools := preload("res://scripts/tools.gd")
##   var tools := Tools.new()
##   # _unhandled_input, клавиши:
##   KEY_X: sandbox.status_changed.emit(tools.cycle_tool())          # Хват → Сварка → Верёвка → Мотор
##   KEY_C: sandbox.status_changed.emit(tools.unjoin_click(_ray()))  # снять все связи с предмета
##   # ЛКМ (MOUSE_BUTTON_LEFT, pressed):
##   if tools.tool == Tools.GRAB: grab()
##   else: sandbox.status_changed.emit(tools.click(_ray()))
##   # release() на отпускание ЛКМ оставить как есть — без удержания он ничего не делает.
##   # KEY_ESCAPE: дополнительно tools.cancel(). Удаление предмета (Q, R) чинить не нужно:
##   # связи сами исчезают по tree_exiting тела.
## Сенсорный HUD: кнопка «Инструмент» → player.tools.cycle_tool(), кнопка «Хват» при tool != GRAB
## зовёт player.tools.click(player._ray()) вместо player.grab().
##
## --- Подключение к xr_player.gd ---
##   var tools := Tools.new()
##   # правый стик по вертикали сейчас свободен (по X — поворот): |y| > 0.7 с фронтом →
##   #   info.text = tools.cycle_tool(signi(y))
##   # левый курок: if tools.tool == Tools.GRAB: _push(c) else: info.text = tools.click(_ray_from(c))
##   #   (+ c.trigger_haptic_pulse(...) для отклика)
##   # снять связи: например левый курок при зажатом левом grip → tools.unjoin_click(_ray_from(c)).
##
## --- Почему верёвка сделана скриптом, а не джоинтами ---
## Цепочка лёгких капсул на PinJoint3D в Jolt нестабильна: огромное соотношение масс
## (звено 0.05 кг против гири 30 кг) даёт растяжение, дрожание и «взрывы» цепи, плюс 8–10 лишних тел
## на каждую верёвку. Generic6DOF с линейным лимитом ограничивает каждую ось отдельно — это куб,
## вращающийся вместе с телом A, а не сфера радиуса L, и он толкает тела, а не только тянет.
## Поэтому RopeLink — односторонняя связь по расстоянию: пока верёвка провисает, она ничего не
## делает; когда натянута — в _physics_process (до шага физики) гасит относительную скорость
## вдоль верёвки импульсом с честной эффективной массой (масса + инерция) и мягко (BETA,
## ограничение скорости) подтягивает растяжение. Нет лишних тел, нет конфликтов с солвером Jolt,
## не может «взорваться», работает и с миром, и с замороженными телами.

##
## --- Магнит и гравипушка ---
## Магнит — StaticBody3D в группе "props" (его убирает «Очистить») с meta "tool_magnet" = true;
## у него нет meta "kind" и он не RigidBody3D, поэтому save_load и остальные инструменты его не трогают.
## Гравипушке нужен источник луча: click(hit, ray_origin). Без него толкает вдоль -normal.

enum { GRAB, WELD, ROPE, MOTOR, MAGNET, GRAVGUN, WIRE, PISTOL, AK47, SHOTGUN, SNIPER, BAZOOKA, GRENADE }

## С PISTOL и дальше — оружие (weapons.gd): стреляет игрок, click() для него ничего не делает.
const TOOL_NAMES: Array[String] = ["Хват", "Сварка", "Верёвка", "Мотор", "Магнит", "Гравипушка", "Провод",
	"Пистолет", "АК-47", "Дробовик", "Снайперка", "Базука", "Гранатомёт"]
const FIRST_WEAPON := PISTOL
const MAGNET_META := "tool_magnet"
const GRAVGUN_SPEED := 12.0 # м/с — прирост скорости для обычных предметов
const GRAVGUN_MAX_IMPULSE := 60.0 # Н·с — потолок (гиря 30 кг получит ~2 м/с)
const LINK_GROUP := "tool_links"
const LINK_KIND := "tool_kind"
const HIGHLIGHT_COLOR := Color(0.2, 0.9, 1.0)
const HIGHLIGHT_ENERGY := 1.5
const MOTOR_SPEED := 8.0 # рад/с
## В Jolt лимит мотора пересчитывается в момент силы (≈ импульс × частота физики).
const MOTOR_MAX_IMPULSE := 3.0

var tool := GRAB
var motor_speed := MOTOR_SPEED

## «Первый клик»
var _sel_body: RigidBody3D
var _sel_local_point := Vector3.ZERO
var _sel_local_normal := Vector3.UP

## Подсветка: материал и его прежнее состояние
var _hl_mat: StandardMaterial3D
var _hl_prev_enabled := false
var _hl_prev_color := Color.BLACK
var _hl_prev_energy := 1.0


# --- Переключение ---

func tool_name() -> String:
	return TOOL_NAMES[tool]


func cycle_tool(step := 1) -> String:
	cancel()
	tool = wrapi(tool + step, 0, TOOL_NAMES.size())
	match tool:
		WELD, ROPE, MOTOR, WIRE:
			return "Инструмент: %s — кликните первый предмет" % tool_name()
		MAGNET:
			return "Инструмент: %s — клик ставит магнит, клик по магниту убирает" % tool_name()
		GRAVGUN:
			return "Инструмент: %s — клик по предмету отталкивает его" % tool_name()
	if is_weapon():
		return "Оружие: %s" % tool_name()
	return "Инструмент: %s" % tool_name()


func is_weapon() -> bool:
	return tool >= FIRST_WEAPON


## Следующее оружие по кругу; после последнего — снова «Хват» (оружие убрано).
func cycle_weapon() -> String:
	cancel()
	if not is_weapon():
		tool = FIRST_WEAPON
	elif tool + 1 >= TOOL_NAMES.size():
		tool = GRAB
		return "Оружие убрано"
	else:
		tool += 1
	return "Оружие: %s" % tool_name()


func has_selection() -> bool:
	return is_instance_valid(_sel_body)


## Сбросить выбор первого клика.
func cancel() -> void:
	_unhighlight()
	_sel_body = null


## Применить текущий инструмент. Для «Хвата» ничего не делает — хват остаётся у игрока.
## ray_origin — начало луча (камера/контроллер); нужен гравипушке для направления толчка.
func click(hit: Dictionary, ray_origin := Vector3.INF) -> String:
	match tool:
		WELD:
			return weld_click(hit)
		ROPE:
			return rope_click(hit)
		MOTOR:
			return motor_click(hit)
		MAGNET:
			return magnet_click(hit)
		GRAVGUN:
			return gravgun_click(hit, ray_origin)
		WIRE:
			return wire_click(hit)
	return ""


# --- Инструменты ---

## Сварка: жёсткое соединение (Generic6DOFJoint3D, все оси залочены).
func weld_click(hit: Dictionary) -> String:
	if not has_selection():
		return _pick_first(hit, "Сварка")
	var err := _check_second(hit)
	if err != "":
		return err
	var a := _sel_body
	var b := _prop_of(hit)
	make_weld(a, b, Transform3D(Basis(), hit["position"]))
	cancel()
	return "Сварено" if b else "Приварено к миру"


## Верёвка: связь «не дальше, чем сейчас» между точками кликов (см. RopeLink).
func rope_click(hit: Dictionary) -> String:
	if not has_selection():
		return _pick_first(hit, "Верёвка")
	var err := _check_second(hit)
	if err != "":
		return err
	var a := _sel_body
	var b := _prop_of(hit)
	var pb: Vector3 = hit["position"]
	var rope := make_rope(a, b, _sel_local_point, b.to_local(pb) if b else pb,
			maxf(a.to_global(_sel_local_point).distance_to(pb), 0.05))
	cancel()
	return "Верёвка %.1f м" % rope.length if b else "Верёвка к миру %.1f м" % rope.length


## Мотор: первый клик — колесо (ось вращения = нормаль поверхности в точке клика, удобно
## кликать по торцу цилиндра), второй — основа (предмет или мир). Ось проходит через центр колеса.
func motor_click(hit: Dictionary) -> String:
	if not has_selection():
		return _pick_first(hit, "Мотор", "кликните основу (или пол — к миру)")
	var err := _check_second(hit)
	if err != "":
		return err
	var a := _sel_body
	var b := _prop_of(hit)
	var axis := (a.global_basis.orthonormalized() * _sel_local_normal).normalized()
	a.freeze = false
	# ось шарнира — локальная Z джоинта
	make_motor(a, b, Transform3D(_basis_z(axis), a.global_position), motor_speed)
	cancel()
	return "Мотор установлен" if b else "Мотор закреплён в мире"


## Магнит: клик по поверхности ставит магнит (основанием на поверхность), клик по магниту убирает.
func magnet_click(hit: Dictionary) -> String:
	if hit.is_empty():
		return "Магнит: наведитесь на поверхность"
	var col := hit["collider"] as Node
	if col and col.get_meta(MAGNET_META, false):
		col.remove_from_group("props") # иначе до конца кадра он ещё считается
		col.queue_free()
		return "Магнит убран"
	if col == null or not col.is_inside_tree():
		return "Магнит: наведитесь на поверхность"
	var tree := col.get_tree()
	var parent: Node = tree.current_scene
	if parent and parent.get("props_root") is Node:
		parent = parent.get("props_root")
	if parent == null:
		parent = tree.root
	var n: Vector3 = (hit["normal"] as Vector3).normalized()
	if n.length_squared() < 0.5:
		n = Vector3.UP
	# локальная Y магнита — вдоль нормали; основание на поверхности
	var up := Vector3.FORWARD if absf(n.dot(Vector3.FORWARD)) < 0.99 else Vector3.RIGHT
	var x := up.cross(n).normalized()
	make_magnet(parent, Transform3D(Basis(x, n, x.cross(n)), (hit["position"] as Vector3) + n * Magnet.HEIGHT * 0.5))
	return "Магнит установлен"


## Гравипушка: мощный толчок предмета от игрока. Ничего не держит.
func gravgun_click(hit: Dictionary, ray_origin := Vector3.INF) -> String:
	var b := _prop_of(hit)
	if b == null:
		return "Гравипушка: наведитесь на предмет"
	var p: Vector3 = hit["position"]
	var dir := Vector3.ZERO
	if ray_origin.is_finite():
		dir = p - ray_origin
	if dir.length_squared() < 0.0001:
		dir = -(hit["normal"] as Vector3)
	dir = dir.normalized()
	if b.freeze:
		return "Гравипушка: предмет заморожен"
	var imp := minf(b.mass * GRAVGUN_SPEED, GRAVGUN_MAX_IMPULSE)
	b.sleeping = false
	b.apply_impulse(dir * imp, p - b.global_position)
	if b.has_method("take_damage"): # босс (150 кг) от импульса почти не сдвигается — урон напрямую
		b.take_damage(40.0)
	return "Бах! (%.0f Н·с)" % imp


## Провод (электросеть, power.gd): первый клик — предмет A, второй — предмет B. Без физических сил.
func wire_click(hit: Dictionary) -> String:
	if not has_selection():
		return _pick_first(hit, "Провод", "кликните второй предмет")
	var err := _check_second(hit)
	if err != "":
		return err
	var a := _sel_body
	var b := _prop_of(hit)
	if b == null:
		cancel()
		return "Провод: второй конец — только к предмету, выбор сброшен"
	var pw := a.get_tree().get_first_node_in_group("power")
	var ok: bool = pw != null and pw.connect_wire(a, b, _sel_local_point, b.to_local(hit["position"]))
	cancel()
	return "Провод подключён" if ok else "Эти предметы уже соединены проводом"


## Снять все связи (джоинты, верёвки, провода), ссылающиеся на тело. Возвращает их число.
func unjoin(body: RigidBody3D) -> int:
	if not is_instance_valid(body) or not body.is_inside_tree():
		return 0
	var found := {}
	var pw := body.get_tree().get_first_node_in_group("power")
	if pw:
		for w in pw.wires():
			if w.a == body or w.b == body:
				found[w] = true
		pw.remove_wires_of(body)
	for n in body.get_tree().get_nodes_in_group(LINK_GROUP):
		if n.get_meta("tool_a", false) == body or n.get_meta("tool_b", false) == body:
			found[n] = true
	# чужие джоинты (созданные не инструментом): соседи тела и дети соседних тел
	# (у конструкций из contraptions.gd джоинт — ребёнок одного из своих тел)
	var parent := body.get_parent()
	if parent:
		for c in parent.get_children():
			_collect_joint(c, body, found)
			if c is PhysicsBody3D:
				for cc in c.get_children():
					_collect_joint(cc, body, found)
	for n in found:
		(n as Node).queue_free()
	if found.size() > 0:
		body.sleeping = false
	if body == _sel_body:
		cancel()
	return found.size()


static func _collect_joint(n: Node, body: RigidBody3D, found: Dictionary) -> void:
	var j := n as Joint3D
	if j == null or j.is_queued_for_deletion():
		return
	if j.get_node_or_null(j.node_a) == body or j.get_node_or_null(j.node_b) == body:
		found[j] = true


func unjoin_click(hit: Dictionary) -> String:
	var b := _prop_of(hit)
	if b == null:
		return "Наведитесь на предмет"
	var n := unjoin(b)
	return "Связей снято: %d" % n if n > 0 else "У предмета нет связей"


# --- Создание связей (общее для инструментов и загрузки сохранения) ---
# Вид связи лежит в meta LINK_KIND ("weld" / "motor" / "rope") — по нему save_load.gd её сохраняет.

## Сварка: жёсткий джоинт в точке xform (мировые координаты). b == null — к миру.
static func make_weld(a: RigidBody3D, b: RigidBody3D, xform: Transform3D) -> Joint3D:
	var j := Generic6DOFJoint3D.new()
	# по умолчанию лимиты 0..0 — включаем их явно на всех осях
	for flag in [Generic6DOFJoint3D.FLAG_ENABLE_LINEAR_LIMIT, Generic6DOFJoint3D.FLAG_ENABLE_ANGULAR_LIMIT]:
		j.set_flag_x(flag, true)
		j.set_flag_y(flag, true)
		j.set_flag_z(flag, true)
	j.set_meta(LINK_KIND, "weld")
	_add_joint(j, a, b, xform)
	return j


## Мотор: шарнир с приводом, ось — локальная Z xform (мировые координаты). b == null — к миру.
static func make_motor(a: RigidBody3D, b: RigidBody3D, xform: Transform3D, speed := MOTOR_SPEED) -> Joint3D:
	var j := HingeJoint3D.new()
	j.set_flag(HingeJoint3D.FLAG_ENABLE_MOTOR, true)
	j.set_param(HingeJoint3D.PARAM_MOTOR_TARGET_VELOCITY, speed)
	j.set_param(HingeJoint3D.PARAM_MOTOR_MAX_IMPULSE, MOTOR_MAX_IMPULSE)
	j.set_meta(LINK_KIND, "motor")
	_add_joint(j, a, b, xform)
	return j


## Верёвка: local_a — точка на A (локальная); point_b — локальная точка на B, а при b == null —
## точка в мировых координатах (верёвка к миру).
static func make_rope(a: RigidBody3D, b: RigidBody3D, local_a: Vector3, point_b: Vector3, length: float) -> RopeLink:
	var rope := RopeLink.new()
	rope.name = "Rope"
	rope.a = a
	rope.local_a = local_a
	rope.b = b
	rope.to_world = b == null
	rope.local_b = point_b
	rope.length = maxf(length, 0.05)
	rope.set_meta(LINK_KIND, "rope")
	a.get_parent().add_child(rope, true)
	_register(rope, a, b)
	return rope


## Магнит в мировом положении xform (локальная Y — от поверхности).
static func make_magnet(parent: Node, xform: Transform3D) -> StaticBody3D:
	var m := Magnet.new()
	m.name = "Magnet"
	m.add_to_group("props")
	m.set_meta(MAGNET_META, true)
	parent.add_child(m, true)
	m.global_transform = xform
	return m


# --- Вспомогательное ---

func _prop_of(hit: Dictionary) -> RigidBody3D:
	if hit.is_empty():
		return null
	var b := hit["collider"] as RigidBody3D
	return b if b and b.is_in_group("props") else null


func _pick_first(hit: Dictionary, label: String, next := "выберите второй предмет (или пол — к миру)") -> String:
	var b := _prop_of(hit)
	if b == null:
		return "%s: наведитесь на предмет" % label
	cancel()
	_sel_body = b
	_sel_local_point = b.to_local(hit["position"])
	_sel_local_normal = b.global_basis.orthonormalized().inverse() * (hit["normal"] as Vector3)
	_highlight(b)
	return "%s: %s" % [label, next]


## Проверка второго клика. "" — можно соединять (предмет или мир), иначе — статус для HUD.
func _check_second(hit: Dictionary) -> String:
	if not has_selection():
		cancel()
		return "Первый предмет исчез — выберите заново"
	if hit.is_empty():
		cancel()
		return "Выбор сброшен"
	if _prop_of(hit) == _sel_body:
		cancel()
		return "Это тот же предмет — выбор сброшен"
	return ""


## Джоинт кладём к родителю тела A; transform задаём ДО node_a/node_b — по нему считаются опорные точки.
static func _add_joint(j: Joint3D, a: RigidBody3D, b: RigidBody3D, xform: Transform3D) -> void:
	j.name = "ToolJoint"
	a.get_parent().add_child(j, true)
	j.global_transform = xform
	j.node_a = j.get_path_to(a)
	if b:
		j.node_b = j.get_path_to(b) # пустой node_b = соединение с миром
	_register(j, a, b)


static func _register(link: Node, a: RigidBody3D, b: RigidBody3D) -> void:
	link.add_to_group(LINK_GROUP)
	link.set_meta("tool_a", a)
	# b == null (связь с миром) meta не создаёт — читать её только с непустым значением по умолчанию:
	# get_meta("tool_b", null) на отсутствующем ключе пишет ошибку в лог
	link.set_meta("tool_b", b)
	# связь умирает вместе с любым из тел; если связь удалят раньше, Godot сам отключит сигнал
	a.tree_exiting.connect(link.queue_free, CONNECT_ONE_SHOT)
	if b:
		b.tree_exiting.connect(link.queue_free, CONNECT_ONE_SHOT)
		b.sleeping = false
	a.sleeping = false


func _highlight(b: RigidBody3D) -> void:
	_unhighlight()
	var mi := b.get_node_or_null("Mesh") as MeshInstance3D
	if mi == null:
		return
	var m := mi.material_override as StandardMaterial3D
	if m == null:
		return
	_hl_mat = m
	_hl_prev_enabled = m.emission_enabled
	_hl_prev_color = m.emission
	_hl_prev_energy = m.emission_energy_multiplier
	m.emission_enabled = true
	m.emission = HIGHLIGHT_COLOR
	m.emission_energy_multiplier = HIGHLIGHT_ENERGY


func _unhighlight() -> void:
	if _hl_mat == null:
		return
	_hl_mat.emission_enabled = _hl_prev_enabled
	_hl_mat.emission = _hl_prev_color
	_hl_mat.emission_energy_multiplier = _hl_prev_energy
	_hl_mat = null


## Базис, у которого локальная Z смотрит вдоль axis.
static func _basis_z(axis: Vector3) -> Basis:
	var up := Vector3.UP if absf(axis.dot(Vector3.UP)) < 0.99 else Vector3.RIGHT
	return Basis.looking_at(-axis, up)


## Верёвка: односторонняя связь по расстоянию + видимый тонкий цилиндр между концами.
class RopeLink extends MeshInstance3D:
	const BETA := 0.25 # доля растяжения, убираемая за шаг
	const MAX_FIX_SPEED := 4.0 # м/с — потолок скорости подтяжки, чтобы не «выстреливало»
	const RADIUS := 0.012

	var a: RigidBody3D
	var b: RigidBody3D
	var to_world := false
	var local_a := Vector3.ZERO
	var local_b := Vector3.ZERO # при to_world — точка в мировых координатах
	var length := 1.0
	var _vis_a := Vector3.INF
	var _vis_b := Vector3.INF

	func _ready() -> void:
		top_level = true
		# после игроков: Grab.drive задаёт скорость предмета в руке напрямую и стёр бы импульс верёвки —
		# предмет на привязи уходил бы за рукой сколь угодно далеко
		process_physics_priority = 100
		var cm := CylinderMesh.new()
		cm.top_radius = RADIUS
		cm.bottom_radius = RADIUS
		cm.height = 1.0
		cm.radial_segments = 6
		cm.rings = 1
		mesh = cm
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.85, 0.75, 0.5)
		m.roughness = 0.9
		material_override = m
		if _valid():
			_update_visual()

	func _valid() -> bool:
		return is_instance_valid(a) and (to_world or is_instance_valid(b))

	func end_a() -> Vector3:
		return a.to_global(local_a)

	func end_b() -> Vector3:
		return local_b if to_world else b.to_global(local_b)

	func _process(_delta: float) -> void:
		if _valid():
			_update_visual()

	func _update_visual() -> void:
		var pa := end_a()
		var pb := end_b()
		if pa == _vis_a and pb == _vis_b:
			return # концы не сдвинулись (тела спят) — не трогаем transform и RenderingServer
		_vis_a = pa
		_vis_b = pb
		var d := pb - pa
		var l := d.length()
		visible = l > 0.001
		if not visible:
			return
		var y := d / l
		var x := y.cross(Vector3.FORWARD if absf(y.z) < 0.9 else Vector3.RIGHT).normalized()
		var z := x.cross(y)
		global_transform = Transform3D(Basis(x, y * l, z), (pa + pb) * 0.5)

	## Работает до шага физики: импульс меняет скорости, которые Jolt тут же проинтегрирует.
	func _physics_process(delta: float) -> void:
		if not _valid():
			queue_free()
			return
		var pa := end_a()
		var pb := end_b()
		var d := pb - pa
		var dist := d.length()
		if dist <= length or dist < 0.0001:
			return # провисла — не мешает
		var n := d / dist
		var sa := _state(a)
		var sb: PhysicsDirectBodyState3D = null if to_world else _state(b)
		var vb := Vector3.ZERO if to_world else _vel(b, sb, pb)
		var rel := (vb - _vel(a, sa, pa)).dot(n) # > 0 — концы расходятся
		var k := _k(a, sa, pa, n) + (0.0 if to_world else _k(b, sb, pb, n))
		if k <= 0.0:
			return # оба конца неподвижны
		var target := -minf((dist - length) * BETA / maxf(delta, 0.0001), MAX_FIX_SPEED)
		var j := (rel - target) / k
		if j <= 0.0:
			return # и так сближаются достаточно быстро
		if sa:
			a.apply_impulse(n * j, pa - a.global_position)
		if sb:
			b.apply_impulse(-n * j, pb - b.global_position)

	static func _state(body: RigidBody3D) -> PhysicsDirectBodyState3D:
		if body.freeze:
			return null # замороженное тело ведёт себя как статика
		return PhysicsServer3D.body_get_direct_state(body.get_rid())

	## Скорость точки p тела.
	static func _vel(body: RigidBody3D, st: PhysicsDirectBodyState3D, p: Vector3) -> Vector3:
		if st == null:
			return Vector3.ZERO
		return st.linear_velocity + st.angular_velocity.cross(p - body.global_position - st.center_of_mass)

	## Обратная эффективная масса тела в точке p вдоль n (с учётом вращения).
	static func _k(body: RigidBody3D, st: PhysicsDirectBodyState3D, p: Vector3, n: Vector3) -> float:
		if st == null:
			return 0.0
		var rn := (p - body.global_position - st.center_of_mass).cross(n)
		return st.inverse_mass + (st.inverse_inertia_tensor * rn).dot(rn)


## Магнит: статичный цилиндр (низ синий, верх красный), притягивает предметы из "props".
## Сила = STRENGTH / d² (d не меньше MIN_DIST), металл («heavy», «bomb») ×3,
## плюс потолок ускорения, чтобы лёгкие предметы (шарик 0.05 кг) не выстреливали.
class Magnet extends StaticBody3D:
	const RADIUS := 0.12
	const HEIGHT := 0.2
	const RANGE := 5.0 # м
	const STRENGTH := 60.0 # Н·м² — на 1 м обычный предмет тянет с силой 60 Н
	const MIN_DIST := 0.4 # м — клэмп 1/d² вблизи
	const MAX_FORCE := 600.0 # Н
	const MAX_ACCEL := 40.0 # м/с²
	const METAL_FACTOR := 3.0
	const METAL_KINDS := ["heavy", "bomb"]

	## Тела в сфере RANGE (по сигналам Area3D) — вместо перебора всей группы "props" каждый шаг.
	## Jolt-зона видит и спящие, и уже лежащие в ней тела, так что набор совпадает с перебором.
	var _near := {} # instance_id -> RigidBody3D
	var _dead: Array[int] = [] # переиспользуется: без аллокации массива на каждом шаге физики

	func _ready() -> void:
		var shape := CylinderShape3D.new()
		shape.radius = RADIUS
		shape.height = HEIGHT
		var cs := CollisionShape3D.new()
		cs.shape = shape
		add_child(cs)
		_half(Color(0.15, 0.3, 0.95), -HEIGHT * 0.25)
		_half(Color(0.95, 0.15, 0.15), HEIGHT * 0.25)
		var zone := Area3D.new()
		zone.name = "Range"
		zone.collision_layer = 0
		zone.collision_mask = 1
		zone.monitorable = false
		var zs := SphereShape3D.new()
		zs.radius = RANGE # центр тела ближе RANGE => его форма пересекает сферу
		var zc := CollisionShape3D.new()
		zc.shape = zs
		zone.add_child(zc)
		zone.body_entered.connect(_on_near_entered)
		zone.body_exited.connect(_on_near_exited)
		add_child(zone)

	func _on_near_entered(n: Node3D) -> void:
		if n is RigidBody3D:
			_near[n.get_instance_id()] = n

	func _on_near_exited(n: Node3D) -> void:
		_near.erase(n.get_instance_id())

	func _half(color: Color, y: float) -> void:
		var cm := CylinderMesh.new()
		cm.top_radius = RADIUS
		cm.bottom_radius = RADIUS
		cm.height = HEIGHT * 0.5
		cm.radial_segments = 16
		cm.rings = 1
		var m := StandardMaterial3D.new()
		m.albedo_color = color
		m.metallic = 0.6
		m.roughness = 0.35
		var mi := MeshInstance3D.new()
		mi.mesh = cm
		mi.material_override = m
		mi.position = Vector3(0.0, y, 0.0)
		add_child(mi)

	func _physics_process(_delta: float) -> void:
		if _near.is_empty():
			return
		var c := global_position
		var dead := _dead
		for id: int in _near:
			var n: Variant = _near[id] # без типа: тело могло быть освобождено до body_exited
			if not is_instance_valid(n):
				dead.append(id)
				continue
			var b := n as RigidBody3D
			if b.freeze or b.is_queued_for_deletion() or not b.is_in_group("props"):
				continue
			var d := c - b.global_position
			var dist := d.length()
			if dist > RANGE or dist < 0.001:
				continue
			var r := maxf(dist, MIN_DIST)
			var f := STRENGTH / (r * r)
			if str(b.get_meta("kind", "")) in METAL_KINDS:
				f *= METAL_FACTOR
			f = minf(f, minf(MAX_FORCE, b.mass * MAX_ACCEL))
			if b.sleeping:
				b.sleeping = false
			b.apply_central_force(d / dist * f)
		if not dead.is_empty():
			for id in dead:
				_near.erase(id)
			dead.clear()

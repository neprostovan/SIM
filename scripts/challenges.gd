extends Node3D
##
## Игровые цели: очки за попадание в мишень и счётчик сбитых кеглей.
## Узел должен стоять в начале координат мира (позиции заданы в мировых координатах).

## Мишень: центр колец (стена z=-14.2, толщина 0.4 → лицевая сторона z=-14.0; кольца на высоте 1.8+0.3).
const Missions := preload("res://scripts/missions.gd")
const TARGET_CENTER := Vector3(0.0, 2.1, -14.2)
const TARGET_VOLUME := Vector3(5.0, 3.6, 0.4)
const TARGET_VOLUME_Z := -13.7
## Радиусы колец (м) и очки за них, от центра наружу.
const RING_RADII: Array[float] = [0.2, 0.4, 0.6, 0.8, 1.0]
const RING_POINTS: Array[int] = [10, 8, 6, 4, 2]

## Боулинг: кегли у конца дорожки x=-9, ряды от z=-11.8 до z=-12.64.
const PIN_FIRST := Vector3(-9.0, 0.32, -11.8)
const PIN_ROWS := 4
const PIN_COUNT := 10
const PIN_ZONE_X := Vector2(-10.0, -8.0)
const PIN_ZONE_Z := Vector2(-13.5, -11.2)
const STANDING_MIN_UP := 0.6
const CHECK_INTERVAL := 0.5
const BEST_PATH := "user://challenges.cfg"

var _main: Node3D
var _target_area: Area3D
var _target_label: Label3D
var _pins_label: Label3D
var _score := 0
var _best := 0
var _saved_best := 0
var _strike_given := false
var _last_points := 0
## Тела, уже засчитанные в мишень (чтобы не считать повторно, пока они в объёме).
var _scored: Dictionary = {}
var _timer := 0.0
var _active := true
## Кегли, которые считаем (поставленные площадкой/кнопкой «Кегли» или найденные в зоне после загрузки).
var _pins: Array[RigidBody3D] = []
## После возврата из AR зона заново «видит» лежащие в ней тела — их не засчитываем.
var _quiet_until_ms := 0


func setup(main: Node3D) -> void:
	_main = main
	var cfg := ConfigFile.new()
	if cfg.load(BEST_PATH) == OK:
		_best = int(cfg.get_value("challenges", "best", 0))
		_saved_best = _best
	_build_target()
	_build_pins_label()
	_pins = _pins_in_zone() # кегли уже поставил Playground.build
	_update_pins()


func set_ar(on: bool) -> void:
	var was_ar := not _active
	_active = not on
	visible = _active
	if _target_area:
		_target_area.set_deferred("monitoring", _active)
	if _active:
		_scored.clear()
		_quiet_until_ms = Time.get_ticks_msec() + 500
		# в AR дорожка без коллизии — кегли проседают в неё; при возврате их вытолкнуло бы
		if was_ar:
			reset_pins()


func _physics_process(delta: float) -> void:
	if not _active or _main == null:
		return
	_timer += delta
	if _timer < CHECK_INTERVAL:
		return
	_timer = 0.0
	_update_pins()


## Удаляет кегли в зоне дорожки и ставит 10 новых треугольником.
func reset_pins() -> void:
	if _main == null:
		return
	# и кегли в зоне, и свои кегли, укатившиеся из неё (иначе копятся по площадке)
	var old: Array[RigidBody3D] = _pins_in_zone()
	for p: Variant in _pins: # без типа: кегля могла быть уже освобождена
		if is_instance_valid(p) and not old.has(p):
			old.append(p)
	for p in old:
		if p.is_in_group("props"):
			p.remove_from_group("props")
			p.queue_free()
	_pins.clear()
	_strike_given = false
	var net = get_tree().get_first_node_in_group("net")
	if net and net.is_client(): # кегли ставит хост
		net.req_simple("pins")
		return
	for row in PIN_ROWS:
		for i in row + 1:
			var pos := PIN_FIRST + Vector3((i - row * 0.5) * 0.32, 0.0, -row * 0.28)
			var pin = _main.spawn("cylinder", pos, Basis(), false) # не в историю: иначе 10 записей «Отменить»
			if pin is RigidBody3D:
				_pins.append(pin)
	if _pins_label:
		_pins_label.text = "Кегли: сбито 0/%d" % _pins.size()


# --- Мишень ---

func _build_target() -> void:
	_target_area = Area3D.new()
	_target_area.name = "TargetArea"
	_target_area.position = Vector3(TARGET_CENTER.x, TARGET_CENTER.y - 0.3, TARGET_VOLUME_Z)
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = TARGET_VOLUME
	col.shape = shape
	_target_area.add_child(col)
	_target_area.body_entered.connect(_on_target_entered)
	_target_area.body_exited.connect(_on_target_exited)
	add_child(_target_area)

	_target_label = _make_label(Vector3(0.0, 4.2, -13.9), 48)
	_refresh_target_label()


func _on_target_entered(body: Node3D) -> void:
	if not _active or not (body is RigidBody3D) or not body.is_in_group("props"):
		return
	if not body.has_meta("kind") and not body.has_meta("contraption"):
		return # осколки и части манекена очков не дают (бутылка в центр давала ~100 вместо 10)
	var id := body.get_instance_id()
	if _scored.has(id):
		return
	_scored[id] = true
	if Time.get_ticks_msec() < _quiet_until_ms:
		return
	# зона начинается за 0,5 м до стены: доводим точку по скорости до лицевой стороны (z = центр + 0,2),
	# иначе бросок навесом засчитывался выше реального попадания
	var p := body.global_position
	var v := (body as RigidBody3D).linear_velocity
	if v.z < -0.1:
		p += v * clampf((TARGET_CENTER.z + 0.2 - p.z) / v.z, 0.0, 0.5)
	var d := Vector2(p.x - TARGET_CENTER.x, p.y - TARGET_CENTER.y).length()
	var pts := 0
	for i in RING_RADII.size():
		if d <= RING_RADII[i]:
			pts = RING_POINTS[i]
			break
	_score += pts
	_last_points = pts
	if pts > 0:
		Missions.report(get_tree(), "target_points", pts)
	if pts > 0 and pts < 10:
		var _ml = get_tree().get_first_node_in_group("memes")
		if _ml:
			_ml.play("lucky") # «Повезло-повезло»
	if pts >= 10:
		var _mm = get_tree().get_first_node_in_group("memes")
		if _mm:
			_mm.play("sigma") # «десятка» — смех сигма-кота
	_refresh_target_label()
	var pos := Vector3(body.global_position.x, body.global_position.y, TARGET_CENTER.z + 0.5)
	if _main and _main.sfx:
		_main.sfx.play("spawn", pos, 0.8)
	if _main and _main.fx:
		_main.fx.burst("spawn", pos, Vector3.BACK, 0.8)


func _on_target_exited(body: Node3D) -> void:
	_scored.erase(body.get_instance_id())


func _refresh_target_label() -> void:
	_best = maxi(_best, _score)
	if _best > _saved_best:
		_saved_best = _best
		var cfg := ConfigFile.new()
		cfg.set_value("challenges", "best", _best)
		cfg.save(BEST_PATH)
	_target_label.text = "Очки: %d (рекорд %d)\nпоследний: +%d" % [_score, _best, _last_points]


# --- Боулинг ---

func _build_pins_label() -> void:
	_pins_label = _make_label(Vector3(PIN_FIRST.x, 1.5, -13.4), 40)


func _pins_in_zone() -> Array[RigidBody3D]:
	var out: Array[RigidBody3D] = []
	for n in get_tree().get_nodes_in_group("props"):
		var rb := n as RigidBody3D
		if rb == null or rb.get_meta("kind", "") != "cylinder":
			continue
		if _in_zone(rb):
			out.append(rb)
	return out


func _in_zone(rb: RigidBody3D) -> bool:
	var p := rb.global_position
	return p.x >= PIN_ZONE_X.x and p.x <= PIN_ZONE_X.y and p.z >= PIN_ZONE_Z.x and p.z <= PIN_ZONE_Z.y


## Живые отслеживаемые кегли. Если их не осталось (загрузка слота), берём кегли из зоны.
func _live_pins() -> Array[RigidBody3D]:
	var live: Array[RigidBody3D] = []
	for p: Variant in _pins: # без типа: кегля могла быть уже освобождена
		if is_instance_valid(p) and not (p as Node).is_queued_for_deletion() and (p as Node).is_in_group("props"):
			live.append(p)
	if live.is_empty():
		live = _pins_in_zone()
	_pins = live
	return live


func _update_pins() -> void:
	var pins := _live_pins()
	if pins.is_empty():
		# после «Очистить» не показываем «сбито 10/10»
		_pins_label.text = "Кегли: нет (кнопка «Кегли»)"
		_strike_given = false
		return
	var total := pins.size()
	var standing := 0
	for rb in pins:
		if _in_zone(rb) and rb.global_transform.basis.y.dot(Vector3.UP) >= STANDING_MIN_UP:
			standing += 1
	var down := total - standing
	_pins_label.text = "Кегли: сбито %d/%d" % [down, total]
	if down >= total and not _strike_given:
		_strike_given = true
		Missions.report(get_tree(), "strike", 1)
		var _ms = get_tree().get_first_node_in_group("memes")
		if _ms:
			_ms.play("sigma") # страйк — смех сигма-кота
		_pins_label.text = "СТРАЙК! %d/%d" % [down, total]
		var pos := Vector3(PIN_FIRST.x, 1.0, PIN_FIRST.z - 0.4)
		if _main and _main.sfx:
			_main.sfx.play("explosion", pos, 0.3)
			_main.sfx.play("spawn", pos, 0.8)
		if _main and _main.fx:
			_main.fx.burst("spawn", pos, Vector3.UP, 1.0)
	elif down < total:
		_strike_given = false


func _make_label(pos: Vector3, size: int) -> Label3D:
	var l := Label3D.new()
	l.position = pos
	l.font_size = size * 4 # крупный шрифт при малом pixel_size — чёткие края в шлеме
	l.pixel_size = 0.0025
	l.outline_size = 32
	l.outline_modulate = Color.BLACK
	l.modulate = Color(1.0, 0.95, 0.3)
	l.double_sided = false
	l.alpha_cut = Label3D.ALPHA_CUT_OPAQUE_PREPASS
	l.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
	add_child(l)
	return l

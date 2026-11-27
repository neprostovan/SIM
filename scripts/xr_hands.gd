extends Node3D
## Трекинг рук без контроллеров (OpenXR hand tracking, XRHandTracker).
##
## Щипок (большой + указательный) = grip: хватает ближайший предмет группы "props" в PINCH_RADIUS
## от точки щипка и держит его через Grab.drive; разжал — бросок (тело летит с текущей скоростью).
## Щипок левой рукой по воздуху — создать выбранный предмет (не чаще SPAWN_COOLDOWN).
## Суставы рисуются сферами одного MultiMeshInstance3D (обе руки — один draw call).
## Если рука не отслеживается или данные идут от контроллера — она ничего не делает;
## если активных рук нет — узел скрыт.
##
## Подключение (в xr_player.gd, конец _ready()):
##	const XRHands := preload("res://scripts/xr_hands.gd")
##	var hands := XRHands.new(); add_child(hands); hands.setup(sandbox, self)
##
## Экспорт: Quest — meta_xr_features/hand_tracking=1 (или 2 = обязательно), Pico — pico_xr_features/hand_tracking=1.

const Grab := preload("res://scripts/grab.gd")

const PINCH_ON := 0.025 # м: кончики ближе — щипок начат
const PINCH_OFF := 0.04 # м: дальше — отпущен (гистерезис)
const PINCH_RADIUS := 0.1 # м: радиус поиска предмета у точки щипка
const SPAWN_COOLDOWN := 0.5 # с
const SPAWN_OFFSET := 0.15 # м: новый предмет — чуть впереди щипка, чтобы не попасть в руку
const JOINT_RADIUS := 0.008
const BREAK_DIST := 0.6 # как у контроллеров: застрявший предмет выпускаем
const BREAK_TIME := 0.25
const JOINTS := XRHandTracker.HAND_JOINT_MAX # 26 (ладонь + запястье + 24 сустава пальцев)
const TRACKER_NAMES: Array[StringName] = [&"/user/hand_tracker/left", &"/user/hand_tracker/right"]
const CONTROLLER_NAMES: Array[StringName] = [&"left_hand", &"right_hand"]
const HAND_COLORS: Array[Color] = [Color(0.3, 0.6, 1.0), Color(1.0, 0.5, 0.3)]
const LEFT := 0
const RIGHT := 1

var sandbox
var origin: XROrigin3D

var _mmi: MultiMeshInstance3D
var _mm: MultiMesh
var _active: Array[bool] = [false, false]
var _drawn: Array[bool] = [false, false] # суставы руки сейчас показаны (не схлопнуты)
var _pinching: Array[bool] = [false, false]
var _held: Array = [null, null] # RigidBody3D или null (без типа: тело могут удалить в руке)
var _held_rel: Array[Transform3D] = [Transform3D(), Transform3D()]
var _strain: Array[float] = [0.0, 0.0]
var _next_spawn_ms := 0
var _near_q: PhysicsShapeQueryParameters3D


func setup(sb, o: XROrigin3D) -> void:
	sandbox = sb
	origin = o


func _ready() -> void:
	var sphere := SphereMesh.new()
	sphere.radius = JOINT_RADIUS
	sphere.height = JOINT_RADIUS * 2.0
	sphere.radial_segments = 8
	sphere.rings = 4
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	sphere.material = mat

	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	_mm.mesh = sphere
	_mm.instance_count = JOINTS * 2
	for i in _mm.instance_count:
		_mm.set_instance_transform(i, Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO))
		_mm.set_instance_color(i, HAND_COLORS[LEFT if i < JOINTS else RIGHT])

	_mmi = MultiMeshInstance3D.new()
	_mmi.multimesh = _mm
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mmi.top_level = true # позы суставов — в пространстве XROrigin3D, ставим MMI ровно на origin
	add_child(_mmi)
	visible = false


## Трекер руки, если он сейчас даёт настоящие данные трекинга рук (не эмуляцию с контроллера).
## Позы суставов (get_hand_joint_transform) — в локальном пространстве XROrigin3D (docs 4.7, «OpenXR hand tracking»).
func _tracker(h: int) -> XRHandTracker:
	var t := XRServer.get_tracker(TRACKER_NAMES[h]) as XRHandTracker
	if t == null or not t.has_tracking_data:
		return null
	var src := t.hand_tracking_source
	if src == XRHandTracker.HAND_TRACKING_SOURCE_CONTROLLER or src == XRHandTracker.HAND_TRACKING_SOURCE_NOT_TRACKED:
		return null
	# Без расширения источника данных source = UNKNOWN (SteamVR отдаёт руки по контроллеру):
	# если у руки активен профиль контроллера — рукой управляет xr_player, мы молчим.
	if _controller_active(h):
		return null
	return t


## Трекер left_hand/right_hand сейчас работает по профилю контроллера (не по профилю рук).
func _controller_active(h: int) -> bool:
	var c := XRServer.get_tracker(CONTROLLER_NAMES[h]) as XRPositionalTracker
	if c == null:
		return false
	var p := c.profile
	return p != "" and not p.contains("hand")


## Отпустить предмет, если его держит рука (его взял контроллер xr_player).
func release_body(b: Node) -> void:
	for h in 2:
		if is_instance_valid(_held[h]) and _held[h] == b:
			_release(h)


func _process(_delta: float) -> void:
	if origin == null:
		return
	var any := false
	for h in 2:
		var t := _tracker(h)
		_active[h] = t != null
		any = any or _active[h]
		_update_joints(h, t)
	visible = any
	if any:
		_mmi.global_transform = origin.global_transform


func _update_joints(h: int, t: XRHandTracker) -> void:
	# неотслеживаемая рука: суставы схлопнуты один раз, дальше не шлём 26 команд в RenderingServer
	if t == null:
		if not _drawn[h]:
			return
		_drawn[h] = false
	else:
		_drawn[h] = true
	var base := h * JOINTS
	for ji in JOINTS:
		var j := ji as XRHandTracker.HandJoint
		var xf := Transform3D(Basis().scaled(Vector3.ZERO), Vector3.ZERO)
		if t != null and (t.get_hand_joint_flags(j) & XRHandTracker.HAND_JOINT_FLAG_POSITION_VALID) != 0:
			var r := t.get_hand_joint_radius(j)
			var s := clampf(r / JOINT_RADIUS, 0.5, 2.0) if r > 0.0 else 1.0
			xf = Transform3D(Basis().scaled(Vector3(s, s, s)), t.get_hand_joint_transform(j).origin)
		_mm.set_instance_transform(base + ji, xf)


func _physics_process(delta: float) -> void:
	if origin == null or sandbox == null:
		return
	for h in 2:
		var t := _tracker(h)
		if t == null:
			# потеря трекинга = разжатая рука: предмет выпускаем (летит с текущей скоростью)
			_pinching[h] = false
			_release(h)
			continue
		var thumb := _joint_global(t, XRHandTracker.HAND_JOINT_THUMB_TIP)
		var index := _joint_global(t, XRHandTracker.HAND_JOINT_INDEX_FINGER_TIP)
		var d := thumb.origin.distance_to(index.origin)
		var pinch_xf := _pinch_transform(t, (thumb.origin + index.origin) * 0.5)
		if not _pinching[h] and d < PINCH_ON:
			_pinching[h] = true
			_on_pinch(h, t, pinch_xf)
		elif _pinching[h] and d > PINCH_OFF:
			_pinching[h] = false
			_release(h)
		_hold(h, pinch_xf, delta)


func _joint_global(t: XRHandTracker, j: XRHandTracker.HandJoint) -> Transform3D:
	return origin.global_transform * t.get_hand_joint_transform(j)


## «Рука» для относительного удержания: точка щипка с ориентацией ладони (или запястья).
func _pinch_transform(t: XRHandTracker, pos: Vector3) -> Transform3D:
	var j := XRHandTracker.HAND_JOINT_PALM
	if (t.get_hand_joint_flags(j) & XRHandTracker.HAND_JOINT_FLAG_ORIENTATION_VALID) == 0:
		j = XRHandTracker.HAND_JOINT_WRIST
	var b := _joint_global(t, j).basis.orthonormalized()
	return Transform3D(b, pos)


func _on_pinch(h: int, t: XRHandTracker, pinch_xf: Transform3D) -> void:
	var b := _nearest_prop(pinch_xf.origin)
	if b != null:
		var other := 1 - h
		if is_instance_valid(_held[other]) and _held[other] == b:
			_release(other)
		# один предмет — одна «рука»: если его держит контроллер, xr_player его отпускает
		if origin.has_method("release_body"):
			origin.release_body(b)
		b.freeze = false
		_held[h] = b
		_held_rel[h] = pinch_xf.affine_inverse() * b.global_transform
		_strain[h] = 0.0
		var sfx = get_tree().get_first_node_in_group("sfx")
		if sfx:
			sfx.play("grab", b.global_position, 0.6)
		return
	if h != LEFT:
		return
	var now := Time.get_ticks_msec()
	if now < _next_spawn_ms:
		return
	_next_spawn_ms = now + int(SPAWN_COOLDOWN * 1000.0)
	# чуть впереди щипка — по направлению от запястья к пальцам
	var wrist := _joint_global(t, XRHandTracker.HAND_JOINT_WRIST).origin
	var dir := pinch_xf.origin - wrist
	dir = dir.normalized() if dir.length_squared() > 0.0001 else -origin.global_basis.z
	sandbox.spawn(sandbox.current_kind(), pinch_xf.origin + dir * SPAWN_OFFSET)


func _hold(h: int, pinch_xf: Transform3D, delta: float) -> void:
	var hv = _held[h]
	if hv == null:
		return
	if not is_instance_valid(hv):
		_release(h)
		return
	var b := hv as RigidBody3D
	var target: Transform3D = pinch_xf * _held_rel[h]
	if b.global_position.distance_squared_to(target.origin) > BREAK_DIST * BREAK_DIST:
		_strain[h] += delta
		if _strain[h] > BREAK_TIME:
			_release(h)
			return
	else:
		_strain[h] = 0.0
	Grab.drive(b, target, delta)


func _release(h: int) -> void:
	_held[h] = null
	_strain[h] = 0.0


func _nearest_prop(pos: Vector3) -> RigidBody3D:
	if _near_q == null:
		_near_q = PhysicsShapeQueryParameters3D.new()
		var s := SphereShape3D.new()
		s.radius = PINCH_RADIUS
		_near_q.shape = s
	_near_q.transform = Transform3D(Basis(), pos)
	var best: RigidBody3D = null
	var best_d := INF
	for hit in get_world_3d().direct_space_state.intersect_shape(_near_q, 16):
		var b := hit["collider"] as RigidBody3D
		if b and b.is_in_group("props"):
			var d := b.global_position.distance_to(pos)
			if d < best_d:
				best = b
				best_d = d
	return best

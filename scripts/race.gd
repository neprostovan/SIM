extends Node3D
## Гоночная трасса вокруг площадки: асфальтовое кольцо, 8 ворот, два трамплина.
## Включается в настройках («Гоночная трасса вокруг площадки», по умолчанию выкл — прежняя карта):
## выключенная трасса невидима и бесплотна, а бортик площадки сплошной.
## Въехал на машине из мастерской в ворота «СТАРТ» — пошёл таймер; ворота по порядку (следующие
## светятся зелёным), снова «СТАРТ» — круг. Рекорд — user://race.cfg. Вышел из машины — заезд сброшен.
## Узел стоит в начале координат мира.

const Missions := preload("res://scripts/missions.gd")
const Extra := preload("res://scripts/extra_props.gd")

const SAVE_PATH := "user://race.cfg"
const GOOD_TIME := 40.0 ## с — задание «быстрый круг»
const ROAD_W := 8.0
## ворота по кругу (по часовой, если смотреть сверху): старт на юге, едем на восток
const GATES: Array[Vector3] = [Vector3(0, 0, 28), Vector3(22, 0, 23), Vector3(29, 0, 0), Vector3(22, 0, -23),
		Vector3(0, 0, -29), Vector3(-22, 0, -23), Vector3(-29, 0, 0), Vector3(-22, 0, 23)]
const RAMPS := [[2, 3], [6, 7]] ## трамплины посередине этих отрезков

var _next := 0
var _racing := false
var _time := 0.0
var _best := 0.0
var _car: Node = null
var _gate_mats: Array[StandardMaterial3D] = []
var _gate_labels: Array[Label3D] = []
var _ui: CanvasLayer
var _label: Label
var _active := true ## не AR
var _enabled := false ## настройка race_track


func setup() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(SAVE_PATH) == OK:
		_best = float(cfg.get_value("race", "best", 0.0))
	_build_road()
	for i in GATES.size():
		_build_gate(i)
	for r in RAMPS:
		var a: Vector3 = GATES[r[0]]
		var b: Vector3 = GATES[r[1]]
		_build_ramp((a + b) * 0.5, (b - a).normalized())
	_build_ui()
	_paint_gates()
	var st = get_tree().get_first_node_in_group("settings")
	if st:
		_enabled = bool(st.get_value("race_track"))
		st.changed.connect(func(k: String, v) -> void:
			if k == "race_track":
				_enabled = bool(v)
				_apply())
	_apply()


## Видимость, столкновения ворот/трамплинов, проезды в бортике — по настройке и AR.
func _apply() -> void:
	var on := _enabled and _active
	visible = on
	for n in find_children("*", "StaticBody3D", true, false):
		(n as StaticBody3D).collision_layer = 1 if on else 0
	for n in find_children("*", "Area3D", true, false):
		(n as Area3D).set_deferred("monitoring", on)
	for plug in get_tree().get_nodes_in_group("border_gap"):
		var sb := plug as StaticBody3D
		sb.visible = not on and _active
		sb.collision_layer = 0 if on else 1
	if not on:
		_cancel()


func is_on() -> bool:
	return _enabled and _active


func set_ar(on: bool) -> void:
	_active = not on
	_apply.call_deferred() # после того, как main.set_ar покажет/спрячет площадку (заглушки бортика — её часть)


## Направление движения через ворота i (средняя касательная).
func _dir_at(i: int) -> Vector3:
	var n := GATES.size()
	return (GATES[(i + 1) % n] - GATES[(i - 1 + n) % n]).normalized()


func _build_road() -> void:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.17, 0.17, 0.19)
	mat.roughness = 0.95
	var line := StandardMaterial3D.new()
	line.albedo_color = Color(0.95, 0.85, 0.3)
	line.roughness = 0.6
	var n := GATES.size()
	for i in n:
		var a := GATES[i]
		var b := GATES[(i + 1) % n]
		var mid := (a + b) * 0.5
		var len := a.distance_to(b)
		var dir := (b - a).normalized()
		var basis := Basis.looking_at(dir, Vector3.UP)
		var seg := MeshInstance3D.new()
		var pm := PlaneMesh.new()
		pm.size = Vector2(ROAD_W, len + ROAD_W * 0.6) # с нахлёстом — без щелей на поворотах
		seg.mesh = pm
		seg.material_override = mat
		seg.transform = Transform3D(basis, mid + Vector3.UP * 0.012)
		seg.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(seg)
		var dash := MeshInstance3D.new()
		var dm := PlaneMesh.new()
		dm.size = Vector2(0.25, len - 2.0)
		dash.mesh = dm
		dash.material_override = line
		dash.transform = Transform3D(basis, mid + Vector3.UP * 0.016)
		dash.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(dash)
	# «шахматка» на старте
	var chk := MeshInstance3D.new()
	var cm := PlaneMesh.new()
	cm.size = Vector2(ROAD_W, 1.2)
	chk.mesh = cm
	var cmat := StandardMaterial3D.new()
	cmat.albedo_texture = _checker()
	cmat.uv1_scale = Vector3(8, 1.2, 1)
	cmat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	chk.material_override = cmat
	chk.transform = Transform3D(Basis.looking_at(_dir_at(0), Vector3.UP), GATES[0] + Vector3.UP * 0.02)
	add_child(chk)


static func _checker() -> ImageTexture:
	var img := Image.create(2, 2, false, Image.FORMAT_RGB8)
	img.set_pixel(0, 0, Color.WHITE)
	img.set_pixel(1, 1, Color.WHITE)
	img.set_pixel(1, 0, Color(0.05, 0.05, 0.05))
	img.set_pixel(0, 1, Color(0.05, 0.05, 0.05))
	return ImageTexture.create_from_image(img)


func _build_gate(i: int) -> void:
	var dir := _dir_at(i)
	var side := dir.cross(Vector3.UP).normalized()
	var root := Node3D.new()
	root.transform = Transform3D(Basis.looking_at(dir, Vector3.UP), GATES[i])
	add_child(root)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.9, 0.9, 0.92)
	mat.emission_enabled = true
	mat.emission = Color(0.2, 1.0, 0.4)
	mat.emission_energy_multiplier = 0.0
	_gate_mats.append(mat)
	var post_mesh := CylinderMesh.new()
	post_mesh.top_radius = 0.18
	post_mesh.bottom_radius = 0.18
	post_mesh.height = 4.0
	post_mesh.radial_segments = 10
	var w := ROAD_W * 0.5 + 0.5
	for s in [-1.0, 1.0]:
		var post := StaticBody3D.new()
		post.position = Vector3(s * w, 2.0, 0)
		var pm := MeshInstance3D.new()
		pm.mesh = post_mesh
		pm.material_override = mat
		post.add_child(pm)
		var cs := CollisionShape3D.new()
		var cy := CylinderShape3D.new()
		cy.radius = 0.18
		cy.height = 4.0
		cs.shape = cy
		post.add_child(cs)
		root.add_child(post)
	var banner := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(w * 2.0 + 0.4, 0.7, 0.15)
	banner.mesh = bm
	banner.material_override = mat
	banner.position = Vector3(0, 4.1, 0)
	root.add_child(banner)
	var lbl := Label3D.new()
	lbl.text = "СТАРТ / ФИНИШ" if i == 0 else str(i)
	lbl.font_size = 96
	lbl.pixel_size = 0.006
	lbl.outline_size = 16
	lbl.modulate = Color(0.1, 0.1, 0.12)
	lbl.outline_modulate = Color(1, 1, 1, 0.6)
	lbl.position = Vector3(0, 4.1, 0.09) # на обращённой к едущему стороне (+Z — навстречу)
	root.add_child(lbl)
	var lbl2 := lbl.duplicate() as Label3D
	lbl2.position = Vector3(0, 4.1, -0.09)
	lbl2.rotation.y = PI
	root.add_child(lbl2)
	_gate_labels.append(lbl)
	var area := Area3D.new()
	var acs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(w * 2.0, 4.0, 2.0)
	acs.shape = box
	acs.position = Vector3(0, 2.0, 0)
	area.add_child(acs)
	area.monitorable = false
	root.add_child(area)
	area.body_entered.connect(_on_gate.bind(i))


func _build_ramp(pos: Vector3, dir: Vector3) -> void:
	var size := Vector3(4.5, 1.1, 5.0)
	var body := StaticBody3D.new()
	# у клина Extra высокий край на -Z: смотрим -Z по ходу движения
	body.transform = Transform3D(Basis.looking_at(dir, Vector3.UP), pos)
	var cs := CollisionShape3D.new()
	var shp := ConvexPolygonShape3D.new()
	shp.points = Extra._wedge_points(size)
	cs.shape = shp
	body.add_child(cs)
	var mi := MeshInstance3D.new()
	mi.mesh = Extra._wedge(size)
	var m := StandardMaterial3D.new()
	m.albedo_color = Color(0.95, 0.45, 0.15)
	m.roughness = 0.7
	mi.material_override = m
	body.add_child(mi)
	add_child(body)


func _build_ui() -> void:
	_ui = CanvasLayer.new()
	_ui.layer = 14
	add_child(_ui)
	_label = Label.new()
	_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_label.offset_top = 92
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", 28)
	_label.add_theme_constant_override("outline_size", 10)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_color_override("font_color", Color(0.6, 1.0, 0.7))
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.visible = false
	_ui.add_child(_label)


func _paint_gates() -> void:
	for i in _gate_mats.size():
		var on := (_racing and i == _next) or (not _racing and i == 0)
		_gate_mats[i].emission_energy_multiplier = 2.5 if on else 0.0
		_gate_mats[i].albedo_color = Color(0.35, 1.0, 0.5) if on else Color(0.9, 0.9, 0.92)


## Машина, на которой сидит игрок (или null).
func _player_car() -> Node:
	var p = get_tree().get_first_node_in_group("player")
	if p == null:
		return null
	var r = p.get("riding")
	return r if r != null and is_instance_valid(r) and r.has_method("drive") else null


func _on_gate(body: Node, i: int) -> void:
	if not is_on():
		return
	var car := _player_car()
	if car == null or body != car:
		return
	if not _racing:
		if i == 0:
			_racing = true
			_car = car
			_time = 0.0
			_next = 1
			_say("Старт!")
	elif i == _next:
		_next = (_next + 1) % GATES.size()
		if i == 0:
			_finish()
			return
		_sfx("tool")
	_paint_gates()


func _finish() -> void:
	var t := _time
	var rec := _best <= 0.0 or t < _best
	if rec:
		_best = t
		var cfg := ConfigFile.new()
		cfg.set_value("race", "best", _best)
		cfg.save(SAVE_PATH)
	Missions.report(get_tree(), "race_lap", 1)
	if t <= GOOD_TIME:
		Missions.report(get_tree(), "race_time_ok", 1)
	_say("Круг %s%s" % [_fmt(t), " — НОВЫЙ РЕКОРД!" if rec else "  (рекорд %s)" % _fmt(_best)])
	var mm = get_tree().get_first_node_in_group("memes")
	if mm and rec:
		mm.play("lucky")
	# сразу следующий круг
	_time = 0.0
	_next = 1
	_paint_gates()


func _cancel() -> void:
	_racing = false
	_car = null
	_next = 0
	if _label:
		_label.visible = false
	if _gate_mats.size() > 0:
		_paint_gates()


static func _fmt(t: float) -> String:
	return "%d:%04.1f" % [int(t) / 60, fmod(t, 60.0)]


func _say(text: String) -> void:
	var main = get_tree().current_scene
	if main and main.has_signal("status_changed"):
		main.status_changed.emit(text)
	_sfx("spawn")


func _sfx(name: String) -> void:
	var s = get_tree().get_first_node_in_group("sfx")
	var p = get_tree().get_first_node_in_group("player")
	if s and p is Node3D:
		s.play(name, (p as Node3D).global_position, 0.8)


func _process(delta: float) -> void:
	if not _racing:
		return
	if _player_car() != _car:
		_cancel()
		return
	_time += delta
	_label.visible = true
	_label.text = "⏱ %s   ворота %d/%d   рекорд %s" % [_fmt(_time), _next if _next > 0 else GATES.size(), GATES.size(),
			_fmt(_best) if _best > 0.0 else "—"]


## Тесты: состояние заезда.
func debug_state() -> Dictionary:
	return {"racing": _racing, "next": _next, "time": _time, "best": _best}

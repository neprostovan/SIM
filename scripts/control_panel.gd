extends RigidBody3D
## Пульт ("control_panel"): тяжёлая металлическая консоль с наклонной панелью, 8 каналов.
## У каждого канала — рычажок, лампочка-индикатор и номер; справа — красная кнопка «АВАРИЯ»
## (выключает все рычаги) и зелёный индикатор «Сеть» (пульт запитан от батареи).
## Электросеть (power.gd): у пульта порты — 0 = вход (любая точка корпуса вне каналов),
## 1..8 = выход канала N (провод, начатый/законченный кликом по рычагу или лампе канала N).
## Вход соединён с выходом N, только когда рычаг N включён (internal_edges()).
## Толчок по рычагу (desktop_player.push / xr_player._push -> toggle_at(точка)) переключает только его.
## Индикатор канала: зелёный — под током, мигает жёлтым — включён, но питания нет, тёмный — выкл.
## Свет — только emission (без OmniLight3D). Положения рычагов не сохраняются.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const CHANNELS := 8
const BASE := Vector3(1.2, 0.4, 0.8)
const DECK := Vector3(1.2, 0.04, 0.62)
const DECK_POS := Vector3(0, 0.42, 0.02)
const DECK_TILT := 0.4 # рад: передний край (+Z, к игроку) ниже
const CH_X0 := -0.5
const CH_DX := 0.12
const LEVER_Z := 0.12
const LAMP_Z := -0.04
const NUM_Z := -0.14
const BTN_POS := Vector3(0.5, 0.0, 0.08)
const NET_POS := Vector3(0.5, 0.0, -0.12)
const LEVER := Vector3(0.025, 0.09, 0.025)
const LEVER_ANGLE := 0.5
const GREEN := Color(0.15, 1.0, 0.3)
const YELLOW := Color(1.0, 0.85, 0.1)
const DARK := Color(0.12, 0.12, 0.12)
const RED := Color(0.9, 0.12, 0.08)

var levers: Array[bool] = []
var _ports := {} # порт -> true (под током), от power.gd
var _deck: Node3D
var _pivots: Array[Node3D] = []
var _lever_mats: Array[StandardMaterial3D] = []
var _lamp_mats: Array[StandardMaterial3D] = []
var _net_mat: StandardMaterial3D
var _blink := 0.0

static var _meshes := {}


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "control_panel")
	Materials.setup_body(self, Materials.METAL, BASE.x * BASE.y * BASE.z, 0.03) # ~27 кг
	if _meshes.is_empty():
		_meshes["base"] = Meshes.rounded_box(BASE)
		_meshes["deck"] = Meshes.rounded_box(DECK)
		_meshes["lever"] = Meshes.rounded_box(LEVER)
		_meshes["socket"] = Meshes.cylinder(0.022, 0.026, 0.02, 10, 1)
		_meshes["lamp"] = Meshes.sphere(0.022, 12, 6)
		_meshes["button"] = Meshes.cylinder(0.055, 0.06, 0.04, 20, 1)
		_meshes["net"] = Meshes.sphere(0.03, 12, 6)
	levers.resize(CHANNELS)
	levers.fill(false)

	var mi := _mi(self, "Mesh", _meshes["base"], Materials.material(Materials.PAINT, Color(0.3, 0.36, 0.33)), Vector3(0, BASE.y * 0.5, 0))
	mi.name = "Mesh"
	_deck = Node3D.new()
	_deck.name = "Deck"
	_deck.position = DECK_POS
	_deck.rotation = Vector3(DECK_TILT, 0, 0)
	add_child(_deck)
	_mi(_deck, "Plate", _meshes["deck"], Materials.shared_material(Materials.METAL, Color(0.5, 0.52, 0.55)))
	var top := DECK.y * 0.5
	for i in CHANNELS:
		var x := _ch_x(i)
		_mi(_deck, "", _meshes["socket"], Materials.shared_material(Materials.METAL, Color(0.15, 0.15, 0.16)), Vector3(x, top + 0.01, LEVER_Z))
		var pv := Node3D.new()
		pv.position = Vector3(x, top + 0.02, LEVER_Z)
		_deck.add_child(pv)
		var lm := Materials.material(Materials.PLASTIC, RED)
		_mi(pv, "", _meshes["lever"], lm, Vector3(0, LEVER.y * 0.5, 0))
		_pivots.append(pv)
		_lever_mats.append(lm)
		var lamp := _glow_mat()
		_mi(_deck, "", _meshes["lamp"], lamp, Vector3(x, top + 0.012, LAMP_Z))
		_lamp_mats.append(lamp)
		_label(str(i + 1), Vector3(x, top + 0.002, NUM_Z), 48)
	_mi(_deck, "Button", _meshes["button"], Materials.shared_material(Materials.PLASTIC, Color(0.85, 0.05, 0.04)), BTN_POS + Vector3(0, top + 0.02, 0))
	_label("АВАРИЯ", BTN_POS + Vector3(0, top + 0.002, 0.1), 32)
	_net_mat = _glow_mat()
	_mi(_deck, "Net", _meshes["net"], _net_mat, NET_POS + Vector3(0, top + 0.015, 0))
	_label("Сеть", NET_POS + Vector3(0, top + 0.002, -0.07), 32)

	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = BASE
	col.shape = bs
	col.position = Vector3(0, BASE.y * 0.5, 0)
	add_child(col)
	var col2 := CollisionShape3D.new()
	var bs2 := BoxShape3D.new()
	bs2.size = Vector3(DECK.x, DECK.y + 0.1, DECK.z) # с запасом под рычаги — луч попадает в канал
	col2.shape = bs2
	col2.transform = _deck.transform * Transform3D(Basis(), Vector3(0, 0.05, 0))
	add_child(col2)
	_apply()


func _ready() -> void:
	set_process(false)


static func _ch_x(i: int) -> float:
	return CH_X0 + i * CH_DX


func _mi(parent: Node, nm: String, m: Mesh, mat: Material, pos := Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	if nm != "":
		mi.name = nm
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = m
	mi.material_override = mat
	mi.position = pos
	Materials.lod(mi, Materials.RANGE_SMALL if parent != self else Materials.RANGE_MEDIUM)
	parent.add_child(mi)
	return mi


func _label(text: String, pos: Vector3, size: int) -> void:
	var l := Label3D.new()
	l.text = text
	l.font_size = size
	l.pixel_size = 0.001
	l.modulate = Color(0.95, 0.95, 0.9)
	l.outline_size = 0
	l.position = pos
	l.rotation = Vector3(-PI * 0.5, 0, 0) # лежит на панели лицом вверх
	l.visibility_range_end = Materials.RANGE_SMALL
	_deck.add_child(l)


static func _glow_mat() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = DARK
	m.roughness = 0.3
	m.emission_energy_multiplier = 2.0
	return m


## Точка в координатах пульта -> координаты панели (Deck).
func _deck_local(local_point: Vector3) -> Vector3:
	return _deck.transform.affine_inverse() * local_point


## Канал 0..7 под точкой (рычаг/лампа/номер) или -1.
func _channel_at(local_point: Vector3) -> int:
	var d := _deck_local(local_point)
	if d.z < NUM_Z - 0.06 or d.z > LEVER_Z + 0.08:
		return -1
	var i := roundi((d.x - CH_X0) / CH_DX)
	if i < 0 or i >= CHANNELS or absf(d.x - _ch_x(i)) > CH_DX * 0.5:
		return -1
	return i


## Порт для power.gd: 1..8 — канал под точкой, иначе 0 (вход).
func port_at(local_point: Vector3) -> int:
	var c := _channel_at(local_point)
	return c + 1 if c >= 0 else 0


func internal_edges() -> Array:
	var e: Array = []
	for i in CHANNELS:
		if levers[i]:
			e.append([0, i + 1])
	return e


func set_ports_powered(ports: Dictionary) -> void:
	_ports = ports
	_apply()


func toggle() -> String:
	return "Пульт: толкните рычаг канала или кнопку АВАРИЯ"


## Толчок в точку (мировые координаты): рычаг канала или кнопка «АВАРИЯ».
func toggle_at(world_pos: Vector3) -> String:
	var lp := to_local(world_pos)
	var d := _deck_local(lp)
	var text := ""
	if Vector2(d.x - BTN_POS.x, d.z - BTN_POS.z).length() < 0.1:
		levers.fill(false)
		text = "Пульт: АВАРИЯ — все каналы выключены"
	else:
		var c := _channel_at(lp)
		if c < 0:
			return toggle()
		levers[c] = not levers[c]
		text = "Пульт: канал %d %s" % [c + 1, "вкл" if levers[c] else "выкл"]
	var s := get_tree().get_first_node_in_group("sfx")
	if s:
		s.play("grab", world_pos, 0.7)
	_apply()
	var pw := get_tree().get_first_node_in_group("power")
	if pw:
		pw.recompute()
	return text


## Для тестов/скриптов: переключить канал 0..7 без луча.
func set_channel(i: int, value: bool) -> void:
	levers[i] = value
	_apply()
	var pw: Node = get_tree().get_first_node_in_group("power") if is_inside_tree() else null
	if pw:
		pw.recompute()


func channel_powered(i: int) -> bool:
	return _ports.has(i + 1) and levers[i]


func _apply() -> void:
	var net := _ports.has(0)
	_set_glow(_net_mat, GREEN if net else DARK, net)
	var blinking := false
	for i in CHANNELS:
		_pivots[i].rotation = Vector3(-LEVER_ANGLE if levers[i] else LEVER_ANGLE, 0, 0)
		_lever_mats[i].albedo_color = GREEN if levers[i] else RED
		if channel_powered(i):
			_set_glow(_lamp_mats[i], GREEN, true)
		elif levers[i]:
			blinking = true
			var phase := fmod(_blink, 0.8) < 0.4
			_set_glow(_lamp_mats[i], YELLOW if phase else DARK, phase)
		else:
			_set_glow(_lamp_mats[i], DARK, false)
	if is_inside_tree():
		set_process(blinking)


static func _set_glow(m: StandardMaterial3D, c: Color, on: bool) -> void:
	m.albedo_color = c
	m.emission_enabled = on
	m.emission = c


func _process(delta: float) -> void:
	var before := fmod(_blink, 0.8) < 0.4
	_blink += delta
	if (fmod(_blink, 0.8) < 0.4) != before:
		_apply()

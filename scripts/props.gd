extends RefCounted
## Фабрика физических предметов песочницы.

const BOMB_SCRIPT := preload("res://scripts/bomb.gd")
const BREAKABLE := preload("res://scripts/breakable.gd")
const GLASS := preload("res://scripts/glass.gd")
const THRUSTER := preload("res://scripts/thruster.gd")
const SEAT := preload("res://scripts/seat.gd")
const RADIO := preload("res://scripts/radio.gd")
const FLASHBANG := preload("res://scripts/flashbang.gd")
const POWER_ITEMS := preload("res://scripts/power_items.gd")
const CONTROL_PANEL := preload("res://scripts/control_panel.gd")
const SCREENS := preload("res://scripts/screens.gd")
const KNIGHT_KIT := preload("res://scripts/knight_kit.gd")
const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

## "super_balloon" и всё после "thruster" — составные конструкции/особые штуки (их создаёт main.gd).
const Sand := preload("res://scripts/sand.gd")
const Garlic := preload("res://scripts/garlic.gd")
const PYRO := preload("res://scripts/pyro.gd")
const Bee := preload("res://scripts/bee.gd")
const EXTRA := preload("res://scripts/extra_props.gd")
const BACTERIA := preload("res://scripts/bacteria.gd")
const CANNON := preload("res://scripts/cannon.gd")
const KINDS: Array[String] = ["box", "ball", "cylinder", "plank", "bouncy", "heavy", "bomb", "crate", "bottle", "pane", "thruster", "seat", "super_balloon", "ragdoll", "car", "balloon", "seesaw", "fan", "sheet", "battery", "switch", "lamp", "control_panel", "tv", "monitor", "camera", "radio", "flashbang", "firecracker", "firework", "spinner", "garlic", "knight_kit", "sand", "bees", "ramp", "trampoline", "cone", "barrel", "tire", "brick", "watermelon", "anvil", "cannon", "house", "crate_tower", "barrel_pyramid", "bacteria"]
const NAMES := {
	"box": "Ящик",
	"ball": "Мяч",
	"cylinder": "Цилиндр",
	"plank": "Доска",
	"bouncy": "Попрыгун",
	"heavy": "Гиря",
	"bomb": "Бомба",
	"crate": "Ломкий ящик",
	"bottle": "Бутылка",
	"pane": "Стекло",
	"thruster": "Двигатель",
	"seat": "Сиденье",
	"radio": "Радио",
	"flashbang": "Светошумовая",
	"knight_kit": "Комплект рыцаря",
	"super_balloon": "Супер-шарик",
	"domino": "Домино",
	"ragdoll": "Манекен",
	"car": "Машинка",
	"balloon": "Шарик",
	"seesaw": "Качели",
	"fan": "Вентилятор",
	"sheet": "Простыня",
	"battery": "Батарея",
	"switch": "Выключатель",
	"lamp": "Лампа",
	"control_panel": "Пульт",
	"tv": "Телевизор",
	"monitor": "Монитор",
	"camera": "Камера",
	"sand": "Песок",
	"firecracker": "Петарда",
	"firework": "Салют",
	"spinner": "Пчёлка (салют)",
	"garlic": "Чесночки",
	"bees": "Пчёлы",
	"ramp": "Трамплин",
	"trampoline": "Батут",
	"cone": "Конус",
	"barrel": "Бочка с топливом",
	"tire": "Покрышка",
	"brick": "Кирпич",
	"watermelon": "Арбуз",
	"anvil": "Наковальня",
	"bacteria": "Бактерия (босс)",
	"cannon": "Пушка",
	"house": "Кирпичный дом",
	"crate_tower": "Башня из ящиков",
	"barrel_pyramid": "Пирамида бочек",
	"house_brick": "Кирпич дома",
	"roof_board": "Доска крыши",
	"cannonball": "Ядро",
}
## Звук удара для sfx.gd; всё, чего нет в списке, — "wood".
const SOUNDS := {"ball": "ball", "bouncy": "bouncy", "heavy": "metal", "bomb": "metal"}

## Материал предмета и доля заполнения объёма (полые предметы легче сплошных).
## Массы — Materials.mass(): объём × плотность × fill × 0.3 (игровой масштаб воды), гиря ≤ 30 кг.
##   box 30 см дерево ~4.9 кг, plank ~2.7, domino ~0.9, ball (полый пластик) ~0.6,
##   bouncy (полый резиновый мяч, как дворовый) ~0.3, bomb (стальной корпус) ~5.9 (при 0.25 в воде почти «висела»: 307 против 300), cylinder (камень) ~13.6,
##   heavy (сталь, реально ~500 кг) -> 30.
const MATERIAL := {
	"box": [Materials.WOOD, 1.0], "plank": [Materials.WOOD, 1.0], "domino": [Materials.WOOD, 1.0],
	"heavy": [Materials.METAL, 1.0], "ball": [Materials.PLASTIC, 0.15], "bouncy": [Materials.RUBBER, 0.13],
	"bomb": [Materials.METAL, 0.35], "cylinder": [Materials.STONE, 1.0],
}
## Мелкие предметы: дальность прорисовки Materials.RANGE_SMALL (остальные — RANGE_MEDIUM).
const SMALL_KINDS := ["ball", "bouncy", "bomb", "domino", "cylinder"]
const ROUND :=["ball", "bouncy", "bomb", "cylinder"]

## Меши и формы общие на все предметы одного вида (их никто не меняет; StandardMaterial3D —
## свой у каждого, текстуры у него общие): меньше аллокаций при спавне и одна форма в Jolt вместо сотни.
static var _meshes := {}
static var _shapes := {}
static var _volumes := {}


static func spawn(parent: Node, kind: String, pos: Vector3, basis: Basis = Basis()) -> RigidBody3D:
	if kind == "crate": # ломкий ящик строит меш и форму сам
		var crate: RigidBody3D = BREAKABLE.new()
		crate.transform = Transform3D(basis, pos)
		parent.add_child(crate)
		var s = parent.get_tree().get_first_node_in_group("sfx")
		if s:
			s.attach(crate, "wood")
		return crate
	if kind == "flashbang": # светошумовая строит меш и форму сама
		var fb: RigidBody3D = FLASHBANG.new()
		fb.transform = Transform3D(basis, pos)
		parent.add_child(fb)
		var fs = parent.get_tree().get_first_node_in_group("sfx")
		if fs:
			fs.attach(fb, "metal")
		return fb
	if kind == "knight_kit": # комплект рыцаря + манекен = босс (knight_kit.gd)
		var kk: RigidBody3D = KNIGHT_KIT.new()
		kk.transform = Transform3D(basis, pos)
		parent.add_child(kk)
		var ks = parent.get_tree().get_first_node_in_group("sfx")
		if ks:
			ks.attach(kk, "metal")
		return kk
	if kind == "radio": # радио строит меш, форму и плеер само
		var rd: RigidBody3D = RADIO.new()
		rd.transform = Transform3D(basis, pos)
		parent.add_child(rd)
		var rs = parent.get_tree().get_first_node_in_group("sfx")
		if rs:
			rs.attach(rd, "wood")
		return rd
	if kind == "seat": # сиденье строит меш и форму само
		var st: RigidBody3D = SEAT.new()
		st.transform = Transform3D(basis, pos)
		parent.add_child(st)
		var ss = parent.get_tree().get_first_node_in_group("sfx")
		if ss:
			ss.attach(st, "wood")
		return st
	if kind == "thruster": # двигатель строит меш, форму, пламя и звук сам
		var thr: RigidBody3D = THRUSTER.new()
		thr.transform = Transform3D(basis, pos)
		parent.add_child(thr)
		var ts = parent.get_tree().get_first_node_in_group("sfx")
		if ts:
			ts.attach(thr, "metal")
		return thr
	if kind == "control_panel": # пульт на 8 каналов (control_panel.gd)
		var cp: RigidBody3D = CONTROL_PANEL.new()
		cp.transform = Transform3D(basis, pos)
		parent.add_child(cp)
		var cps = parent.get_tree().get_first_node_in_group("sfx")
		if cps:
			cps.attach(cp, "metal")
		return cp
	if kind == "battery" or kind == "switch" or kind == "lamp": # электрика (power_items.gd)
		var pi: RigidBody3D = POWER_ITEMS.new()
		pi.setup(kind)
		pi.transform = Transform3D(basis, pos)
		parent.add_child(pi)
		var ps = parent.get_tree().get_first_node_in_group("sfx")
		if ps:
			ps.attach(pi, "metal" if kind != "switch" else "wood")
		return pi
	if kind == "tv" or kind == "monitor" or kind == "camera": # экраны и камера (screens.gd)
		var sc: RigidBody3D = SCREENS.new()
		sc.setup(kind)
		sc.transform = Transform3D(basis, pos)
		parent.add_child(sc)
		var scs = parent.get_tree().get_first_node_in_group("sfx")
		if scs:
			scs.attach(sc, "wood" if kind == "camera" else "metal")
		return sc
	if kind == "bottle" or kind == "pane": # стекло строит меш и форму само
		var glass: RigidBody3D = GLASS.new()
		glass.setup(kind)
		glass.transform = Transform3D(basis, pos)
		parent.add_child(glass)
		var gs = parent.get_tree().get_first_node_in_group("sfx")
		if gs:
			gs.attach(glass, "metal") # звонкий удар (отдельного звука стекла нет)
		return glass

	if kind == "garlic":
		return Garlic.grain(parent, pos) # один чесночок (горсть сыплет main.spawn через Garlic.pour)
	if kind == "bees":
		return Bee.spawn_one(parent, pos) # одна пчела (рой — main.spawn через Bee.swarm)
	if kind == "cannon":
		var cn: RigidBody3D = CANNON.new()
		cn.transform = Transform3D(basis, pos)
		parent.add_child(cn)
		var cns = parent.get_tree().get_first_node_in_group("sfx")
		if cns:
			cns.attach(cn, "metal")
		return cn
	if kind == "cannonball":
		return CANNON.ball(parent, pos)
	if kind == "house_brick" or kind == "roof_board": # кирпичи построек (structures.gd) — при загрузке сохранения
		var st: GDScript = load("res://scripts/structures.gd")
		return st.brick(parent, Transform3D(basis, pos), st.ROOF if kind == "roof_board" else Vector3.ZERO, kind)
	if kind == "bacteria": # босс (bacteria.gd): один на сцене, появляется не вплотную к игроку
		var tree := parent.get_tree()
		if tree.get_first_node_in_group("boss") != null:
			return null
		var at := pos
		var pl = tree.get_first_node_in_group("player")
		if pl is Node3D:
			var from: Vector3 = (pl as Node3D).global_position
			var d := at - from
			d.y = 0.0
			if d.length() < 10.0:
				at = from + (d.normalized() if d.length() > 0.1 else Vector3.FORWARD) * 12.0
		at.y = 0.05
		var bac: RigidBody3D = BACTERIA.new()
		bac.position = at
		parent.add_child(bac)
		return bac
	if kind in EXTRA.KINDS: # трамплин, батут, конус, бочка, покрышка, кирпич, арбуз, наковальня
		var ex: RigidBody3D = EXTRA.new()
		ex.setup(kind)
		ex.transform = Transform3D(basis, pos)
		parent.add_child(ex)
		var exs = parent.get_tree().get_first_node_in_group("sfx")
		if exs:
			exs.attach(ex, {"tire": "bouncy", "cone": "ball", "ramp": "wood", "brick": "wood"}.get(kind, "metal"))
		return ex
	if kind in ["firecracker", "firework", "spinner"]: # пиротехника (pyro.gd)
		var py: RigidBody3D = PYRO.new()
		py.setup(kind)
		py.transform = Transform3D(basis, pos)
		parent.add_child(py)
		var pys = parent.get_tree().get_first_node_in_group("sfx")
		if pys:
			pys.attach(py, "wood")
		return py
	if kind == "sand":
		return Sand.grain(parent, pos) # одно зерно (порцию сыплет main.spawn через Sand.pour)
	if not MATERIAL.has(kind):
		push_warning("Неизвестный предмет: %s" % kind)
		return null
	var body: RigidBody3D = BOMB_SCRIPT.new() if kind == "bomb" else RigidBody3D.new()
	body.add_to_group("props")
	body.set_meta("kind", kind)
	body.continuous_cd = true

	var tint := Color.from_hsv(randf(), 0.45, 0.95)
	match kind:
		"box", "heavy", "plank", "domino":
			var size := Vector3(0.3, 0.3, 0.3)
			if kind == "heavy":
				size = Vector3(0.4, 0.4, 0.4)
				tint = Color(0.62, 0.64, 0.68)
			elif kind == "plank":
				size = Vector3(1.2, 0.05, 0.25)
				tint = Color(0.78, 0.56, 0.35)
			elif kind == "domino":
				size = Vector3(0.22, 0.45, 0.05)
			if not _meshes.has(kind):
				var bs := BoxShape3D.new() # форма — прежний острый бокс, визуал — со скруглёнными рёбрами
				bs.size = size
				_meshes[kind] = Meshes.rounded_box(size)
				_shapes[kind] = bs
				_volumes[kind] = size.x * size.y * size.z
		"ball", "bouncy", "bomb":
			var r := 0.15
			if kind == "bouncy":
				r = 0.12
				tint = Color.from_hsv(randf(), 0.9, 1.0)
			elif kind == "bomb":
				r = 0.12
				tint = Color(0.3, 0.07, 0.06)
			else:
				tint = Color.from_hsv(randf(), 0.6, 0.95)
			if not _meshes.has(kind):
				var ss := SphereShape3D.new()
				ss.radius = r
				_meshes[kind] = Meshes.sphere(r)
				_shapes[kind] = ss
				_volumes[kind] = 4.0 / 3.0 * PI * r * r * r
		"cylinder":
			tint = Color.from_hsv(randf(), 0.12, 0.9) # камень: почти серый с лёгким оттенком
			if not _meshes.has(kind):
				var cs := CylinderShape3D.new()
				cs.radius = 0.12
				cs.height = 0.4
				_meshes[kind] = Meshes.rounded_cylinder(0.12, 0.4)
				_shapes[kind] = cs
				_volumes[kind] = PI * 0.12 * 0.12 * 0.4

	var md: Array = MATERIAL[kind]
	var mat := Materials.material(md[0], tint)
	if kind == "bomb":
		mat.emission_enabled = true
		mat.emission = Color(1.0, 0.1, 0.05)
		mat.emission_energy_multiplier = 3.0
	Materials.setup_body(body, md[0], _volumes[kind], md[1], kind in ROUND)

	var mi := MeshInstance3D.new()
	mi.layers = Materials.PROP_LAYERS
	mi.name = "Mesh"
	mi.mesh = _meshes[kind]
	mi.material_override = mat
	Materials.lod(mi, Materials.RANGE_SMALL if kind in SMALL_KINDS else Materials.RANGE_MEDIUM)
	var col := CollisionShape3D.new()
	col.shape = _shapes[kind]
	body.add_child(mi)
	body.add_child(col)
	body.transform = Transform3D(basis, pos)
	parent.add_child(body)
	var sfx = parent.get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.attach(body, SOUNDS.get(kind, "wood"))
	return body

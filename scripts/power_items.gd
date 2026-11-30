extends RigidBody3D
## Электрические предметы: батарея ("battery"), выключатель ("switch"), лампа ("lamp").
## setup(kind) зовут ДО add_child (как glass.gd). Соединяются инструментом «Провод» (см. power.gd).
##   battery — всегда источник; корпус с зелёной полосой-индикатором.
##   switch  — рычажок; толчок (ПКМ / толчок в XR) вызывает toggle(): рычаг и цвет красный/зелёный.
##   lamp    — колба: при питании светится (emission) и, если power.gd разрешил, светит OmniLight3D.
## Положение выключателя не сохраняется (после загрузки — выкл).

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const BATTERY := Vector3(0.16, 0.26, 0.16)
const SWITCH_BASE := Vector3(0.2, 0.05, 0.14)
const LEVER := Vector3(0.03, 0.12, 0.03)
const LEVER_ANGLE := 0.5 # рад
const LAMP_BASE_R := 0.05
const LAMP_BASE_H := 0.08
const BULB_R := 0.075
const ON_COLOR := Color(0.2, 0.9, 0.3)
const OFF_COLOR := Color(0.9, 0.15, 0.1)
const BULB_COLOR := Color(1.0, 0.85, 0.5)
const BATTERY_CAP := Vector3(BATTERY.x, 0.05, BATTERY.z) # медный колпачок (визуал)
const GLASS_OFF := Color(0.92, 0.9, 0.82, 0.32) # колба без тока: прозрачное стекло, видна нить
const FILAMENT_OFF := Color(0.18, 0.16, 0.14)
const FILAMENT_ON := Color(1.0, 0.9, 0.65)

var kind := "battery"
var on := false # выключатель: положение
var powered := false # лампа: есть ток

var _lever: Node3D
var _lever_mat: StandardMaterial3D
var _bulb_mat: StandardMaterial3D
var _filament_mat: StandardMaterial3D
var _light: OmniLight3D

static var _meshes := {}
## Общие материалы деталей, которые никто не перекрашивает (не "Mesh", не меняются по состоянию)
static var _deco := {}


static func _deco_mat(key: String) -> StandardMaterial3D:
	if _deco.has(key):
		return _deco[key]
	var m: StandardMaterial3D
	match key:
		"copper": # медь/латунь колпачка батареи: полированный металл
			m = Materials.material(Materials.METAL, Color(0.85, 0.5, 0.28))
			m.roughness = 0.6
		"plate": # тёмная накладка выключателя под рычажком
			m = Materials.material(Materials.PLASTIC, Color(0.12, 0.12, 0.13))
			m.roughness = 0.6
		"socket": # цоколь лампы: латунь с винтовой резьбой «шлифовкой»
			m = Materials.material(Materials.METAL, Color(0.78, 0.68, 0.42))
			m.roughness = 0.55
	_deco[key] = m
	return m


func setup(k: String) -> void:
	kind = k
	add_to_group("props")
	set_meta("kind", k)
	continuous_cd = true
	match k:
		"battery":
			_build_battery()
		"switch":
			_build_switch()
		_:
			kind = "lamp"
			set_meta("kind", "lamp")
			_build_lamp()


func _mesh(key: String, maker: Callable) -> Mesh:
	if not _meshes.has(key):
		_meshes[key] = maker.call()
	return _meshes[key]


func _add_mi(nm: String, m: Mesh, mat: Material, pos := Vector3.ZERO) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.name = nm
	mi.layers = Materials.PROP_LAYERS
	mi.mesh = m
	mi.material_override = mat
	mi.position = pos
	Materials.lod(mi, Materials.RANGE_SMALL)
	add_child(mi)
	return mi


func _add_box_shape(size: Vector3, pos := Vector3.ZERO) -> void:
	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = size
	col.shape = bs
	col.position = pos
	add_child(col)


static func _unshaded(c: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = c
	return m


func _build_battery() -> void:
	Materials.setup_body(self, Materials.METAL, BATTERY.x * BATTERY.y * BATTERY.z, 0.25)
	# корпус — свой материал ("Mesh" подсвечивают/красят): гладкий пластик-плёнка без металлика
	var shell := Materials.material(Materials.PAINT, Color(0.16, 0.17, 0.2))
	shell.metallic = 0.0
	shell.roughness = 0.38
	_add_mi("Mesh", _mesh("battery", func() -> Mesh: return Meshes.rounded_box(BATTERY)), shell)
	# медный «колпачок» сверху: тот же скруглённый бокс, на 2 мм толще (то же внутреннее ядро — без z-fighting)
	var cap := BATTERY_CAP + Vector3(0.004, 0.0, 0.004)
	_add_mi("Cap", _mesh("battery_cap", func() -> Mesh:
			return Meshes.rounded_box(cap, Meshes.BEVEL * minf(BATTERY.x, BATTERY.z) + 0.002)),
			_deco_mat("copper"), Vector3(0, BATTERY.y * 0.5 - BATTERY_CAP.y * 0.5 + 0.002, 0))
	# полоса-индикатор на передней грани
	var band := _add_mi("Band", _mesh("battery_band", func() -> Mesh:
			var bm := BoxMesh.new()
			bm.size = Vector3(BATTERY.x * 0.7, 0.03, 0.01)
			return bm), _unshaded(ON_COLOR), Vector3(0, BATTERY.y * 0.25, BATTERY.z * 0.5 + 0.002))
	band.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# клемма сверху
	_add_mi("Terminal", _mesh("battery_term", func() -> Mesh: return Meshes.cylinder(0.025, 0.025, 0.03, 10, 1)),
			Materials.shared_material(Materials.METAL, Color(0.8, 0.65, 0.3)), Vector3(0, BATTERY.y * 0.5 + 0.015, 0))
	_add_box_shape(BATTERY)


func _build_switch() -> void:
	Materials.setup_body(self, Materials.PLASTIC, SWITCH_BASE.x * SWITCH_BASE.y * SWITCH_BASE.z + 0.0002)
	_add_mi("Mesh", _mesh("switch", func() -> Mesh: return Meshes.rounded_box(SWITCH_BASE)),
			Materials.material(Materials.PLASTIC, Color(0.85, 0.85, 0.82)))
	_lever = Node3D.new()
	_lever.name = "Lever"
	_lever.position = Vector3(0, SWITCH_BASE.y * 0.5, 0)
	add_child(_lever)
	# накладка под рычажком (тонкая, поверх верхней грани)
	_add_mi("Plate", _mesh("switch_plate", func() -> Mesh:
			return Meshes.rounded_box(Vector3(0.08, 0.006, 0.07))),
			_deco_mat("plate"), Vector3(0, SWITCH_BASE.y * 0.5 + 0.002, 0))
	# рычажок: глянцевый пластик с лёгким свечением своего цвета (видно, вкл или выкл)
	_lever_mat = Materials.material(Materials.PLASTIC, OFF_COLOR)
	_lever_mat.roughness = 0.3
	_lever_mat.emission_enabled = true
	_lever_mat.emission_energy_multiplier = 0.35
	var lm := MeshInstance3D.new()
	lm.layers = Materials.PROP_LAYERS
	lm.mesh = _mesh("lever", func() -> Mesh: return Meshes.rounded_box(LEVER))
	lm.material_override = _lever_mat
	lm.position = Vector3(0, LEVER.y * 0.5, 0)
	Materials.lod(lm, Materials.RANGE_SMALL)
	_lever.add_child(lm)
	_add_box_shape(SWITCH_BASE)
	_add_box_shape(Vector3(0.05, LEVER.y * 0.8, 0.05), Vector3(0, SWITCH_BASE.y * 0.5 + LEVER.y * 0.4, 0))
	_apply_switch()


func _build_lamp() -> void:
	Materials.setup_body(self, Materials.METAL, PI * LAMP_BASE_R * LAMP_BASE_R * LAMP_BASE_H + 0.0015, 0.4)
	var y0 := -(LAMP_BASE_H + BULB_R * 2.0) * 0.5
	_add_mi("Mesh", _mesh("lamp_base", func() -> Mesh: return Meshes.rounded_cylinder(LAMP_BASE_R, LAMP_BASE_H)),
			Materials.material(Materials.METAL, Color(0.55, 0.56, 0.6)), Vector3(0, y0 + LAMP_BASE_H * 0.5, 0))
	# цоколь: латунное кольцо между основанием и колбой
	_add_mi("Socket", _mesh("lamp_socket", func() -> Mesh:
			return Meshes.cylinder(BULB_R * 0.5, LAMP_BASE_R * 0.85, 0.024, 12, 1)),
			_deco_mat("socket"), Vector3(0, y0 + LAMP_BASE_H + 0.008, 0))
	# колба — стекло: прозрачная (видна нить), под током светится и мутнеет почти до непрозрачной.
	# Прозрачность — обычный альфа-блендинг (без SCREEN_TEXTURE), режим не меняется — только цвет.
	_bulb_mat = StandardMaterial3D.new()
	_bulb_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_bulb_mat.albedo_color = GLASS_OFF
	_bulb_mat.roughness = 0.05
	_bulb_mat.metallic_specular = 0.9
	_bulb_mat.rim_enabled = true # стекло ярче по краю силуэта
	_bulb_mat.rim = 0.6
	_bulb_mat.rim_tint = 0.3
	_bulb_mat.emission = Color(1.0, 0.8, 0.45)
	_bulb_mat.emission_energy_multiplier = 3.0
	var bulb_pos := Vector3(0, y0 + LAMP_BASE_H + BULB_R * 0.9, 0)
	# нить накала внутри (непрозрачная, рисуется до стекла): без освещения — цвет задаёт состояние
	_filament_mat = StandardMaterial3D.new()
	_filament_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_filament_mat.albedo_color = FILAMENT_OFF
	var fil := _add_mi("Filament", _mesh("lamp_filament", func() -> Mesh:
			return Meshes.cylinder(0.004, 0.004, BULB_R * 0.7, 6, 1)), _filament_mat, bulb_pos)
	fil.rotation = Vector3(0, 0, PI * 0.5)
	fil.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var bulb := _add_mi("Bulb", _mesh("bulb", func() -> Mesh: return Meshes.sphere(BULB_R, 16, 8)), _bulb_mat, bulb_pos)
	bulb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_light = OmniLight3D.new()
	_light.light_color = Color(1.0, 0.82, 0.55)
	_light.light_energy = 1.2
	_light.omni_range = 4.0
	_light.shadow_enabled = false
	_light.position = bulb.position
	_light.visible = false
	add_child(_light)
	var col := CollisionShape3D.new()
	var cs := CylinderShape3D.new()
	cs.radius = BULB_R
	cs.height = LAMP_BASE_H + BULB_R * 2.0
	col.shape = cs
	add_child(col)
	_apply_lamp()


## Толчок. Выключатель — щёлкнуть; батарея/лампа — подсказка.
func toggle() -> String:
	if kind != "switch":
		return "%s: подключите проводом (инструмент «Провод»)" % ("Батарея" if kind == "battery" else "Лампа")
	on = not on
	_apply_switch()
	var s := get_tree().get_first_node_in_group("sfx")
	if s:
		s.play("grab", global_position, 0.7)
	var pw := get_tree().get_first_node_in_group("power")
	if pw:
		pw.recompute()
	return "Выключатель: %s" % ("вкл" if on else "выкл")


func set_powered(p: bool) -> void:
	if kind != "lamp" or powered == p:
		return
	powered = p
	_apply_lamp()


## Живой свет (power.gd разрешает не больше MAX_LIGHTS одновременно).
func set_light(enabled: bool) -> void:
	if _light:
		_light.visible = enabled and powered


func _apply_switch() -> void:
	_lever.rotation = Vector3(0, 0, -LEVER_ANGLE if on else LEVER_ANGLE)
	_lever_mat.albedo_color = ON_COLOR if on else OFF_COLOR
	_lever_mat.emission = _lever_mat.albedo_color


func _apply_lamp() -> void:
	_bulb_mat.emission_enabled = powered
	_bulb_mat.albedo_color = Color(BULB_COLOR, 0.88) if powered else GLASS_OFF
	_filament_mat.albedo_color = FILAMENT_ON if powered else FILAMENT_OFF
	if not powered:
		_light.visible = false

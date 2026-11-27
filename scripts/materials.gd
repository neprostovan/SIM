extends RefCounted
## Материалы предметов: визуал (StandardMaterial3D с процедурными текстурами) + физика
## (PhysicsMaterial) + масса по плотности. Всё статическое и кэшируется.
##
##   const Materials := preload("res://scripts/materials.gd")
##   mi.material_override = Materials.material(Materials.WOOD, tint)  # свой материал, общие текстуры
##   Materials.setup_body(body, Materials.WOOD, volume)               # физматериал, масса, демпфинг
##
## Текстуры (NoiseTexture2D 256x256: albedo-вариации, normal map из того же шума, у металла —
## roughness-вариации) создаются ОДИН раз — все сразу (warmup) при первом предмете на старте сцены —
## и генерируются в фоновых потоках NoiseTexture2D (см. _tex): ни старт, ни спавн не фризят.
## Предметы получают копию полей шаблона: StandardMaterial3D у каждого свой (цвет-тинт через albedo_color, подсветка emission в tools/xr не задевает
## соседей), а ссылки на текстуры — общие.
##
## Массы: объём × реальная плотность × fill (доля заполнения: полые мяч/ящик) × DENSITY_SCALE.
## DENSITY_SCALE = 0.3 — тот же масштаб, что у воды в water.gd (WATER_DENSITY 300 вместо 1000),
## поэтому «тонет/плывёт» как в жизни: дерево и полые мячи плавают, камень и сталь тонут.
## (water.gd считает плотность как масса / объём AABB меша — для шаров это ×0.52 от настоящей.)
## Стальная гиря 40 см вышла бы ~150 кг (реально ~500) — гравипушка/магнит/руки её бы не сдвинули,
## поэтому масса ограничена MAX_MASS = 30 кг (как раньше у гири).

const WOOD := "wood" # дерево
const METAL := "metal" # металл
const RUBBER := "rubber" # резина
const PLASTIC := "plastic" # пластик
const STONE := "stone" # камень
const PAINT := "paint" # краска (крашеный корпус)

## Визуальный слой всех мешей предметов: только слой 2 (бит 1 снят), чтобы ReflectionProbe
## "Reflections" (UPDATE_ONCE, cull_mask = 1) не запекал стартовые предметы — иначе «призраки» на глянце.
const PROP_LAYERS := 2
const TEX_SIZE := 256 # мобилки/Quest: 256² × 2–3 текстуры на материал, с мипмапами
const DENSITY_SCALE := 0.3
const MIN_MASS := 0.05
const MAX_MASS := 30.0
const LINEAR_DAMP := 0.05
const ANGULAR_DAMP := 0.1 # плоские/угловатые: как дефолт проекта
const ROLL_DAMP := 0.5 # круглые: имитация сопротивления качению, чтобы шары не катились вечно

## density — реальная, кг/м³; f/b/rough/absorbent — PhysicsMaterial; остальное — визуал.
const DEFS := {
	WOOD: {"density": 600.0, "f": 0.5, "b": 0.1, "rough": false, "absorbent": true,
		"roughness": 0.78, "metallic": 0.0, "bump": 2.5, "uv": Vector3(3.0, 0.75, 1.0)},
	METAL: {"density": 7800.0, "f": 0.4, "b": 0.05, "rough": false, "absorbent": false,
		"roughness": 1.0, "metallic": 1.0, "bump": 0.6, "uv": Vector3(1.0, 6.0, 1.0)},
	RUBBER: {"density": 1100.0, "f": 0.9, "b": 0.8, "rough": true, "absorbent": false,
		"roughness": 0.85, "metallic": 0.0, "bump": 1.2, "uv": Vector3(2.0, 2.0, 1.0)},
	PLASTIC: {"density": 950.0, "f": 0.35, "b": 0.3, "rough": false, "absorbent": false,
		"roughness": 0.42, "metallic": 0.0, "bump": 0.35, "uv": Vector3(1.0, 1.0, 1.0)},
	STONE: {"density": 2500.0, "f": 0.7, "b": 0.05, "rough": true, "absorbent": false,
		"roughness": 0.92, "metallic": 0.0, "bump": 5.0, "uv": Vector3(1.5, 1.5, 1.0)},
	PAINT: {"density": 1200.0, "f": 0.45, "b": 0.15, "rough": false, "absorbent": false,
		"roughness": 0.28, "metallic": 0.35, "bump": 0.25, "uv": Vector3(2.0, 2.0, 1.0)},
}

## Дальность прорисовки предметов (м): мелкие (шарики, домино, кегли, обломки) / средние. Площадка — без лимита.
## Единое место констант; Quality.apply задаёт range_scale (телефон 0.7) и small_shadow_off.
const RANGE_SMALL := 35.0
const RANGE_MEDIUM := 60.0
const RANGE_MARGIN := 3.0 # гистерезис на границе, без фейда (fade DISABLED — не удваивает отрисовку)
const SMALL_SHADOW_SIZE := 0.15 # м: на телефоне меши мельче (по длинной оси) тень не отбрасывают
static var range_scale := 1.0
static var small_shadow_off := false

static var _templates := {} # имя -> StandardMaterial3D (шаблон с общими текстурами)
static var _shared := {} # "имя|тинт" -> StandardMaterial3D (для деталей, которые никто не красит)
static var _phys := {} # имя -> PhysicsMaterial


## Свой материал предмета (для "Mesh": его меняют save_load/tools/xr), текстуры общие.
static func material(name: String, tint: Color) -> StandardMaterial3D:
	# копируем поля вручную: Resource.duplicate() в ~10 раз медленнее (≈0.2 мс против 0.02 мс),
	# на спавне 150 предметов это заметный фриз
	var t := _template(name)
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = t.roughness
	m.metallic = t.metallic
	m.uv1_scale = t.uv1_scale
	m.albedo_texture = t.albedo_texture
	m.normal_enabled = true
	m.normal_texture = t.normal_texture
	m.roughness_texture = t.roughness_texture
	return m


## Дальность прорисовки и тень меша предмета. base — RANGE_SMALL/RANGE_MEDIUM; shadow=false — тень выкл всегда.
## Значения пересчитываются в apply_profile при смене профиля качества.
static func lod(mi: MeshInstance3D, base: float, shadow := true) -> void:
	mi.set_meta("lod_base", base)
	mi.set_meta("lod_shadow", shadow)
	_apply_lod(mi)


## Применяет range_scale/small_shadow_off ко всем мешам с lod() в поддереве (предметы, созданные до Quality.apply).
static func apply_profile(node: Node) -> void:
	if node is MeshInstance3D and node.has_meta("lod_base"):
		_apply_lod(node)
	for c in node.get_children():
		apply_profile(c)


static func _apply_lod(mi: MeshInstance3D) -> void:
	mi.visibility_range_end = float(mi.get_meta("lod_base")) * range_scale
	mi.visibility_range_end_margin = RANGE_MARGIN
	mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
	var shadow: bool = mi.get_meta("lod_shadow")
	if shadow and small_shadow_off and mi.mesh != null and mi.mesh.get_aabb().get_longest_axis_size() < SMALL_SHADOW_SIZE:
		shadow = false
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Общий материал для неизменяемых деталей (каркас, колёса, лопасти, обломки).
static func shared_material(name: String, tint: Color) -> StandardMaterial3D:
	var key := "%s|%s" % [name, tint.to_html()]
	if not _shared.has(key):
		_shared[key] = material(name, tint)
	return _shared[key]


## PhysicsMaterial, общий на материал.
static func physics(name: String) -> PhysicsMaterial:
	if not _phys.has(name):
		var d: Dictionary = DEFS[name]
		var pm := PhysicsMaterial.new()
		pm.friction = d["f"]
		pm.bounce = d["b"]
		pm.rough = d["rough"]
		pm.absorbent = d["absorbent"]
		_phys[name] = pm
	return _phys[name]


## Масса по объёму (м³) и плотности; fill — доля заполнения для полых предметов.
static func mass(name: String, volume: float, fill := 1.0) -> float:
	var d: Dictionary = DEFS[name]
	return clampf(volume * float(d["density"]) * fill * DENSITY_SCALE, MIN_MASS, MAX_MASS)


## Физматериал + масса (если volume > 0) + демпфинг. round — шары/цилиндры (сопротивление качению).
static func setup_body(body: PhysicsBody3D, name: String, volume := 0.0, fill := 1.0, round := false) -> void:
	if body is RigidBody3D:
		var rb := body as RigidBody3D
		rb.physics_material_override = physics(name)
		if volume > 0.0:
			rb.mass = mass(name, volume, fill)
		# REPLACE: значения ровно такие, без прибавки дефолта проекта (0.1/0.1)
		rb.linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
		rb.angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
		rb.linear_damp = LINEAR_DAMP
		rb.angular_damp = ROLL_DAMP if round else ANGULAR_DAMP
	elif body is StaticBody3D:
		(body as StaticBody3D).physics_material_override = physics(name)


# --- Внутреннее ---

## Создаёт шаблоны (и текстуры) всех материалов сразу — при первом же предмете на старте сцены,
## а не в момент, когда игрок впервые заспавнит гирю или машинку.
static func warmup() -> void:
	if _templates.size() == DEFS.size():
		return
	for n: String in DEFS:
		if not _templates.has(n):
			_templates[n] = _build_template(n)


static func _template(name: String) -> StandardMaterial3D:
	if not _templates.has(name):
		warmup()
	return _templates[name]


static func _build_template(name: String) -> StandardMaterial3D:
	var d: Dictionary = DEFS[name]
	var m := StandardMaterial3D.new()
	m.roughness = d["roughness"]
	m.metallic = d["metallic"]
	m.uv1_scale = d["uv"]
	var noise := _noise(name)
	if name != PAINT: # краска — ровный цвет, только лёгкая «апельсиновая корка» в нормалях
		m.albedo_texture = _tex(noise, _albedo_ramp(name), false, 0.0)
	m.normal_enabled = true
	m.normal_texture = _tex(noise, null, true, d["bump"])
	if name == METAL: # пятна/потёртости: шероховатость гуляет 0.25..0.6
		m.roughness_texture = _tex(noise, _ramp([0.0, 1.0], [Color(0.25, 0.25, 0.25), Color(0.6, 0.6, 0.6)]), false, 0.0)
	return m


static func _noise(name: String) -> FastNoiseLite:
	var n := FastNoiseLite.new()
	n.seed = hash(name) & 0xFFFF
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	match name:
		WOOD: # крупные плавные пятна + uv1_scale (3, 0.75) вытягивает их в волокна
			# (domain warp смотрелся чуть живее, но удваивал время генерации — не стоит того)
			n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
			n.frequency = 0.012
			n.fractal_octaves = 3
		METAL: # мелкая высокочастотная рябь, uv (1, 6) — шлифовка вдоль одной оси
			n.noise_type = FastNoiseLite.TYPE_SIMPLEX
			n.frequency = 0.06
			n.fractal_octaves = 3
		RUBBER:
			n.noise_type = FastNoiseLite.TYPE_SIMPLEX
			n.frequency = 0.12
			n.fractal_octaves = 2
		PLASTIC:
			n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
			n.frequency = 0.02
			n.fractal_octaves = 2
		STONE:
			n.noise_type = FastNoiseLite.TYPE_CELLULAR
			n.frequency = 0.03
			n.fractal_octaves = 3
		_:
			n.noise_type = FastNoiseLite.TYPE_SIMPLEX
			n.frequency = 0.08
			n.fractal_octaves = 1
	return n


## Albedo — светлые оттенки (множитель к albedo_color), чтобы тинт задавал основной цвет.
static func _albedo_ramp(name: String) -> Gradient:
	match name:
		WOOD: # чередующиеся светлые/тёмные полосы -> годичные кольца/волокна
			var offs: Array[float] = []
			var cols: Array[Color] = []
			for i in 7:
				offs.append(i / 6.0)
				var v := 1.0 if i % 2 == 0 else 0.72
				cols.append(Color(v, v * 0.97, v * 0.93))
			return _ramp(offs, cols)
		METAL:
			return _ramp([0.0, 1.0], [Color(0.86, 0.86, 0.88), Color(1, 1, 1)])
		RUBBER:
			return _ramp([0.0, 1.0], [Color(0.88, 0.88, 0.88), Color(1, 1, 1)])
		PLASTIC:
			return _ramp([0.0, 1.0], [Color(0.94, 0.94, 0.94), Color(1, 1, 1)])
		STONE:
			return _ramp([0.0, 0.5, 1.0], [Color(0.62, 0.6, 0.58), Color(0.85, 0.84, 0.82), Color(1, 1, 1)])
	return null


static func _ramp(offsets: Array, colors: Array) -> Gradient:
	var g := Gradient.new()
	g.offsets = PackedFloat32Array(offsets)
	g.colors = PackedColorArray(colors)
	return g


## Первая генерация NoiseTexture2D идёт синхронно в главном потоке (все 13 текстур ≈ 0.3–0.5 с на ПК,
## на Quest/телефоне — заметно дольше), последующие — в своём потоке. Поэтому первую делаем на 1x1
## (мгновенно), а настоящий размер ставим, когда она готова (сигнал changed), — он уже генерируется
## в фоновом потоке, без фриза. Пока идёт генерация (доли секунды на старте), текстура 1x1.
static func _tex(noise: FastNoiseLite, ramp: Gradient, normal: bool, bump: float) -> NoiseTexture2D:
	var t := NoiseTexture2D.new()
	t.width = 1
	t.height = 1
	# changed приходит изнутри _update_texture, пока update_queued ещё true, — новый размер
	# выставляем отложенно, иначе запрос на перегенерацию потеряется
	t.changed.connect(func() -> void:
		(func() -> void:
			t.width = TEX_SIZE
			t.height = TEX_SIZE).call_deferred(), CONNECT_ONE_SHOT)
	t.seamless = true
	t.generate_mipmaps = true
	t.noise = noise
	if normal:
		t.as_normal_map = true
		t.bump_strength = bump
	elif ramp:
		t.color_ramp = ramp
	return t

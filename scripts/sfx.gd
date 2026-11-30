extends Node
## Звуки песочницы: записанные CC0-сэмплы из res://sounds/ (удары по материалам, стекло, шаги, выстрелы,
## взрывы — см. sounds/LICENSES.md) + процедурный синтез остального. Всё готовится один раз в _ready.
## Нет файла (удалили, не импортирован) — звук синтезируется как раньше (ResourceLoader.exists).
##
## Подключение:
##   main.gd:   const Sfx := preload("res://scripts/sfx.gd")
##              var sfx: Node
##              # в _ready ДО спавна предметов:
##              sfx = Sfx.new(); sfx.name = "Sfx"; add_child(sfx)
##              # звуки: sfx.play("spawn", pos), sfx.play("grab", pos), sfx.play("explosion", pos)
##   props.gd:  в spawn() после parent.add_child(body):
##              var sfx = parent.get_tree().get_first_node_in_group("sfx")
##              if sfx: sfx.attach(body, "metal" if kind in ["heavy", "bomb"] else ("ball" if kind == "ball" else ("bouncy" if kind == "bouncy" else "wood")))
##   bomb.gd:   в explode(): var sfx = get_tree().get_first_node_in_group("sfx"); if sfx: sfx.play("explosion", global_position)
##
## Реализм: у каждого материала несколько вариаций × две версии (soft — лёгкий удар, hard — тяжёлый с «телом»);
## сила удара выбирает версию, pitch и громкость, один вариант не звучит дважды подряд. Скольжение — тихий
## шорох (до 2 голосов), высота шороха — по материалу. Затухание по расстоянию — inverse_square, взрывы и
## выстрелы идут через шину "Reverb" (лёгкая реверберация). Взрыв-сэмпл подкрепляется синтезированным
## низким гулом (LAYERS), разбитое стекло — вторым слоем осколков.
## Материалы attach(): wood, metal, ball, bouncy, rubber, plastic, stone, glass (+ синонимы в MAT_ALIAS).

const RATE := 22050
const POOL_SIZE := 16
const MIN_DB := -30.0
const HIT_MIN_SPEED := 0.6 # м/с — тише этого удар не слышен
const HIT_FULL_SPEED := 6.0 # м/с — полная громкость
const HIT_COOLDOWN_MS := 80
## Не больше стольких одновременных голосов одного звука: при взрыве 20 бомб иначе пул из 16
## забивается одинаковыми взрывами (клиппинг), а каждый новый удар обрывает только что начавшийся.
const MAX_SAME := 3
const MAX_SAME_EXPLOSION := 4
const MATS: Array[String] = ["wood", "metal", "ball", "bouncy", "rubber", "plastic", "stone", "glass_hit"]
## Материал attach() → звук удара. "glass" — это звук РАЗБИТОГО стекла, поэтому удар стекла — "glass_hit".
## Неизвестный материал звучит как дерево.
const MAT_ALIAS := {"glass": "glass_hit", "ice": "glass_hit", "paint": "plastic", "heavy": "metal",
	"steel": "metal", "concrete": "stone", "rock": "stone"}
const VARIANTS := 3
## Сэмплы: звук → [soft-файлы, hard-файлы] (имена в SND_DIR без ".ogg"). Пустой список берёт другой.
## Загружаются один раз в _ready; если ни одного файла нет — звук синтезируется.
const SND_DIR := "res://sounds/"
const SAMPLES := {
	"wood": [["wood_soft_1", "wood_soft_2", "wood_soft_3"], ["wood_hard_1", "wood_hard_2", "wood_hard_3"]],
	"metal": [["metal_soft_1", "metal_soft_2", "metal_soft_3"], ["metal_hard_1", "metal_hard_2", "metal_hard_3"]],
	"stone": [["stone_soft_1", "stone_soft_2", "stone_soft_3"], ["stone_hard_1", "stone_hard_2", "stone_hard_3"]],
	"plastic": [["plastic_soft_1", "plastic_soft_2", "plastic_soft_3"], ["plastic_hard_1", "plastic_hard_2"]],
	"glass_hit": [["glass_hit_1", "glass_hit_2", "glass_hit_3"], []],
	"glass": [["glass_break_2", "glass_break_3"], ["glass_break_1"]],
	"glass_shards": [["glass_break_2", "glass_break_3", "glass_hit_1", "glass_hit_3"], []],
	"step": [["step_1", "step_2", "step_3", "step_4", "step_5"], []],
	"land": [["land_1", "land_2", "land_3"], []],
	"impact": [["impact_1", "plastic_soft_1", "plastic_soft_3"], []],
	"tool": [["tool_1", "tool_2", "tool_3"], []],
	"delete": [["delete_1"], []],
	"explosion": [["explosion_3", "explosion_4"], ["explosion_1", "explosion_2", "explosion_3", "explosion_4"]],
	"shot_pistol": [["shot_light_1", "shot_light_2"], []],
	"shot_ak": [["shot_light_1", "shot_light_2"], []],
	"shot_shotgun": [["shot_light_3", "shot_heavy_1"], []],
	"shot_sniper": [["shot_heavy_2", "shot_heavy_3"], []],
}
## Только для сэмплов: множитель громкости и базовый pitch (одни и те же записи звучат как разное оружие).
const GAIN := {"step": 0.75, "land": 0.9, "tool": 0.55, "impact": 0.8, "glass_hit": 0.7, "glass_shards": 0.5,
	"delete": 0.7, "plastic": 0.85, "stone": 0.95}
const PITCH := {"shot_pistol": 1.12, "shot_ak": 0.96, "shot_shotgun": 0.86, "shot_sniper": 0.92,
	"land": 0.85, "delete": 0.9, "glass_hit": 1.05}
## Второй слой: звук → [слой, доля громкости]. Слой играет, только если он есть (см. _ready).
const LAYERS := {"explosion": ["boom_sub", 0.75], "glass": ["glass_shards", 1.0]}
## Громкие звуки (слышно издалека, шина Reverb, свой лимит одинаковых); плюс все "shot*".
const LOUD := {"explosion": true, "boom_sub": true}
## Высота шороха скольжения по материалу (металл скрежещет выше, резина — глухо)
const FRIC_PITCH := {"metal": 1.45, "stone": 1.15, "plastic": 1.2, "glass_hit": 1.6, "rubber": 0.6,
	"ball": 0.7, "bouncy": 0.7, "wood": 1.0}
const HARD_THRESHOLD := 0.5 # k удара: выше — «тяжёлая» версия звука
## Затухание по расстоянию (метры): inverse_square, unit_size — расстояние, на котором звук ещё полный.
const UNIT_HIT := 2.0
const UNIT_EXPLOSION := 8.0
const MAX_DIST := 60.0
const REVERB_BUS := &"Reverb"
## Скольжение
const SLIDE_MIN_SPEED := 0.5
const SLIDE_MIN_SQ := SLIDE_MIN_SPEED * SLIDE_MIN_SPEED
const SLIDE_VOLUME := 0.3
const SLIDE_VOICES := 2
const NZ_SIZE := 4096 # степень двойки (индексация через & (NZ_SIZE - 1))

## streams[имя] = [soft: Array[AudioStream], hard: Array[AudioStream]] (WAV-синтез или ogg-сэмплы)
var streams := {}
var _from_file := {} # имена звуков, собранных из сэмплов (для них действуют GAIN/PITCH)
var _last_var := {} # звук → индекс последнего варианта (не повторять подряд)
var samples_loaded := 0 # сколько файлов загружено (для лога/тестов)
var _nz := PackedFloat32Array() # таблица белого шума (дешевле, чем randf() на каждый сэмпл)
var gen_ms := 0.0 # сколько заняла генерация всех звуков в _ready
var _pool: Array[AudioStreamPlayer3D] = []
var _pool_snd: Array[String] = [] # какой звук играет на голосе пула (для лимита одинаковых)
var _next := 0
var _rng := RandomNumberGenerator.new()
## instance_id → тело и его скорость до последнего шага физики (для оценки силы удара)
var _bodies := {}
var _prev_vel := {}
var _awake := {} # подмножество _bodies: не спящие (только их скорость меняется)
var _dead: Array[int] = [] # переиспользуется в _physics_process (без аллокаций в кадре)
## Кэш узлов настроек и эффектов (вместо поиска по группе на каждый звук/удар)
var _settings: Node
var _fx: Node
## Скольжение: loop-потоки и два голоса, привязанные к телам
var _fric_streams: Array[AudioStreamWAV] = []
var _fric: Array[AudioStreamPlayer3D] = []
var _fr_body: Array = [null, null]
## Шина "Reverb" общая на все экземпляры: создаёт первый, удаляет последний (только если её создали мы,
## а не bus layout проекта). Иначе выход старого Sfx при живом новом снимал бы шину из-под него.
static var _reverb_users := 0
static var _reverb_owned := false
var _reverb_added := false
## Headless (Dummy-драйвер) не микширует: остановленные AudioStreamPlaybackWAV
## так и не удаляются AudioServer'ом и утекают на выходе — там звук не играем.
var _silent := DisplayServer.get_name() == "headless"


func _ready() -> void:
	add_to_group("sfx")
	var t0 := Time.get_ticks_usec()
	_rng.seed = 12345
	_nz.resize(NZ_SIZE)
	for i in NZ_SIZE:
		_nz[i] = _rng.randf() * 2.0 - 1.0
	# удары по материалам: сэмплы, иначе синтез (ball/bouncy/rubber — всегда синтез: «бум» и «боинг»)
	for m in MATS:
		if _use_samples(m):
			continue
		var soft: Array[AudioStream] = []
		var hard: Array[AudioStream] = []
		for v in VARIANTS:
			soft.append(_to_wav(_gen_hit(m, false)))
			hard.append(_to_wav(_gen_hit(m, true)))
		streams[m] = [soft, hard]
	if _use_samples("explosion"):
		# записанный хлопок без «низа» — подкладываем синтезированный гул (слой LAYERS)
		streams["boom_sub"] = _single(_to_wav(_gen_boom_sub()))
	else:
		streams["explosion"] = _single(_to_wav(_gen_explosion()))
	streams["spawn"] = _single(_to_wav(_gen_spawn()))
	streams["grab"] = _single(_to_wav(_gen_grab()))
	# выстрелы (weapons.gd): [длина с, частота «тела» Гц, затухание шума, яркость шума 0..1, доля тела]
	for shot: Array in [["shot_pistol", 0.22, 160.0, 26.0, 0.75, 0.7], ["shot_ak", 0.26, 120.0, 20.0, 0.6, 0.9],
			["shot_shotgun", 0.42, 80.0, 11.0, 0.45, 1.2], ["shot_sniper", 0.6, 65.0, 7.0, 0.5, 1.4],
			["shot_grenade", 0.25, 95.0, 16.0, 0.12, 1.6]]:
		if _use_samples(shot[0]):
			continue
		var vars: Array[AudioStream] = []
		for v in VARIANTS:
			vars.append(_to_wav(_gen_shot(shot[1], shot[2], shot[3], shot[4], shot[5])))
		streams[shot[0]] = [vars, vars]
	streams["shot_rocket"] = _single(_to_wav(_gen_rocket()))
	streams["sand"] = _single(_to_wav(_gen_sand()))
	# пиротехника (pyro.gd, garlic.gd): щелчок чесночка — три варианта, чтобы горсть не звучала «пулемётом»
	var snaps: Array[AudioStream] = []
	for v in VARIANTS:
		snaps.append(_to_wav(_gen_snap()))
	streams["snap"] = [snaps, snaps]
	streams["firecracker"] = _single(_to_wav(_gen_firecracker()))
	streams["fuse"] = _single(_to_wav(_gen_fuse()))
	# действия игрока и попадания: по три варианта, чтобы повторы не звучали одинаково
	for name: String in ["glass", "step", "land", "impact", "tool", "delete", "freeze"]:
		if _use_samples(name):
			continue
		var vars: Array[AudioStream] = []
		for v in VARIANTS:
			vars.append(_to_wav(_gen_action(name)))
		streams[name] = [vars, vars]
	if streams.has("glass") and _from_file.has("glass"):
		_use_samples("glass_shards") # второй слой осколков — только к записанному стеклу
	for i in SLIDE_VOICES:
		_fric_streams.append(_to_wav(_gen_friction(), true))
	_rng.randomize()
	gen_ms = (Time.get_ticks_usec() - t0) / 1000.0
	print("[Sfx] ready in %.1f ms (%d samples)" % [gen_ms, samples_loaded])
	_setup_reverb()
	for i in POOL_SIZE:
		var p := _make_player(UNIT_HIT)
		add_child(p)
		_pool.append(p)
		_pool_snd.append("")
	for i in SLIDE_VOICES:
		var p := _make_player(1.5)
		add_child(p)
		_fric.append(p)


## Собрать звук name из файлов SAMPLES (кэш: load() отдаёт уже загруженный ресурс, а streams держат
## ссылки до _exit_tree). Ни одного файла — false, и вызывающий синтезирует звук.
func _use_samples(name: String) -> bool:
	if not SAMPLES.has(name):
		return false
	var pair: Array = SAMPLES[name]
	var soft := _load_list(pair[0])
	var hard := _load_list(pair[1])
	if soft.is_empty() and hard.is_empty():
		return false
	if soft.is_empty():
		soft = hard
	elif hard.is_empty():
		hard = soft
	streams[name] = [soft, hard]
	_from_file[name] = true
	return true


func _load_list(names: Array) -> Array[AudioStream]:
	var out: Array[AudioStream] = []
	for n: String in names:
		var path := SND_DIR + n + ".ogg"
		if not ResourceLoader.exists(path):
			continue
		var s := load(path) as AudioStream
		if s:
			out.append(s)
			samples_loaded += 1
	return out


func _make_player(unit: float) -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_SQUARE_DISTANCE
	p.unit_size = unit
	p.max_distance = MAX_DIST
	return p


## Шина "Reverb": маленькая комната с лёгким хвостом (идёт в Master).
func _setup_reverb() -> void:
	if _reverb_added:
		return # повторный вход в дерево того же узла
	_reverb_added = true
	_reverb_users += 1
	if AudioServer.get_bus_index(REVERB_BUS) >= 0:
		return
	_reverb_owned = true
	var idx := AudioServer.bus_count
	AudioServer.add_bus(idx)
	AudioServer.set_bus_name(idx, REVERB_BUS)
	AudioServer.set_bus_send(idx, &"Master")
	var r := AudioEffectReverb.new()
	r.room_size = 0.4
	r.damping = 0.55
	r.spread = 0.8
	r.hipass = 0.1
	r.dry = 1.0
	r.wet = 0.22
	AudioServer.add_bus_effect(idx, r)


## На выходе глушим пул и отпускаем потоки: иначе играющие AudioStreamPlaybackWAV
## остаются в AudioServer и утекают при закрытии.
func _exit_tree() -> void:
	for p in _pool:
		if is_instance_valid(p):
			p.stop()
			p.stream = null
	for p in _fric:
		if is_instance_valid(p):
			p.stop()
			p.stream = null
	streams.clear()
	_fric_streams.clear()
	if _reverb_added:
		_reverb_added = false
		_reverb_users = maxi(_reverb_users - 1, 0)
		if _reverb_users == 0 and _reverb_owned:
			_reverb_owned = false
			var idx := AudioServer.get_bus_index(REVERB_BUS)
			if idx >= 0:
				AudioServer.remove_bus(idx)


## Скорости запоминаем ДО шага физики: body_entered приходит уже после него,
## и разница скоростей даёт силу удара (скольжение и качение почти не звучат).
## Обходим только бодрствующие тела: у спящего скорость не меняется, и её значение
## записывается в момент засыпания (_on_sleep_changed) — итог тот же, что при полном обходе.
## Заодно выбираем два самых быстрых скользящих тела (контакт, скорость > 0.5 м/с, не падение).
func _physics_process(_delta: float) -> void:
	var slide := not _silent
	var b1: Variant = null
	var b2: Variant = null
	var s1 := 0.0
	var s2 := 0.0
	if not _awake.is_empty():
		var dead := _dead
		for id: int in _awake:
			var b: Variant = _awake[id] # без типа: тело могло быть освобождено мимо tree_exiting
			if not is_instance_valid(b):
				dead.append(id)
				continue
			var rb := b as RigidBody3D
			var v := rb.linear_velocity
			_prev_vel[id] = v
			# замороженное тело (стройка, F) не скользит, даже если в нём осталась скорость
			if slide and not rb.freeze:
				var sq := v.length_squared()
				if sq > SLIDE_MIN_SQ and sq > s2 and v.y * v.y < sq * 0.16 and rb.get_contact_count() > 0:
					if sq > s1:
						b2 = b1
						s2 = s1
						b1 = rb
						s1 = sq
					else:
						b2 = rb
						s2 = sq
		if not dead.is_empty():
			for id in dead:
				_forget(id)
			dead.clear()
	if slide:
		_update_friction(b1, s1, b2, s2)


func _on_sleep_changed(body: RigidBody3D, id: int) -> void:
	if not is_instance_valid(body) or not _bodies.has(id):
		return
	if body.sleeping:
		_prev_vel[id] = body.linear_velocity
		_awake.erase(id)
	else:
		_awake[id] = body


# --- Скольжение ---

func _update_friction(b1: Variant, s1: float, b2: Variant, s2: float) -> void:
	for i in SLIDE_VOICES:
		var cur: Variant = _fr_body[i]
		if cur != null and (not is_instance_valid(cur) or (cur != b1 and cur != b2)):
			_fr_body[i] = null
	_fr_assign(b1)
	_fr_assign(b2)
	var vm := _sfx_volume()
	for i in SLIDE_VOICES:
		var cur: Variant = _fr_body[i]
		var sq := 0.0
		if cur != null:
			sq = s1 if cur == b1 else s2
		_fr_drive(_fric[i], cur, sq, vm)


func _fr_assign(b: Variant) -> void:
	if b == null or _fr_body[0] == b or _fr_body[1] == b:
		return
	for i in SLIDE_VOICES:
		if _fr_body[i] == null:
			_fr_body[i] = b
			return


func _fr_drive(p: AudioStreamPlayer3D, body: Variant, sq: float, vm: float) -> void:
	if body == null or vm <= 0.001:
		if p.playing:
			p.volume_db -= 6.0 # быстрое затухание, затем стоп
			if p.volume_db < -50.0:
				p.stop()
		return
	var k := clampf((sqrt(sq) - SLIDE_MIN_SPEED) / 4.0, 0.0, 1.0)
	var tdb := linear_to_db(maxf(k * SLIDE_VOLUME * vm, 0.0005))
	if not p.playing:
		p.stream = _fric_streams[_rng.randi() % _fric_streams.size()]
		p.volume_db = -50.0
		p.play()
	p.volume_db = lerpf(p.volume_db, tdb, 0.3)
	var rb := body as RigidBody3D
	# материал тела: металл скрежещет выше, резина и мячи шуршат глухо (meta — без аллокаций)
	var m: Variant = rb.get_meta("sfx_mat", "wood")
	var fp: float = FRIC_PITCH.get(MAT_ALIAS.get(m, m), 1.0)
	p.pitch_scale = (0.8 + 0.5 * k) * fp
	if p.is_inside_tree():
		p.global_position = rb.global_position


func _sfx_volume() -> float:
	if not is_instance_valid(_settings):
		_settings = get_tree().get_first_node_in_group("settings")
	if _settings:
		return float(_settings.get_value("sfx_volume"))
	return 1.0


# --- API ---

## Проиграть звук sound в точке pos. volume 0..1.
## hardness 0..1 (сила удара): выбирает soft/hard-версию и сдвигает pitch; -1 — без учёта.
func play(sound: String, pos: Vector3, volume := 1.0, hardness := -1.0) -> void:
	if _silent or not streams.has(sound) or volume <= 0.001 or _pool.is_empty():
		return
	# без силы удара тяжёлую версию выбирает громкость вызова (ящик разбился — volume 1.0 → hard);
	# до умножения на громкость из настроек, чтобы тише выставленный звук не менял характер
	var heavy: bool = (hardness >= HARD_THRESHOLD) if hardness >= 0.0 else (volume >= 0.7)
	if not is_instance_valid(_settings):
		_settings = get_tree().get_first_node_in_group("settings")
	var st = _settings
	if st:
		volume *= float(st.get_value("sfx_volume"))
		if volume <= 0.001:
			return # до stop(): беззвучный вызов не обрывает играющий звук
	var pitch := _voice(sound, pos, volume, hardness, heavy, 0.0)
	if pitch > 0.0 and LAYERS.has(sound):
		var lay: Array = LAYERS[sound]
		var lname: String = lay[0]
		if streams.has(lname):
			_voice(lname, pos, volume * float(lay[1]), hardness, heavy, pitch)


## Один голос пула. pitch_lock > 0 — взять этот pitch (слой звучит в тон основному).
## Возвращает pitch_scale запущенного голоса или 0, если звук не запущен.
func _voice(sound: String, pos: Vector3, volume: float, hardness: float, heavy: bool, pitch_lock: float) -> float:
	var sampled := _from_file.has(sound)
	if sampled:
		volume *= float(GAIN.get(sound, 1.0))
	var pair: Array = streams[sound]
	var list: Array = pair[1] if heavy else pair[0]
	var vi := _rng.randi() % list.size()
	if list.size() > 1 and vi == int(_last_var.get(sound, -1)):
		vi = (vi + 1) % list.size() # тот же вариант дважды подряд слышен как «пулемёт»
	_last_var[sound] = vi
	var stream: AudioStream = list[vi]
	var db := maxf(linear_to_db(clampf(volume, 0.0, 1.0)), MIN_DB)
	# голос: свободный; иначе самый тихий, если новый звук не тише его. Одинаковых — не больше лимита.
	var n := _pool.size()
	var free_i := -1
	var quiet_i := -1
	var quiet_db := INF
	var same := 0
	var same_quiet_i := -1
	var same_quiet_db := INF
	for k in n:
		var j := (_next + k) % n
		var q := _pool[j]
		if not q.is_playing():
			if free_i < 0:
				free_i = j
			continue
		if q.volume_db < quiet_db:
			quiet_db = q.volume_db
			quiet_i = j
		if _pool_snd[j] == sound:
			same += 1
			if q.volume_db < same_quiet_db:
				same_quiet_db = q.volume_db
				same_quiet_i = j
	var shot := sound.begins_with("shot")
	var explosion := shot or LOUD.has(sound) # громкие: слышно издалека, с реверберацией
	var idx := free_i
	if same >= (MAX_SAME_EXPLOSION if explosion else MAX_SAME):
		# очередь из автомата: новый выстрел той же громкости заменяет старый, а не пропадает
		if db < same_quiet_db or (db == same_quiet_db and not shot):
			return 0.0 # таких звуков и так хватает, и они не тише
		idx = same_quiet_i # заменяем самый тихий из одинаковых
	elif idx < 0:
		if db < quiet_db:
			return 0.0 # не обрываем более громкий звук ради тихого
		idx = quiet_i
	if idx < 0:
		return 0.0
	_next = (idx + 1) % n
	var p := _pool[idx]
	p.stop()
	p.stream = stream
	p.volume_db = db
	p.unit_size = UNIT_EXPLOSION if explosion else UNIT_HIT
	p.bus = REVERB_BUS if explosion else &"Master"
	_pool_snd[idx] = sound
	if pitch_lock > 0.0:
		p.pitch_scale = pitch_lock
	elif hardness >= 0.0:
		# слабый удар — выше, сильный — ниже (у записей разброс шире: одна запись звучит как разные предметы)
		var spread := 0.08 if sampled else 0.06
		p.pitch_scale = lerpf(1.0 + spread, 1.0 - spread, hardness) * _rng.randf_range(0.95, 1.05)
	else:
		p.pitch_scale = _rng.randf_range(0.92, 1.08)
	if sampled and pitch_lock <= 0.0:
		p.pitch_scale *= float(PITCH.get(sound, 1.0))
	if p.is_inside_tree():
		p.global_position = pos
	p.play()
	return p.pitch_scale


## Озвучить удары тела. material: "wood", "metal", "ball", "bouncy", "rubber", "plastic", "stone", "glass"
## (и синонимы из MAT_ALIAS: "paint", "ice", "concrete"…); неизвестный звучит как дерево.
func attach(body: RigidBody3D, material: String) -> void:
	if body == null:
		return
	if body.has_meta("sfx_mat"): # повторный вызов: только сменить материал, сигналы уже подключены
		body.set_meta("sfx_mat", material)
		body.remove_meta("sfx_col") # цвет пыли пересчитается по текущему материалу
		return
	body.contact_monitor = true
	body.max_contacts_reported = 2
	body.set_meta("sfx_mat", material)
	body.set_meta("sfx_t", 0)
	var id := body.get_instance_id()
	_bodies[id] = body
	_prev_vel[id] = body.linear_velocity
	if not body.sleeping:
		_awake[id] = body
	body.body_entered.connect(_on_hit.bind(body))
	body.sleeping_state_changed.connect(_on_sleep_changed.bind(body, id))
	body.tree_exiting.connect(_forget.bind(id))
	# тело вынули из дерева и вернули (смена родителя): снова озвучиваем
	body.tree_entered.connect(_remember.bind(body, id))


## Материал → имя звука удара (синонимы, неизвестный — дерево).
func _hit_sound(mat: String) -> String:
	var s: String = MAT_ALIAS.get(mat, mat)
	return s if streams.has(s) else "wood"


func _remember(body: RigidBody3D, id: int) -> void:
	if not is_instance_valid(body) or body.is_queued_for_deletion():
		return
	_bodies[id] = body
	_prev_vel[id] = body.linear_velocity
	if not body.sleeping:
		_awake[id] = body


func _forget(id: int) -> void:
	_bodies.erase(id)
	_awake.erase(id)
	_prev_vel.erase(id)


func _impact(body: RigidBody3D) -> float:
	var prev: Vector3 = _prev_vel.get(body.get_instance_id(), body.linear_velocity)
	return maxf((body.linear_velocity - prev).length(), 0.0)


## Цвет материала тела (albedo_color меша "Mesh") для пыли; alpha 0 — цвет неизвестен. Кэшируется в meta.
func _body_tint(body: RigidBody3D) -> Color:
	if body.has_meta("sfx_col"):
		return body.get_meta("sfx_col")
	var c := Color(0.0, 0.0, 0.0, 0.0)
	var mi := body.get_node_or_null("Mesh") as MeshInstance3D
	if mi:
		var m := mi.get_active_material(0) as BaseMaterial3D
		if m:
			c = m.albedo_color
			c.a = 1.0
	body.set_meta("sfx_col", c)
	return c


func _on_hit(other: Node, body: RigidBody3D) -> void:
	if not is_instance_valid(body):
		return
	var speed := _impact(body)
	var other_rb := other as RigidBody3D
	if other_rb and other_rb.has_meta("sfx_mat"):
		# оба тела озвучены — играет только одно (с большим id), сила = максимум из двух
		if other_rb.get_instance_id() > body.get_instance_id():
			return
		speed = maxf(speed, _impact(other_rb))
	if speed < HIT_MIN_SPEED:
		return
	var now := Time.get_ticks_msec()
	if now - int(body.get_meta("sfx_t", 0)) < HIT_COOLDOWN_MS:
		return
	body.set_meta("sfx_t", now)
	var k := clampf((speed - HIT_MIN_SPEED) / (HIT_FULL_SPEED - HIT_MIN_SPEED), 0.0, 1.0)
	if not body.is_inside_tree():
		return
	var mat := _hit_sound(str(body.get_meta("sfx_mat", "wood")))
	play(mat, body.global_position, lerpf(0.06, 1.0, k), k)
	# сильный удар — пыль (цвета материала) или искры (fx.gd)
	if speed > 3.0:
		if not is_instance_valid(_fx):
			_fx = get_tree().get_first_node_in_group("fx")
		var fx = _fx
		if fx:
			var s := clampf(speed / 10.0, 0.0, 1.0)
			if mat == "metal":
				fx.burst("sparks", body.global_position, Vector3.UP, s)
			else:
				fx.burst("dust", body.global_position, Vector3.UP, s, _body_tint(body))


# --- Синтез ---

func _single(w: AudioStreamWAV) -> Array:
	var arr: Array[AudioStream] = [w]
	return [arr, arr]


func _buf(sec: float) -> PackedFloat32Array:
	var a := PackedFloat32Array()
	a.resize(int(sec * RATE))
	return a


## Добавляет затухающую синусоиду (резонатор 2-го порядка: одна пара умножений на сэмпл вместо sin()).
## Хвост тише -35 дБ не считаем.
func _add_partial(a: PackedFloat32Array, freq: float, amp: float, decay: float, phase: float) -> void:
	var n := mini(a.size(), int(4.0 / decay * RATE))
	var w := TAU * freq / RATE
	var r := exp(-decay / RATE)
	var c1 := 2.0 * r * cos(w)
	var c2 := r * r
	var y1 := amp * sin(phase - w) / r
	var y2 := amp * sin(phase - 2.0 * w) / c2
	for i in n:
		var y := c1 * y1 - c2 * y2
		a[i] += y
		y2 = y1
		y1 = y

## Добавляет затухающий шум, пропущенный через фильтр нижних частот (coef 1 — белый).
func _add_noise(a: PackedFloat32Array, amp: float, decay: float, coef: float) -> void:
	var n := mini(a.size(), int(4.0 / decay * RATE))
	var d := exp(-decay / RATE)
	var e := amp
	var lp := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in n:
		lp += (_nz[(i + off) & (NZ_SIZE - 1)] - lp) * coef
		a[i] += lp * e
		e *= d


func _gen_hit(mat: String, hard: bool) -> PackedFloat32Array:
	match mat:
		"metal":
			return _gen_metal(hard)
		"ball":
			return _gen_ball(hard)
		"bouncy":
			return _gen_bouncy(hard)
		"rubber":
			return _gen_rubber(hard)
		"plastic":
			return _gen_plastic(hard)
		"stone":
			return _gen_stone(hard)
		"glass_hit":
			return _gen_glass_hit(hard)
	return _gen_wood(hard)


## Резина: глухой «тук» с коротким падением высоты и почти без шума (резина гасит обертоны).
func _gen_rubber(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.12 if hard else 0.06)
	var f0 := _rng.randf_range(85.0, 105.0) if hard else _rng.randf_range(150.0, 185.0)
	var df := _rng.randf_range(50.0, 70.0)
	var d := exp(-(26.0 if hard else 45.0) / RATE)
	var sd := exp(-60.0 / RATE)
	var e := 1.0
	var s := 1.0
	var ph := 0.0
	for i in a.size():
		ph += TAU * (f0 + df * s) / RATE
		a[i] = sin(ph) * e
		e *= d
		s *= sd
	_add_partial(a, f0 * 2.7, 0.12, 70.0, 0.4) # чуть «пискнет»
	_add_noise(a, 0.6, 140.0, 0.08)
	return a


## Пластик: сухой полый щелчок — яркий короткий шум + пара средних тонов корпуса.
func _gen_plastic(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.09 if hard else 0.05)
	var f := _rng.randf_range(420.0, 620.0) * (1.0 if hard else 1.5)
	_add_partial(a, f, 0.8, 55.0 if hard else 90.0, 0.0)
	_add_partial(a, f * _rng.randf_range(1.9, 2.3), 0.45, 80.0 if hard else 130.0, 1.0)
	if hard:
		_add_partial(a, f * 0.5, 0.4, 40.0, 0.3)
	_add_noise(a, 1.4, 160.0 if hard else 240.0, 0.75)
	return a


## Камень: тяжёлый тупой удар с хрустом (широкополосный шум) и очень низким «телом».
func _gen_stone(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.16 if hard else 0.07)
	_add_noise(a, 1.6, 75.0 if hard else 130.0, 0.65)
	_add_noise(a, 0.7, 40.0 if hard else 90.0, 0.15)
	var f := _rng.randf_range(70.0, 95.0) * (1.0 if hard else 1.8)
	_add_partial(a, f, 1.0 if hard else 0.5, 30.0, 0.0)
	_add_partial(a, _rng.randf_range(1300.0, 1900.0), 0.2, 120.0, 0.0)
	return a


## Целое стекло: короткий звонкий «дзынь» из 3 высоких негармоничных тонов.
func _gen_glass_hit(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.3 if hard else 0.16)
	var base := _rng.randf_range(1800.0, 2600.0) * (1.0 if hard else 1.3)
	var ratios: Array[float] = [1.0, 2.32, 3.9]
	for j in 3:
		_add_partial(a, base * ratios[j] * _rng.randf_range(0.98, 1.02), 1.0 / (1.0 + j * 0.7),
			(14.0 if hard else 24.0) + j * 9.0, j)
	_add_noise(a, 0.5, 200.0, 0.95)
	return a


## Глухой деревянный стук: тона корпуса + щелчок шума. hard — ниже, длиннее, с «телом».
func _gen_wood(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.12 if hard else 0.055)
	var f := _rng.randf_range(145.0, 195.0) * (1.0 if hard else 1.4)
	_add_partial(a, f, 1.0, 28.0 if hard else 60.0, 0.0)
	_add_partial(a, f * _rng.randf_range(2.3, 2.7), 0.6, 45.0 if hard else 95.0, 1.0)
	if hard:
		_add_partial(a, f * 0.6, 0.55, 18.0, 0.5)
	_add_partial(a, _rng.randf_range(850.0, 1100.0), 0.25, 90.0 if hard else 150.0, 0.0)
	_add_noise(a, 1.5, 120.0 if hard else 190.0, _rng.randf_range(0.3, 0.45))
	return a


## Металлический звон: негармоничные частоты, высокие гаснут быстрее.
func _gen_metal(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.32 if hard else 0.12)
	var base := _rng.randf_range(380.0, 500.0) * (1.0 if hard else 1.3)
	var ratios := [1.0, 2.49, 3.84]
	for j in ratios.size():
		var f: float = base * ratios[j] * _rng.randf_range(0.97, 1.03)
		var dec: float = (5.0 + j * 4.5) if hard else (10.0 + j * 7.0)
		_add_partial(a, f, 1.0 / (1.0 + j * 0.45), dec, j)
	if hard:
		_add_partial(a, base * 0.5, 0.5, 7.0, 0.0)
	_add_noise(a, 0.4, 110.0 if hard else 180.0, 1.0)
	return a


## Мягкий бум мяча: низкий тон с быстро падающей высотой. hard — ниже и с обертоном.
func _gen_ball(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.16 if hard else 0.07)
	var f0 := _rng.randf_range(55.0, 72.0) if hard else _rng.randf_range(95.0, 120.0)
	var df := _rng.randf_range(90.0, 120.0) if hard else _rng.randf_range(60.0, 90.0)
	var dec := 14.0 if hard else 30.0
	var d := exp(-dec / RATE)
	var sd := exp(-25.0 / RATE)
	var e := 1.0
	var s := 1.0
	var ph := 0.0
	var sh := 0.3 if hard else 0.0
	for i in a.size():
		ph += TAU * (f0 + df * s) / RATE
		var x := sin(ph)
		a[i] = (x + sh * x * x * x) * e
		e *= d
		s *= sd
	_add_noise(a, 2.0, 60.0 if hard else 110.0, 0.1)
	return a


## «Боинг»: пружинистый тон с вибрато и понижением высоты.
func _gen_bouncy(hard: bool) -> PackedFloat32Array:
	var a := _buf(0.2 if hard else 0.09)
	var f0 := _rng.randf_range(170.0, 210.0) * (1.0 if hard else 1.35)
	var df := _rng.randf_range(280.0, 360.0) * (1.0 if hard else 0.6)
	var wv := TAU * _rng.randf_range(12.0, 16.0) / RATE
	var cv := 2.0 * cos(wv)
	var v1 := sin(-wv) # вибрато — незатухающий резонатор
	var v2 := sin(-2.0 * wv)
	var dec := 12.0 if hard else 24.0
	var d := exp(-dec / RATE)
	var sd := exp(-7.0 / RATE)
	var e := 1.0
	var s := 1.0
	var ph := 0.0
	var sh := 0.3 if hard else 0.15
	for i in a.size():
		var v := cv * v1 - v2
		v2 = v1
		v1 = v
		ph += TAU * (f0 + df * s) * (1.0 + 0.06 * v) / RATE
		var x := sin(ph)
		a[i] = (x + sh * x * x * x) * e
		e *= d
		s *= sd
	return a


## Взрыв: тёмный шум с открывающимся и закрывающимся фильтром + низкий гул.
func _gen_explosion() -> PackedFloat32Array:
	var a := _buf(0.45)
	var lp1 := 0.0
	var lp2 := 0.0
	var cs := exp(-8.0 / RATE)
	var es := exp(-7.0 / RATE)
	var c := 0.4
	var e := 1.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		var cut := 0.04 + c
		lp1 += (_nz[(i + off) & (NZ_SIZE - 1)] - lp1) * cut
		lp2 += (lp1 - lp2) * cut
		a[i] = lp2 * 3.0 * e
		c *= cs
		e *= es
	_add_partial(a, 42.0, 1.6, 5.5, 0.0)
	_add_partial(a, 68.0, 0.8, 9.0, 1.0)
	var att := int(0.006 * RATE)
	for i in att:
		a[i] *= float(i) / att
	return a

## Низкий гул под записанный взрыв: толчок 40–60 Гц с падающей высотой + тёмный рокот.
func _gen_boom_sub() -> PackedFloat32Array:
	var a := _buf(0.9)
	var ph := 0.0
	var s := 1.0
	var sd := exp(-6.0 / RATE)
	var e := 1.0
	var ed := exp(-4.5 / RATE)
	for i in a.size():
		ph += TAU * (38.0 + 30.0 * s) / RATE
		a[i] = sin(ph) * e
		s *= sd
		e *= ed
	var lp1 := 0.0
	var lp2 := 0.0
	var en := 0.8
	var end := exp(-5.0 / RATE)
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		lp1 += (_nz[(i + off) & (NZ_SIZE - 1)] - lp1) * 0.025
		lp2 += (lp1 - lp2) * 0.025
		a[i] += lp2 * 9.0 * en
		en *= end
	var att := int(0.008 * RATE)
	for i in att:
		a[i] *= float(i) / att
	return a


## Выстрел: резкий щелчок (яркий шум с быстрым спадом) + низкое «тело» + короткий хвост-эхо.
func _gen_shot(sec: float, body_hz: float, noise_decay: float, bright: float, body_amp: float) -> PackedFloat32Array:
	var a := _buf(sec)
	_add_noise(a, 1.6, noise_decay * 3.0, clampf(bright + 0.2, 0.05, 1.0)) # щелчок
	_add_noise(a, 0.9, noise_decay, bright * 0.5) # грохот
	_add_noise(a, 0.25, noise_decay * 0.35, 0.08) # глухой хвост
	_add_partial(a, body_hz * _rng.randf_range(0.94, 1.06), body_amp, noise_decay * 0.9, 0.0)
	_add_partial(a, body_hz * 2.1, body_amp * 0.4, noise_decay * 1.6, 0.7)
	return a


## Короткие звуки действий. glass — звон разбитого стекла; step — шаг; land — приземление;
## impact — пуля в поверхность; tool — щелчок инструмента; delete — «пуф» удаления; freeze — льдистый звяк.
func _gen_action(name: String) -> PackedFloat32Array:
	var a: PackedFloat32Array
	match name:
		"glass":
			a = _buf(0.55)
			_add_noise(a, 1.2, 45.0, 0.95) # удар
			for i in 9: # осколки: высокие звенящие тоны с разной длиной
				_add_partial(a, _rng.randf_range(2200.0, 7200.0), _rng.randf_range(0.15, 0.4), _rng.randf_range(9.0, 26.0), _rng.randf() * TAU)
			_add_noise(a, 0.35, 9.0, 0.8) # сыплются
		"step":
			a = _buf(0.12)
			_add_noise(a, 1.0, 55.0, 0.18)
			_add_partial(a, _rng.randf_range(85.0, 120.0), 0.7, 45.0, 0.0)
		"land":
			a = _buf(0.25)
			_add_noise(a, 1.0, 30.0, 0.12)
			_add_partial(a, _rng.randf_range(55.0, 75.0), 1.3, 20.0, 0.0)
		"impact":
			a = _buf(0.16)
			_add_noise(a, 1.2, 60.0, 0.8)
			_add_partial(a, _rng.randf_range(900.0, 2600.0), 0.5, 40.0, 0.0)
			_add_partial(a, _rng.randf_range(180.0, 320.0), 0.6, 35.0, 0.0)
		"tool":
			a = _buf(0.09)
			_add_noise(a, 0.6, 90.0, 0.9)
			_add_partial(a, _rng.randf_range(1700.0, 2100.0), 0.8, 60.0, 0.0)
			_add_partial(a, 520.0, 0.5, 50.0, 0.0)
		"delete":
			a = _buf(0.2)
			var ph := 0.0
			for i in a.size():
				var t := float(i) / a.size()
				ph += TAU * (520.0 - 380.0 * t) / RATE # тон уходит вниз
				a[i] = sin(ph) * (1.0 - t) * (1.0 - t)
			_add_noise(a, 0.4, 30.0, 0.5)
		_: # freeze: льдистый звяк + треск намерзающего льда (редкие короткие щелчки, гуще в начале)
			a = _buf(0.35)
			for i in 4:
				_add_partial(a, _rng.randf_range(2600.0, 5200.0), 0.4, _rng.randf_range(14.0, 22.0), _rng.randf() * TAU)
			_add_noise(a, 0.5, 80.0, 0.9)
			var hp := 0.0
			for c in 14:
				var t0 := int(pow(_rng.randf(), 1.8) * (a.size() - 200))
				var amp := _rng.randf_range(0.25, 0.6) * (1.0 - float(t0) / a.size())
				var off := _rng.randi() & (NZ_SIZE - 1)
				for i in 120: # щелчок ~5 мс: белый шум минус его НЧ — только «хруст»
					var nz := _nz[(i + off) & (NZ_SIZE - 1)]
					hp += (nz - hp) * 0.2
					a[t0 + i] += (nz - hp) * amp * (1.0 - i / 120.0)
	return a


## Песок сыплется: мягкий шорох с плавным началом и спадом.
func _gen_sand() -> PackedFloat32Array:
	var a := _buf(0.5)
	var lp := 0.0
	var prev := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		var t := float(i) / a.size()
		lp += (_nz[(i + off) & (NZ_SIZE - 1)] - lp) * 0.6
		var hp := lp - prev # без низов — «сухой» шелест
		prev = lp
		a[i] = hp * minf(t * 10.0, 1.0) * (1.0 - t)
	return a


## Чесночок: очень короткий сухой щелчок (белый шум без низов, ~25 мс) с «бумажным» призвуком.
func _gen_snap() -> PackedFloat32Array:
	var a := _buf(0.06)
	var lp := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	var e := 1.0
	var es := exp(-_rng.randf_range(140.0, 190.0) / RATE)
	for i in a.size():
		var nz := _nz[(i + off) & (NZ_SIZE - 1)]
		lp += (nz - lp) * 0.35
		a[i] = (nz - lp) * 1.6 * e
		e *= es
	_add_partial(a, _rng.randf_range(1800.0, 2600.0), 0.25, 120.0, 0.0)
	return a


## Петарда: резкий хлопок — яркий шум с быстрым спадом, «тело» ~120 Гц и короткий хвост.
func _gen_firecracker() -> PackedFloat32Array:
	var a := _buf(0.35)
	var lp := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	var e := 1.0
	var es := exp(-30.0 / RATE)
	for i in a.size():
		lp += (_nz[(i + off) & (NZ_SIZE - 1)] - lp) * 0.55
		a[i] = lp * 1.8 * e
		e *= es
	_add_partial(a, 120.0, 0.9, 18.0, 0.0)
	_add_partial(a, 260.0, 0.4, 30.0, 0.5)
	return a


## Фитиль: шипение с потрескиванием, 0.8 с.
func _gen_fuse() -> PackedFloat32Array:
	var a := _buf(0.8)
	var lp := 0.0
	var prev := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		var t := float(i) / a.size()
		var nz := _nz[(i + off) & (NZ_SIZE - 1)]
		lp += (nz - lp) * 0.7
		var hp := lp - prev
		prev = lp
		var crack := 3.0 if _rng.randf() < 0.0015 else 1.0
		a[i] = hp * 0.6 * crack * minf(t * 20.0, 1.0) * (1.0 - t)
	return a


## Пуск ракеты: шипение с нарастанием и уходящим вниз тоном.
func _gen_rocket() -> PackedFloat32Array:
	var a := _buf(0.7)
	var lp := 0.0
	var ph := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		var t := float(i) / a.size()
		var env := minf(t * 12.0, 1.0) * (1.0 - t) * (1.0 - t)
		lp += (_nz[(i + off) & (NZ_SIZE - 1)] - lp) * (0.5 - 0.35 * t)
		ph += TAU * (220.0 - 150.0 * t) / RATE
		a[i] = (lp * 1.4 + sin(ph) * 0.35) * env
	_add_partial(a, 70.0, 0.9, 9.0, 0.0)
	return a


## Поп при появлении: короткий тон, скользящий вверх.
func _gen_spawn() -> PackedFloat32Array:
	var a := _buf(0.14)
	var ph := 0.0
	var s := 1.0
	var ss := exp(-40.0 / RATE)
	var e := 1.0
	var es := exp(-28.0 / RATE)
	for i in a.size():
		ph += TAU * (260.0 + 700.0 * (1.0 - s)) / RATE
		a[i] = sin(ph) * minf(i / (0.004 * RATE), 1.0) * e
		s *= ss
		e *= es
	return a


## Щелчок захвата: короткий тик + яркий шум.
func _gen_grab() -> PackedFloat32Array:
	var a := _buf(0.06)
	var prev := 0.0
	var e := 1.0
	var es := exp(-110.0 / RATE)
	for i in a.size():
		var n := _rng.randf() * 2.0 - 1.0
		var hp := n - prev # грубый фильтр верхних частот
		prev = n
		a[i] = (sin(TAU * 1500.0 * i / RATE) + 0.5 * hp) * e
		e *= es
	return a


## Шорох скольжения (зацикленный): полосовой шум.
func _gen_friction() -> PackedFloat32Array:
	var a := _buf(0.15)
	var lo := 0.0
	var hi := 0.0
	var off := _rng.randi() & (NZ_SIZE - 1)
	for i in a.size():
		var n := _nz[(i + off) & (NZ_SIZE - 1)]
		lo += (n - lo) * 0.4
		hi += (n - hi) * 0.06
		a[i] = lo - hi
	return a


## Нормализация, плавные края (без щелчков; у loop — без них) и упаковка в 16-бит PCM little-endian.
func _to_wav(a: PackedFloat32Array, looped := false) -> AudioStreamWAV:
	var peak := 0.0001
	for s in a:
		peak = maxf(peak, absf(s))
	var n := a.size()
	var fade_in := 0 if looped else int(RATE * 0.002)
	var fade_out := 0 if looped else int(RATE * 0.01)
	var data := PackedByteArray()
	data.resize(n * 2)
	var g0 := 0.9 / peak * 32767.0
	for i in fade_in:
		data.encode_s16(i * 2, int(clampf(a[i] * g0 * i / fade_in, -32767.0, 32767.0)))
	for i in range(fade_in, n - fade_out):
		data.encode_s16(i * 2, int(clampf(a[i] * g0, -32767.0, 32767.0)))
	for i in range(n - fade_out, n):
		data.encode_s16(i * 2, int(clampf(a[i] * g0 * (n - 1 - i) / fade_out, -32767.0, 32767.0)))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = data
	if looped:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = n
	return w

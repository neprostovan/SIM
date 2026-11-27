extends Node
## Процедурные звуки песочницы: всё синтезируется один раз в _ready, без аудиофайлов.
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
## Реализм: у каждого материала VARIANTS вариаций × две версии (soft — выше и короче, hard — ниже и с «телом»);
## сила удара выбирает версию и pitch. Скольжение — тихий шорох (до 2 голосов). Затухание по расстоянию —
## inverse_square, взрыв идёт через шину "Reverb" (лёгкая реверберация).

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
const MATS: Array[String] = ["wood", "metal", "ball", "bouncy"]
const VARIANTS := 3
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

## streams[имя] = [soft: Array[AudioStreamWAV], hard: Array[AudioStreamWAV]]
var streams := {}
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
	for m in MATS:
		var soft: Array[AudioStreamWAV] = []
		var hard: Array[AudioStreamWAV] = []
		for v in VARIANTS:
			soft.append(_to_wav(_gen_hit(m, false)))
			hard.append(_to_wav(_gen_hit(m, true)))
		streams[m] = [soft, hard]
	streams["explosion"] = _single(_to_wav(_gen_explosion()))
	streams["spawn"] = _single(_to_wav(_gen_spawn()))
	streams["grab"] = _single(_to_wav(_gen_grab()))
	for i in SLIDE_VOICES:
		_fric_streams.append(_to_wav(_gen_friction(), true))
	_rng.randomize()
	gen_ms = (Time.get_ticks_usec() - t0) / 1000.0
	print("[Sfx] generated in %.1f ms" % gen_ms)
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
	p.pitch_scale = 0.8 + 0.5 * k
	if p.is_inside_tree():
		p.global_position = (body as RigidBody3D).global_position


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
	if not is_instance_valid(_settings):
		_settings = get_tree().get_first_node_in_group("settings")
	var st = _settings
	if st:
		volume *= float(st.get_value("sfx_volume"))
		if volume <= 0.001:
			return # до stop(): беззвучный вызов не обрывает играющий звук
	var pair: Array = streams[sound]
	var list: Array = pair[1] if hardness >= HARD_THRESHOLD else pair[0]
	var stream: AudioStreamWAV = list[_rng.randi() % list.size()]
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
	var explosion := sound == "explosion"
	var idx := free_i
	if same >= (MAX_SAME_EXPLOSION if explosion else MAX_SAME):
		if db <= same_quiet_db:
			return # таких звуков и так хватает, и они не тише
		idx = same_quiet_i # заменяем самый тихий из одинаковых
	elif idx < 0:
		if db < quiet_db:
			return # не обрываем более громкий звук ради тихого
		idx = quiet_i
	if idx < 0:
		return
	_next = (idx + 1) % n
	var p := _pool[idx]
	p.stop()
	p.stream = stream
	p.volume_db = db
	p.unit_size = UNIT_EXPLOSION if explosion else UNIT_HIT
	p.bus = REVERB_BUS if explosion else &"Master"
	_pool_snd[idx] = sound
	if hardness >= 0.0:
		# слабый удар — выше, сильный — ниже
		p.pitch_scale = lerpf(1.06, 0.94, hardness) * _rng.randf_range(0.96, 1.04)
	else:
		p.pitch_scale = _rng.randf_range(0.92, 1.08)
	if p.is_inside_tree():
		p.global_position = pos
	p.play()


## Озвучить удары тела. material: "wood", "metal", "ball", "bouncy".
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
	var mat := str(body.get_meta("sfx_mat", "wood"))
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
	var arr: Array[AudioStreamWAV] = [w]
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
	return _gen_wood(hard)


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

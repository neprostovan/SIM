extends Node
## Визуальные эффекты песочницы: пул CPUParticles3D (CPU надёжнее GPU на мобилках).
## Все материалы, меши и градиенты создаются один раз на тип и переиспользуются.
##
## Подключение:
##   main.gd:   const Fx := preload("res://scripts/fx.gd")
##              # в _ready (порядок не важен, но до спавна предметов удобнее):
##              var fx := Fx.new(); fx.name = "Fx"; add_child(fx)
##              # эффекты: fx.burst("spawn", pos), fx.burst("dust", pos, normal, strength)
##   sfx.gd:    в _on_hit(), после расчёта speed (удар сильнее FX_MIN_SPEED = 3 м/с):
##              if speed > 3.0:
##                  var fx = get_tree().get_first_node_in_group("fx")
##                  if fx:
##                      var mat := String(body.get_meta("sfx_mat", "wood"))
##                      fx.burst("sparks" if mat == "metal" else "dust", body.global_position, Vector3.UP, clampf(speed / 10.0, 0.0, 1.0))
##   bomb.gd:   в explode(): var fx = get_tree().get_first_node_in_group("fx"); if fx: fx.burst("explosion", global_position)
##   props.gd:  при спавне (по желанию): fx.burst("spawn", body.global_position)
##   bomb.gd:   fx.blast(pos, radius, [rid]) — волна/копоть/свет/тряска; fx.queue_impulse(body, imp, delay) — импульс волной
##   камера:    camera.add_to_group("camera_shake") — fx сам трясёт её h_offset/v_offset (сила по расстоянию);
##              либо узел группы с методом add_shake(amount: float), либо сигнал fx.camera_shake(origin, strength)
##
## Виды: "dust" (пыль), "sparks" (искры), "explosion" (огонь + дым + обломки), "spawn" (кольцо-вспышка).

const POOL_SIZE := 12
const QUAD_SIZE := 0.1 # базовый размер частицы, м (дальше масштабируется scale_amount)

## Не больше стольких слоёв за кадр: при массовом событии (взрыв 20 бомб — сотня сильных ударов,
## стена из 30 ящиков) каждый _emit перенастраивает эмиттер и пересоздаёт буфер частиц.
const MAX_EMITS_PER_FRAME := 6
## Приоритет слоя: пыль/искры от ударов не перезапускают (не обрывают) ещё летящий взрыв.
const PRIO := {"dust": 0, "sparks": 0, "spawn": 1, "explosion": 2}

## Кольцевой пул эмиттеров
var _pool: Array[CPUParticles3D] = []
var _next := 0
var _prio := PackedInt32Array() # приоритет текущего эффекта эмиттера
var _stamp := PackedInt64Array() # порядковый номер запуска (меньше — старше)
var _counter := 0
var _frame := -1
var _frame_emits := 0
## Кэш по ключу слоя: материал, меш, градиент (создаются лениво один раз)
var _mats := {}
var _meshes := {}
var _ramps := {}
var _curves := {}
## Кривые масштаба по времени жизни (x 0..1 → множитель): вспышка, расширяющийся дым и т.д.
const CURVES := {
	"dust": [[0.0, 0.5], [1.0, 1.4]],
	"sparks": [[0.0, 1.0], [1.0, 0.3]],
	"fire": [[0.0, 0.7], [0.12, 1.15], [1.0, 0.3]],
	"smoke": [[0.0, 0.35], [0.5, 0.9], [1.0, 1.5]],
	"debris": [[0.0, 1.0], [1.0, 0.4]],
}

# --- Взрыв: ударная волна, копоть, вспышка, тряска, отложенные импульсы (всё пулами, без new на взрыв) ---

## Не больше стольких «тяжёлых» визуалов взрыва (волна+копоть+свет+луч вниз) за кадр:
## цепочка из 20 бомб часто срабатывает пачкой в одном кадре — лишние взрывы дают только частицы и импульс.
const MAX_BLASTS_PER_FRAME := 4
const WAVE_SPEED := 40.0 ## м/с: тела дальше от центра получают импульс позже
const WAVE_TIME := 0.2 ## с: жизнь видимой ударной волны
const WAVE_POOL := 4
const SCORCH_POOL := 12
const SCORCH_LIFE := 20.0
const SCORCH_HOLD := 8.0 ## первые секунды пятно не бледнеет
const LIGHT_POOL := 3
const LIGHT_TIME := 0.35
const LIGHT_ENERGY := 9.0
const SHAKE_RANGE := 25.0 ## м: дальше тряски нет
const SHAKE_DECAY := 1.6 ## «травма» в секунду
const SHAKE_OFFSET := 0.18 ## м, h/v_offset камеры при травме 1
const MAX_IMPULSES := 512 ## размер очереди импульсов (лишние применяются сразу)

## Камера-тряска: сигнал для тех, кто трясёт сам, + узлы группы "camera_shake" (Camera3D трясём тут, через h/v_offset;
## у остальных вызываем add_shake(amount), если он есть). strength — уже с учётом расстояния до узла.
signal camera_shake(origin: Vector3, strength: float)

const WAVE_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, shadows_disabled, fog_disabled;
instance uniform float progress = 0.0;
uniform vec4 tint : source_color = vec4(1.0, 0.82, 0.55, 1.0);
void vertex() {
	// «искажение» без SCREEN_TEXTURE: рябь поверхности волны
	float w = sin(VERTEX.x * 9.0 + progress * 23.0) * sin(VERTEX.z * 8.0 - progress * 19.0) * sin(VERTEX.y * 7.0 + 1.3);
	VERTEX += NORMAL * w * 0.05;
}
void fragment() {
	float f = pow(1.0 - clamp(abs(dot(NORMAL, VIEW)), 0.0, 1.0), 3.0); // яркий край — френель
	float a = f * (1.0 - progress) * (1.0 - progress) * tint.a;
	ALBEDO = tint.rgb * 2.5 * a;
	ALPHA = a;
}
"""

var _blast_frame := -1
var _blast_count := 0
var _waves: Array[MeshInstance3D] = []
var _wave_t := PackedFloat32Array() ## возраст волны, <0 — свободна
var _wave_r := PackedFloat32Array()
var _wave_next := 0
var _decals: Array[Decal] = []
var _decal_t := PackedFloat32Array() ## возраст копоти, <0 — свободна
var _decal_next := 0
var _lights: Array[OmniLight3D] = []
var _light_t := PackedFloat32Array()
var _light_next := 0
## Очередь отложенных импульсов: параллельные массивы, обрабатываются в одном _physics_process.
## Тело храним по instance_id: удалённое до доставки (взорвалось, «Очистить», загрузка) — просто пропускаем
## (освобождённый объект в типизированном массиве/параметре даёт ошибку GDScript).
var _imp_id := PackedInt64Array()
var _imp_vec: Array[Vector3] = []
var _imp_time := PackedFloat64Array()
## Игровое время fx: delta физики уже масштабирована Engine.time_scale и стоит на паузе — волна
## в замедлении доходит медленнее (как и летят тела), на паузе импульсы ждут.
var _time := 0.0
var _ar := false ## AR: пол невидим — копоть не кладём
var _shake := {} ## instance_id камеры -> травма 0..1
var _shake_clock := 0.0
static var _scorch_tex: ImageTexture


func _ready() -> void:
	add_to_group("fx")
	for i in POOL_SIZE:
		var p := CPUParticles3D.new()
		p.emitting = false
		p.one_shot = true
		p.local_coords = false # частицы остаются в мире, даже если эмиттер переиспользуют
		add_child(p)
		_pool.append(p)
	_prio.resize(POOL_SIZE)
	_stamp.resize(POOL_SIZE)
	_build_blast_pools()


# --- API ---

## Всплеск эффекта kind в точке pos. normal — направление выброса (нормаль поверхности),
## strength 0..1 масштабирует количество и скорость частиц.
## tint — цвет материала для пыли (alpha 0 — не тонировать).
func burst(kind: String, pos: Vector3, normal := Vector3.UP, strength := 1.0, tint := Color(0.0, 0.0, 0.0, 0.0)) -> void:
	if _pool.is_empty() or not PRIO.has(kind):
		return
	var f := Engine.get_process_frames()
	if f != _frame:
		_frame = f
		_frame_emits = 0
	var layers := 3 if kind == "explosion" else 1
	if _frame_emits + layers > MAX_EMITS_PER_FRAME:
		return # бюджет кадра исчерпан (конфиги даже не строим)
	var prio: int = PRIO[kind]
	var k := clampf(strength, 0.0, 1.0)
	var n := normal.normalized() if normal.length_squared() > 0.0001 else Vector3.UP
	match kind:
		"dust":
			_emit(_cfg_dust(k, tint), pos, n, prio)
		"sparks":
			_emit(_cfg_sparks(k), pos, n, prio)
		"explosion":
			_emit(_cfg_fire(k), pos, Vector3.UP, prio)
			_emit(_cfg_smoke(k), pos, Vector3.UP, prio)
			_emit(_cfg_debris(k), pos, Vector3.UP, prio)
		"spawn":
			_emit(_cfg_spawn(k), pos, n, prio)


## Тяжёлая часть взрыва: ударная волна, копоть под точкой (луч вниз), вспышка света, тряска камер.
## exclude — RID, которые луч вниз игнорирует (сама бомба).
func blast(pos: Vector3, radius := 4.0, exclude: Array[RID] = []) -> void:
	var f := Engine.get_process_frames()
	if f != _blast_frame:
		_blast_frame = f
		_blast_count = 0
	_shake_at(pos, 1.0) # тряска дешёвая — всегда
	if _blast_count >= MAX_BLASTS_PER_FRAME:
		return
	_blast_count += 1
	_wave_at(pos, radius)
	_light_at(pos, radius)
	_scorch_at(pos, radius, exclude)


## Только тряска камер у точки (сила power 0..1 падает с расстоянием) — без волны, света и копоти.
func shake(pos: Vector3, power: float) -> void:
	_shake_at(pos, power)


## Только кольцо ударной волны (без света, копоти и тряски) — дешёвые «волны на бит».
func wave(pos: Vector3, radius: float) -> void:
	_wave_at(pos, radius)


## Импульс телу через delay секунд (ударная волна). Без таймера на тело — общая очередь.
func queue_impulse(body: RigidBody3D, impulse: Vector3, delay: float) -> void:
	if not is_instance_valid(body):
		return
	if delay <= 0.0 or _imp_id.size() >= MAX_IMPULSES:
		_apply_impulse(body, impulse)
		return
	_imp_id.append(body.get_instance_id())
	_imp_vec.append(impulse)
	_imp_time.append(_time + delay)


## Убрать всю копоть (main.clear_all → «Очистить»; вход в AR).
func clear_decals() -> void:
	for i in _decals.size():
		_decal_t[i] = -1.0
		_decals[i].visible = false


## AR вкл/выкл (необязательно: fx и сам видит AR по фону окружения, см. _detect_ar).
func set_ar(on: bool) -> void:
	if on and not _ar:
		clear_decals()
	_ar = on


# --- Взрыв: внутреннее ---

func _build_blast_pools() -> void:
	var sm := SphereMesh.new()
	sm.radius = 1.0
	sm.height = 2.0
	sm.radial_segments = 24
	sm.rings = 12
	var sh := Shader.new()
	sh.code = WAVE_SHADER
	var wm := ShaderMaterial.new() # один материал на все волны: прогресс — instance uniform
	wm.shader = sh
	for i in WAVE_POOL:
		var w := MeshInstance3D.new()
		w.mesh = sm
		w.material_override = wm
		w.layers = 2 # как старая вспышка: ReflectionProbe (cull_mask 1) не запекает
		w.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		w.visible = false
		add_child(w)
		_waves.append(w)
	_wave_t.resize(WAVE_POOL)
	_wave_t.fill(-1.0)
	_wave_r.resize(WAVE_POOL)

	var tex := _get_scorch_texture()
	for i in SCORCH_POOL:
		var d := Decal.new()
		d.texture_albedo = tex
		d.albedo_mix = 1.0
		d.upper_fade = 0.3
		d.lower_fade = 0.3
		d.normal_fade = 0.4 # не мажет по вертикальным стенам
		d.distance_fade_enabled = true
		d.distance_fade_begin = 35.0
		d.distance_fade_length = 10.0
		d.cull_mask = 1 # не красим слой 2 (волна, вспышки)
		d.visible = false
		add_child(d)
		_decals.append(d)
	_decal_t.resize(SCORCH_POOL)
	_decal_t.fill(-1.0)

	for i in LIGHT_POOL:
		var l := OmniLight3D.new()
		l.light_color = Color(1.0, 0.62, 0.25)
		l.shadow_enabled = false
		l.light_bake_mode = Light3D.BAKE_DISABLED
		l.light_energy = 0.0
		l.visible = false
		add_child(l)
		_lights.append(l)
	_light_t.resize(LIGHT_POOL)
	_light_t.fill(-1.0)


## Одна общая процедурная текстура копоти (кэш на класс): тёмное пятно с рваным краем и лучами.
static func _get_scorch_texture() -> ImageTexture:
	if _scorch_tex != null:
		return _scorch_tex
	const S := 128
	var img := Image.create_empty(S, S, false, Image.FORMAT_RGBA8)
	var noise := FastNoiseLite.new()
	noise.seed = 1337
	noise.frequency = 0.06
	var c := (S - 1) * 0.5
	for y in S:
		for x in S:
			var dx := (x - c) / c
			var dy := (y - c) / c
			var r := sqrt(dx * dx + dy * dy)
			var ang := atan2(dy, dx)
			var n := noise.get_noise_2d(x, y) # -1..1
			var rays := 0.5 + 0.5 * sin(ang * 11.0 + n * 3.0) # «лучи» разлёта
			var edge := 0.62 + 0.16 * n + 0.12 * rays
			var a := 1.0 - smoothstep(edge * 0.45, edge, r)
			a *= 0.75 + 0.25 * n
			var shade := 0.03 + 0.05 * (0.5 + 0.5 * n)
			img.set_pixel(x, y, Color(shade, shade * 0.95, shade * 0.9, clampf(a * 0.92, 0.0, 1.0)))
	img.generate_mipmaps()
	_scorch_tex = ImageTexture.create_from_image(img)
	return _scorch_tex


func _wave_at(pos: Vector3, radius: float) -> void:
	var i := _free_or_oldest(_wave_t, _wave_next)
	_wave_next = (i + 1) % _waves.size()
	_wave_t[i] = 0.0
	_wave_r[i] = radius
	var w := _waves[i]
	w.position = pos
	w.scale = Vector3.ONE * 0.3
	w.set_instance_shader_parameter("progress", 0.0)
	w.visible = true


func _light_at(pos: Vector3, radius: float) -> void:
	var i := _free_or_oldest(_light_t, _light_next)
	_light_next = (i + 1) % _lights.size()
	_light_t[i] = 0.0
	var l := _lights[i]
	l.position = pos + Vector3.UP * 0.5
	l.omni_range = radius * 2.5
	l.light_energy = LIGHT_ENERGY
	l.visible = true


func _scorch_at(pos: Vector3, radius: float, exclude: Array[RID]) -> void:
	_detect_ar()
	if _ar:
		return # пол — невидимый ловец теней, пятно висело бы в воздухе реальной комнаты
	var vp := get_viewport()
	if vp == null:
		return
	var world := vp.find_world_3d()
	if world == null:
		return
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 0.2, pos + Vector3.DOWN * 3.0)
	q.exclude = exclude
	q.collide_with_areas = false
	var hit := world.direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return
	var rb := hit["collider"] as RigidBody3D
	if rb != null and not rb.freeze:
		return # на летающий предмет не кладём: декаль за ним не поедет
	var n: Vector3 = hit["normal"]
	var i := _free_or_oldest(_decal_t, _decal_next)
	_decal_next = (i + 1) % _decals.size()
	_decal_t[i] = 0.0
	var d := _decals[i]
	var size := radius * randf_range(0.55, 0.75)
	d.size = Vector3(size * 2.0, 1.2, size * 2.0)
	# локальная Y декали — вдоль нормали, случайный поворот вокруг неё
	var y := n.normalized()
	var ref := Vector3.RIGHT if absf(y.dot(Vector3.RIGHT)) < 0.9 else Vector3.FORWARD
	var x := y.cross(ref).normalized()
	var b := Basis(x, y, x.cross(y).normalized()).orthonormalized()
	b = Basis(y, randf() * TAU) * b
	d.transform = Transform3D(b, hit["position"])
	d.modulate = Color(1.0, 1.0, 1.0, 1.0)
	d.visible = true


## Индекс свободного слота (время < 0), иначе — самого старого.
func _free_or_oldest(ages: PackedFloat32Array, start: int) -> int:
	var n := ages.size()
	var best := start % n
	for k in n:
		var i := (start + k) % n
		if ages[i] < 0.0:
			return i
		if ages[i] > ages[best]:
			best = i
	return best


func _shake_at(pos: Vector3, power: float) -> void:
	var vp := get_viewport()
	var cam: Camera3D = null
	if vp:
		cam = vp.get_camera_3d()
	if cam:
		camera_shake.emit(pos, _shake_strength(pos, cam.global_position, power))
	for node in get_tree().get_nodes_in_group("camera_shake"):
		var n3 := node as Node3D
		if n3 == null or not n3.is_inside_tree():
			continue
		var s := _shake_strength(pos, n3.global_position, power)
		if s <= 0.0:
			continue
		if n3 is Camera3D:
			var id := n3.get_instance_id()
			_shake[id] = minf(1.0, float(_shake.get(id, 0.0)) + s)
		elif n3.has_method("add_shake"):
			n3.call("add_shake", s)


func _shake_strength(pos: Vector3, at: Vector3, power: float) -> float:
	var k := 1.0 - clampf(pos.distance_to(at) / SHAKE_RANGE, 0.0, 1.0)
	return power * k * k


## AR узнаём по фону окружения: main.set_ar ставит BG_CANVAS (камера телефона) / BG_COLOR (passthrough),
## вне AR — BG_SKY. Так fx не зависит от того, вызвали ли его set_ar.
func _detect_ar() -> void:
	var vp := get_viewport()
	if vp == null:
		return
	var world := vp.find_world_3d()
	var env := world.environment if world else null
	if env == null:
		var cam := vp.get_camera_3d()
		env = cam.environment if cam else null
	if env != null:
		set_ar(env.background_mode != Environment.BG_SKY)


## Тело может быть удалено или заморожено, пока шла волна: тогда импульс пропадает.
func _apply_impulse(body: Object, impulse: Vector3) -> void:
	var rb := body as RigidBody3D
	if rb == null or not rb.is_inside_tree() or rb.freeze or rb.is_queued_for_deletion():
		return
	rb.sleeping = false
	rb.apply_central_impulse(impulse)


func _physics_process(delta: float) -> void:
	_time += delta
	var i := 0
	while i < _imp_id.size():
		if _imp_time[i] <= _time:
			_apply_impulse(instance_from_id(_imp_id[i]), _imp_vec[i])
			# удаление «swap с последним»: порядок не важен, O(1)
			var last := _imp_id.size() - 1
			_imp_id[i] = _imp_id[last]
			_imp_vec[i] = _imp_vec[last]
			_imp_time[i] = _imp_time[last]
			_imp_id.resize(last)
			_imp_vec.resize(last)
			_imp_time.resize(last)
		else:
			i += 1


func _process(delta: float) -> void:
	for i in _waves.size():
		if _wave_t[i] < 0.0:
			continue
		_wave_t[i] += delta
		var p := _wave_t[i] / WAVE_TIME
		var w := _waves[i]
		if p >= 1.0:
			_wave_t[i] = -1.0
			w.visible = false
			continue
		var e := 1.0 - (1.0 - p) * (1.0 - p) # быстрый старт, торможение
		w.scale = Vector3.ONE * lerpf(0.3, _wave_r[i] * 1.1, e)
		w.set_instance_shader_parameter("progress", p)

	for i in _lights.size():
		if _light_t[i] < 0.0:
			continue
		_light_t[i] += delta
		var p := _light_t[i] / LIGHT_TIME
		var l := _lights[i]
		if p >= 1.0:
			_light_t[i] = -1.0
			l.light_energy = 0.0
			l.visible = false
			continue
		l.light_energy = LIGHT_ENERGY * (1.0 - p) * (1.0 - p) * (1.0 - p)

	if not _ar and _decal_t.size() > 0 and _decal_t[(_decal_next + _decal_t.size() - 1) % _decal_t.size()] >= 0.0:
		_detect_ar() # есть свежая копоть: при входе в AR set_ar(true) её уберёт
	for i in _decals.size():
		if _decal_t[i] < 0.0:
			continue
		_decal_t[i] += delta
		var t := _decal_t[i]
		var d := _decals[i]
		if t >= SCORCH_LIFE:
			_decal_t[i] = -1.0
			d.visible = false
			continue
		if t > SCORCH_HOLD:
			d.modulate.a = 1.0 - (t - SCORCH_HOLD) / (SCORCH_LIFE - SCORCH_HOLD)

	if not _shake.is_empty():
		# тряска — ощущение камеры: в реальном времени (в замедлении 0.25 не тянется 4× дольше и не «плывёт»)
		var rd := delta / maxf(Engine.time_scale, 0.01)
		_shake_clock += rd
		for id in _shake.keys():
			var cam := instance_from_id(id) as Camera3D
			if cam == null:
				_shake.erase(id)
				continue
			var tr: float = maxf(0.0, float(_shake[id]) - SHAKE_DECAY * rd)
			# камеру сняли с группы (AR/VR) посреди тряски — сразу в ноль, иначе fx дописал бы смещение
			if tr <= 0.0 or not cam.is_in_group("camera_shake") or not cam.is_inside_tree():
				cam.h_offset = 0.0
				cam.v_offset = 0.0
				_shake.erase(id)
				continue
			_shake[id] = tr
			var amp := tr * tr * SHAKE_OFFSET
			var c := _shake_clock
			cam.h_offset = amp * (sin(c * 61.0) * 0.6 + sin(c * 37.0 + 1.7) * 0.4)
			cam.v_offset = amp * (sin(c * 53.0 + 0.9) * 0.6 + sin(c * 29.0 + 2.3) * 0.4)


# --- Конфигурации слоёв ---

func _cfg_dust(k: float, tint: Color) -> Dictionary:
	# базовая рампа светлая, нейтральная; цвет эмиттера (умножается на рампу) — материал, чуть осветлённый
	# рампа — только яркость/прозрачность (серая), иначе её бежевый оттенок перекрашивал бы тинт
	var col := Color(0.85, 0.8, 0.72, 1.0)
	if tint.a > 0.0:
		col = Color(tint.lerp(Color(0.8, 0.77, 0.72), 0.3), 1.0)
	return {
		"key": "dust", "amount": roundi(lerpf(8.0, 16.0, k)), "lifetime": 0.7,
		"vmin": 0.4 * lerpf(0.6, 1.0, k), "vmax": 1.6 * lerpf(0.6, 1.0, k), "spread": 55.0,
		"gravity": Vector3(0.0, 0.3, 0.0), "damping": 3.0,
		"smin": 1.2, "smax": 2.6, "explosiveness": 0.95, "color": col,
		"ramp": [[0.0, Color(1.0, 1.0, 1.0, 0.7)], [0.5, Color(0.95, 0.95, 0.95, 0.4)], [1.0, Color(0.9, 0.9, 0.9, 0.0)]],
	}


func _cfg_sparks(k: float) -> Dictionary:
	return {
		"key": "sparks", "amount": roundi(lerpf(10.0, 20.0, k)), "lifetime": 0.5,
		"vmin": 1.5 * lerpf(0.6, 1.0, k), "vmax": 5.0 * lerpf(0.6, 1.0, k), "spread": 70.0,
		"gravity": Vector3(0.0, -9.8, 0.0), "damping": 0.0,
		"smin": 0.25, "smax": 0.5, "explosiveness": 1.0, "additive": true,
		"ramp": [[0.0, Color(1.0, 0.95, 0.7, 1.0)], [0.4, Color(1.0, 0.7, 0.2, 1.0)], [1.0, Color(1.0, 0.3, 0.05, 0.0)]],
	}


## Вспышка + огненный шар: в начале очень яркие и крупные частицы (вспышка), затем быстро съёживаются.
func _cfg_fire(k: float) -> Dictionary:
	return {
		"key": "fire", "amount": roundi(lerpf(12.0, 16.0, k)), "lifetime": 0.55,
		"vmin": 1.0, "vmax": 4.0 * lerpf(0.7, 1.0, k), "spread": 180.0,
		"gravity": Vector3(0.0, 1.5, 0.0), "damping": 4.5,
		"smin": 6.0, "smax": 12.0, "explosiveness": 1.0, "additive": true,
		"ramp": [[0.0, Color(1.0, 1.0, 0.9, 1.0)], [0.15, Color(1.0, 0.8, 0.35, 1.0)], [0.45, Color(1.0, 0.45, 0.08, 0.8)], [1.0, Color(0.4, 0.1, 0.02, 0.0)]],
	}


## Дым: поднимается вверх (выталкивание + узкий конус) и расширяется (кривая масштаба).
func _cfg_smoke(k: float) -> Dictionary:
	return {
		"key": "smoke", "amount": roundi(lerpf(10.0, 14.0, k)), "lifetime": 1.8,
		"vmin": 0.6, "vmax": 2.5 * lerpf(0.7, 1.0, k), "spread": 65.0,
		"gravity": Vector3(0.0, 2.2, 0.0), "damping": 1.8,
		"smin": 8.0, "smax": 14.0, "explosiveness": 0.75,
		"ramp": [[0.0, Color(0.3, 0.27, 0.24, 0.0)], [0.12, Color(0.3, 0.27, 0.24, 0.65)], [0.6, Color(0.17, 0.16, 0.15, 0.4)], [1.0, Color(0.1, 0.1, 0.1, 0.0)]],
	}


## Искры и раскалённые осколки: летят дугой под гравитацией (светятся и остывают).
func _cfg_debris(k: float) -> Dictionary:
	return {
		"key": "debris", "amount": roundi(lerpf(8.0, 12.0, k)), "lifetime": 1.1,
		"vmin": 3.0, "vmax": 10.0 * lerpf(0.7, 1.0, k), "spread": 75.0,
		"gravity": Vector3(0.0, -9.8, 0.0), "damping": 0.2,
		"smin": 0.5, "smax": 1.1, "explosiveness": 1.0, "additive": true,
		"ramp": [[0.0, Color(1.0, 0.95, 0.6, 1.0)], [0.3, Color(1.0, 0.6, 0.15, 1.0)], [0.75, Color(0.8, 0.2, 0.05, 0.7)], [1.0, Color(0.3, 0.05, 0.02, 0.0)]],
	}

## Кольцо из мелких частиц: эмиссия по окружности вокруг нормали, разлёт радиальным ускорением.
func _cfg_spawn(k: float) -> Dictionary:
	return {
		"key": "spawn", "amount": roundi(lerpf(14.0, 20.0, k)), "lifetime": 0.3,
		"vmin": 0.0, "vmax": 0.0, "spread": 0.0,
		"gravity": Vector3.ZERO, "damping": 0.0, "radial": 6.0 * lerpf(0.7, 1.0, k),
		"smin": 0.5, "smax": 0.9, "explosiveness": 1.0, "additive": true, "ring": true,
		"ramp": [[0.0, Color(0.7, 0.95, 1.0, 1.0)], [1.0, Color(0.4, 0.7, 1.0, 0.0)]],
	}


# --- Внутреннее ---

## Эмиттер под новый эффект: свободный, иначе самый старый из наименее важных (если он не важнее нового).
func _pick(prio: int) -> int:
	var n := _pool.size()
	var best := -1
	for k in n:
		var i := (_next + k) % n
		if not _pool[i].emitting:
			return i
		if best < 0 or _prio[i] < _prio[best] or (_prio[i] == _prio[best] and _stamp[i] < _stamp[best]):
			best = i
	if best >= 0 and _prio[best] > prio:
		return -1
	return best


func _emit(cfg: Dictionary, pos: Vector3, dir: Vector3, prio := 0) -> void:
	var i := _pick(prio)
	if i < 0:
		return
	_frame_emits += 1
	_next = (i + 1) % _pool.size()
	_counter += 1
	_prio[i] = prio
	_stamp[i] = _counter
	var p := _pool[i]
	p.emitting = false
	var amount: int = cfg["amount"]
	if p.amount != amount: # смена amount пересоздаёт буфер — не трогаем без нужды
		p.amount = amount
	p.lifetime = cfg["lifetime"]
	p.one_shot = true
	p.explosiveness = cfg["explosiveness"]
	p.mesh = _get_mesh(cfg)
	p.color_ramp = _get_ramp(cfg)
	p.direction = dir
	p.spread = cfg["spread"]
	p.initial_velocity_min = cfg["vmin"]
	p.initial_velocity_max = cfg["vmax"]
	p.gravity = cfg["gravity"]
	p.damping_min = cfg["damping"]
	p.damping_max = cfg["damping"]
	p.scale_amount_min = cfg["smin"]
	p.scale_amount_max = cfg["smax"]
	p.scale_amount_curve = _get_curve(cfg["key"])
	p.color = cfg.get("color", Color.WHITE)
	var radial: float = cfg.get("radial", 0.0)
	p.radial_accel_min = radial
	p.radial_accel_max = radial
	if cfg.get("ring", false):
		p.emission_shape = CPUParticles3D.EMISSION_SHAPE_RING
		p.emission_ring_axis = dir
		p.emission_ring_height = 0.0
		p.emission_ring_radius = 0.08
		p.emission_ring_inner_radius = 0.06
	else:
		p.emission_shape = CPUParticles3D.EMISSION_SHAPE_POINT
	if p.is_inside_tree():
		p.global_position = pos
	else:
		p.position = pos
	p.restart()
	p.emitting = true


func _get_mesh(cfg: Dictionary) -> QuadMesh:
	var key: String = cfg["key"]
	if not _meshes.has(key):
		var q := QuadMesh.new()
		q.size = Vector2(QUAD_SIZE, QUAD_SIZE)
		q.material = _make_material(cfg.get("additive", false))
		_meshes[key] = q
	return _meshes[key]


func _make_material(additive: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	if additive:
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	return m


func _get_curve(key: String) -> Curve:
	if not CURVES.has(key):
		return null
	if not _curves.has(key):
		var c := Curve.new()
		for pt in CURVES[key]:
			c.add_point(Vector2(pt[0], pt[1]))
		_curves[key] = c
	return _curves[key]


func _get_ramp(cfg: Dictionary) -> Gradient:
	var key: String = cfg["key"]
	if not _ramps.has(key):
		var g := Gradient.new()
		var stops: Array = cfg["ramp"]
		var offs := PackedFloat32Array()
		var cols := PackedColorArray()
		for s in stops:
			offs.append(s[0])
			cols.append(s[1])
		g.offsets = offs
		g.colors = cols
		_ramps[key] = g
	return _ramps[key]

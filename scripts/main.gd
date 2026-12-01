extends Node3D
## Корень песочницы: строит мир, выбирает режим (ПК или XR) и держит общие действия.

const Props := preload("res://scripts/props.gd")
const DesktopPlayer := preload("res://scripts/desktop_player.gd")
const XRPlayer := preload("res://scripts/xr_player.gd")
const Hud := preload("res://scripts/hud.gd")
const TouchHud := preload("res://scripts/touch_hud.gd")
const Sfx := preload("res://scripts/sfx.gd")
const Fx := preload("res://scripts/fx.gd")
const SaveLoad := preload("res://scripts/save_load.gd")
const Contraptions := preload("res://scripts/contraptions.gd")

const Quality := preload("res://scripts/quality.gd")
const Playground := preload("res://scripts/playground.gd")
const Challenges := preload("res://scripts/challenges.gd")
const Missions := preload("res://scripts/missions.gd")
const Race := preload("res://scripts/race.gd")
const Fan := preload("res://scripts/fan.gd")
const Water := preload("res://scripts/water.gd")
const Settings := preload("res://scripts/settings.gd")
const Onboarding := preload("res://scripts/onboarding.gd")
const History := preload("res://scripts/history.gd")
const Memes := preload("res://scripts/memes.gd")
const Cloth := preload("res://scripts/cloth.gd")
const Power := preload("res://scripts/power.gd")
const Sand := preload("res://scripts/sand.gd")
const Garlic := preload("res://scripts/garlic.gd")
const Bee := preload("res://scripts/bee.gd")
const Structures := preload("res://scripts/structures.gd")
const Net := preload("res://scripts/net.gd")
const GRID_SHADER := """
shader_type spatial;
// Бетонные плиты 1x1 м (швы-фаски) + краска-разметка каждые 5 м. Без текстур: value-noise
// в ALU (4 октавы), мелкое зерно, фаски и швы гаснут вдали по fwidth — не мерцает в шлеме.
// Макро-пятна ~25 м и свой тон/наклон у каждой плиты ломают повтор сетки.
uniform vec3 base : source_color = vec3(0.47, 0.46, 0.44);
uniform vec3 stain : source_color = vec3(0.33, 0.33, 0.32);
uniform vec3 warm : source_color = vec3(0.50, 0.47, 0.42);
uniform vec3 seam : source_color = vec3(0.20, 0.20, 0.20);
uniform vec3 paint : source_color = vec3(0.86, 0.84, 0.76);
varying vec2 wp;
float hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash(i);
	float b = hash(i + vec2(1.0, 0.0));
	float c = hash(i + vec2(0.0, 1.0));
	float d = hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}
void vertex() { wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz; }
void fragment() {
	vec2 fw = max(fwidth(wp), vec2(1e-4));
	float far = max(fw.x, fw.y);
	// close: 1 вблизи (пиксель < ~1 см), 0 там, где мелочь уже не разглядеть
	float close = clamp(1.0 - far * 8.0, 0.0, 1.0);
	float macro = vnoise(wp * 0.04 + 5.3);
	float n1 = vnoise(wp * 0.35);
	float n2 = vnoise(wp * 2.3 + 17.0);
	float n3 = mix(0.5, vnoise(wp * 23.0), close);
	// у каждой плиты свой оттенок и чуть свой наклон — как у настоящих заливок
	vec2 cell = floor(wp);
	float slab = hash(cell + 3.1);
	float slab2 = hash(cell + 11.7);
	float m = n1 * 0.6 + n2 * 0.3 + n3 * 0.1;
	vec3 col = mix(stain, base, smoothstep(0.2, 0.8, m));
	// крупные тёплые разводы (другая партия бетона) — только тон, без деталей
	col = mix(col, warm * (0.9 + 0.2 * n1), smoothstep(0.55, 0.9, macro) * 0.4);
	col *= (0.9 + 0.2 * n3) * (0.94 + 0.12 * slab) * (0.94 + 0.12 * macro);
	// швы: 8 мм в мире, но не тоньше пикселя; покрытие по fwidth (AA). Когда шов тоньше пикселя,
	// его вклад падает пропорционально (half / w) — вдали сетка растворяется, а не рябит
	vec2 fr = fract(wp) - 0.5;
	vec2 dseam = 0.5 - abs(fr); // расстояние до ближайшего шва по осям, м
	float half_w = 0.004;
	vec2 w = max(vec2(half_w), fw * 0.75);
	vec2 cov = clamp((w - dseam) / fw + 0.5, 0.0, 1.0) * (half_w / w);
	float l1 = max(cov.x, cov.y);
	// фаска 2.5 см у края плиты: лёгкое затемнение + наклон нормали к шву (только вблизи)
	vec2 bev = (1.0 - smoothstep(vec2(0.0), vec2(0.025), dseam)) * close;
	col *= 1.0 - 0.12 * max(bev.x, bev.y);
	col = mix(col, seam, l1 * 0.6);
	// разметка 5 м: полоса 5 см в мировых единицах, сглаженная; вдали тускнеет вместо мерцания
	vec2 d5 = abs(fract(wp / 5.0 - 0.5) - 0.5) * 5.0;
	vec2 c5 = clamp((0.025 - d5) / fw + 0.5, 0.0, 1.0);
	float l5 = max(c5.x, c5.y) * clamp(0.05 / far, 0.0, 1.0);
	float wear = smoothstep(0.25, 0.6, n2 * 0.7 + n3 * 0.3); // краска местами стёрта
	l5 *= mix(0.55, 0.9, wear);
	col = mix(col, paint, l5);
	ALBEDO = col;
	// нормаль: наклон в мировых XZ -> во view-space (NORMAL уже view-space). Фаска клонится к шву,
	// плита — на доли градуса случайно: блики неба ложатся по-разному на соседние плиты
	vec2 tilt = sign(fr) * bev * 0.35 + (vec2(slab, slab2) - 0.5) * 0.02 * (1.0 - l5);
	NORMAL = normalize(NORMAL + mat3(VIEW_MATRIX) * vec3(tilt.x, 0.0, tilt.y));
	// шероховатость: пятна + своя у плиты + затёртые (глаже) участки макро; шов матовый, краска глаже
	float rough = mix(0.96, 0.74, n2 * 0.6 + (1.0 - n1) * 0.4);
	rough += (slab - 0.5) * 0.08 - smoothstep(0.5, 0.85, 1.0 - macro) * 0.1;
	rough = mix(rough, 1.0, l1);
	ROUGHNESS = clamp(mix(rough, 0.55, l5), 0.5, 1.0);
	SPECULAR = 0.4;
}
"""

signal status_changed(text: String)

var kind_index := 0
var max_props := 300 # уточняется в Quality.apply под платформу
var sun: DirectionalLight3D
var challenges: Challenges
var missions: Missions
var race: Race
var water: Water
var settings: Settings
var history: History
var memes: Memes
var power: Power
var net: Net
var gravity_on := true
var slowmo := false
var props_root: Node3D
var decor: Array[StaticBody3D] = []
var env: Environment
var floor_mesh: MeshInstance3D
var _grid_material: ShaderMaterial
var _shadow_catcher: StandardMaterial3D
var xr_interface: XRInterface
var sfx: Sfx
var fx: Fx
var _cleanup_timer := 0.0


func _ready() -> void:
	settings = Settings.new()
	settings.name = "Settings"
	add_child(settings)
	sfx = Sfx.new()
	sfx.name = "Sfx"
	add_child(sfx)
	fx = Fx.new()
	fx.name = "Fx"
	add_child(fx)
	history = History.new()
	history.name = "History"
	add_child(history)
	memes = Memes.new()
	memes.name = "Memes"
	add_child(memes)
	power = Power.new()
	power.name = "Power"
	add_child(power)
	net = Net.new()
	net.name = "Net"
	add_child(net)
	_build_world()
	xr_interface = XRServer.find_interface("OpenXR")
	var mode := "pc"
	# выделенный сервер: без игрока, HUD и подсказок — только мир и сеть (net.gd)
	var server := OS.get_cmdline_user_args().has("--server") or OS.has_feature("dedicated_server")
	net.dedicated = server
	if server:
		mode = "server"
	elif xr_interface and xr_interface.is_initialized():
		_start_xr()
		mode = "xr"
	else:
		_start_desktop()
		if OS.has_feature("mobile"):
			mode = "phone"
	# «Качество графики» из настроек (без шлема; применяется при запуске): low — профиль телефона, high — ПК
	# На ПК: «низкое» и «авто» на слабом железе (встроенная графика, N100/Celeron) — профиль "pc_low".
	var qmode := mode
	if mode != "xr":
		match String(settings.get_value("quality_override")):
			"low":
				qmode = "phone" if mode == "phone" else "pc_low"
			"high":
				qmode = "pc"
			_:
				if mode == "pc" and not server and Quality.is_weak_pc():
					qmode = "pc_low"
					status_changed.emit.call_deferred("Слабая видеокарта: включено низкое качество (O → «Качество графики»)")
	max_props = Quality.apply(self, "pc" if server else qmode, sun, env)["max_props"]
	if server:
		net.host.call_deferred()
	else:
		var onboarding := Onboarding.new()
		onboarding.name = "Onboarding"
		add_child(onboarding)
		var touch_on_pc := OS.get_cmdline_user_args().has("--touch")
		onboarding.start("phone" if touch_on_pc else mode, self)
	build_wall(Vector3(0, 0, -3), Vector3(0, 0, 1))
	for i in 4:
		spawn("ball", Vector3(-1.5 + i, 1.0, -1.5))
	history.clear() # стартовая сцена — не «действие игрока», отменять нечего
	if OS.get_cmdline_user_args().has("--trailer"): # трейлер: игра показывает себя сама (trailer.gd)
		var trailer: Node = load("res://scripts/trailer.gd").new()
		trailer.name = "Trailer"
		add_child(trailer)
	_emit_status()


func _physics_process(delta: float) -> void:
	_cleanup_timer += delta
	if _cleanup_timer < 1.0:
		return
	_cleanup_timer = 0.0
	for p in get_tree().get_nodes_in_group("props"):
		if p is SoftBody3D:
			continue # global_position простыни всегда ~0 — «за краем» она проверяет сама (cloth.gd)
		var y: float = p.global_position.y
		if y < -30.0 or y > 300.0: # упало за край или улетело (шарики, ракеты)
			p.remove_from_group("props") # чтобы spawn() в этом же кадре не «вытеснял» уже удаляемый
			p.queue_free()


# --- Общие действия (их вызывают оба игрока) ---

func current_kind() -> String:
	return Props.KINDS[kind_index]


func cycle_kind(step := 1) -> void:
	kind_index = wrapi(kind_index + step, 0, Props.KINDS.size())
	_emit_status()


func select_kind(i: int) -> void:
	if i >= 0 and i < Props.KINDS.size():
		kind_index = i
		_emit_status()


## record — записать в историю отмены (стена/домино пишут одну общую запись сами).
func spawn(kind: String, pos: Vector3, rot: Basis = Basis(), record := true) -> RigidBody3D:
	if net.is_client(): # в сетевой игре предметы создаёт хост
		net.req_spawn(kind, pos, rot)
		return null
	var list := get_tree().get_nodes_in_group("props")
	# составные конструкции добавляют сразу несколько тел — освобождаем место под все
	var need: int = {"ragdoll": 11, "seesaw": 2, "sand": Sand.count(), "garlic": Garlic.count(), "bees": Bee.count()}.get(kind, Structures.count(kind) if kind in Structures.KINDS else 1)
	if list.size() + need > max_props:
		# сначала вытесняем обломки (осколки, доски ломких ящиков — они и так скоро исчезнут),
		# и только потом старые предметы: иначе пачка взорванных ящиков стирала кегли и стену
		var debris: Array[Node] = []
		var rest: Array[Node] = []
		for n in list:
			var is_debris := n is RigidBody3D and not n.has_meta("kind") and not n.has_meta("contraption") \
					and not n.has_meta("contraption_part") and not n.is_in_group("boss")
			if is_debris:
				debris.append(n)
			else:
				rest.append(n)
		list = debris + rest
	var i := 0
	while list.size() - i + need > max_props and i < list.size():
		list[i].remove_from_group("props") # иначе до конца кадра он ещё считается
		list[i].queue_free()
		i += 1
	# наземные конструкции ставим только с поворотом вокруг вертикали
	# (в XR rot — наклонённый базис контроллера: опора качелей/вентилятор ушли бы в пол)
	if kind in ["ragdoll", "car", "seesaw", "fan", "control_panel", "tv", "monitor", "firework", "spinner", "ramp", "trampoline", "cone", "anvil", "cannon", "house", "crate_tower", "barrel_pyramid"]:
		rot = _yaw_only(rot)
	if kind in ["ramp", "trampoline"]:
		pos = _ground_below(pos)
	sfx.play("spawn", pos, 0.5)
	fx.burst("spawn", pos, Vector3.UP, 0.5)
	var bodies: Array = []
	match kind:
		"ragdoll":
			bodies = Contraptions.ragdoll(props_root, _ground_below(pos), rot)
			if record:
				memes.play_at("amogus", pos) # «Амогус»
		"car":
			bodies = [Contraptions.car(props_root, _ground_below(pos), rot)]
			if record:
				memes.play_at("train", pos) # гудок поезда
		"balloon":
			bodies = [Contraptions.balloon(props_root, pos)]
		"super_balloon":
			bodies = [Contraptions.super_balloon(props_root, pos)]
		"seesaw":
			bodies = Contraptions.seesaw(props_root, _ground_below(pos), rot)
		"garlic":
			var snaps := Garlic.pour(props_root, pos + Vector3.UP * 0.1)
			sfx.play("sand", pos, 0.5)
			if record:
				history.record_spawned(snaps)
			return snaps[0]
		"house", "crate_tower", "barrel_pyramid":
			var built := Structures.build(kind, props_root, _ground_below(pos), rot)
			if record:
				history.record_spawned(built)
			return built[0] if not built.is_empty() else null
		"bees":
			var bees := Bee.swarm(props_root, pos)
			if record:
				history.record_spawned(bees)
			return bees[0]
		"sand":
			var grains := Sand.pour(props_root, pos + Vector3.UP * 0.1)
			sfx.play("sand", pos, 0.8)
			if record:
				history.record_spawned(grains)
			return grains[0]
		"sheet":
			var sh := Cloth.sheet(props_root, pos) # мягкое тело, не RigidBody3D
			if record:
				history.record_spawned([sh])
			return null
		"fan":
			var fan := Fan.create(props_root, _ground_below(pos), rot) # статичный, не RigidBody3D
			if record:
				history.record_spawned([fan])
			return null
		_:
			var body := Props.spawn(props_root, kind, pos, rot)
			if record and body:
				history.record_spawned([body])
				if kind == "bottle":
					memes.play_at("burp", pos)
			return body
	for b in bodies:
		if b is RigidBody3D:
			sfx.attach(b, "wood")
	if record:
		history.record_spawned(bodies)
	return bodies[0]


func undo() -> void:
	if net.is_client():
		net.req_simple("undo")
		return
	var text := history.undo(self)
	# «Неверно, попробуй ещё раз»; если отменять нечего — «Но делать я этого, конечно, не буду»
	memes.play("wont" if text == "Нечего отменять" else "wrong")
	status_changed.emit(text)


## Только рыскание: -Z basis, спроецированная на пол (или Y, если «вперёд» смотрит вертикально).
func _yaw_only(b: Basis) -> Basis:
	var f := -b.z
	f.y = 0.0
	if f.length_squared() < 0.01:
		f = b.y
		f.y = 0.0
	if f.length_squared() < 0.0001:
		return Basis()
	return Basis.looking_at(f.normalized())


## Точка на поверхности под pos (для конструкций, которые ставятся на землю).
func _ground_below(pos: Vector3) -> Vector3:
	var q := PhysicsRayQueryParameters3D.create(pos, pos + Vector3.DOWN * 10.0)
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	return hit["position"] if not hit.is_empty() else Vector3(pos.x, 0.0, pos.z)


func save_scene(slot := 1) -> void:
	if net.is_client():
		status_changed.emit("Сохраняет и загружает сцену только хост")
		return
	var ok := SaveLoad.save(get_tree(), slot)
	if ok:
		memes.play("samsung") # уведомление Samsung
	status_changed.emit("Сохранено в слот %d" % slot if ok else "Не удалось сохранить")


func load_scene(slot := 1) -> void:
	if net.is_client():
		status_changed.emit("Сохраняет и загружает сцену только хост")
		return
	var n := SaveLoad.load_into(get_tree(), props_root, slot)
	if n < 0:
		status_changed.emit("Слот %d пуст" % slot)
	else:
		# старая история относится к прежней сцене: отмена вернула бы её предметы поверх загруженных
		history.clear()
		fx.clear_decals()
		status_changed.emit("Загружено предметов: %d" % n)


func build_wall(origin: Vector3, forward: Vector3) -> void:
	if net.is_client():
		net.req_simple("wall", origin, forward)
		return
	var f := Vector3(forward.x, 0, forward.z).normalized()
	var right := f.cross(Vector3.UP)
	var b := Basis.looking_at(f)
	var made: Array = []
	for row in 6:
		for col in 5:
			var off := (col - 2.0 + (0.5 if row % 2 == 1 else 0.0)) * 0.31
			made.append(spawn("box", origin + right * off + Vector3.UP * (0.15 + row * 0.305), b, false))
	history.record_spawned(made)


func build_dominoes(origin: Vector3, forward: Vector3) -> void:
	if net.is_client():
		net.req_simple("dominoes", origin, forward)
		return
	var f := Vector3(forward.x, 0, forward.z).normalized()
	var b := Basis.looking_at(f)
	var made: Array = []
	for i in 20:
		var d := spawn("domino", origin + f * (i * 0.25) + Vector3.UP * 0.235, b, false)
		var m := (d.get_node("Mesh") as MeshInstance3D).material_override as StandardMaterial3D
		m.albedo_color = Color.from_hsv(i / 20.0, 0.7, 0.95)
		made.append(d)
	history.record_spawned(made)


func clear_all() -> void:
	if net.is_client():
		net.req_simple("clear")
		return
	history.record_removed(History.snapshot_of(get_tree().get_nodes_in_group("props")))
	for p in get_tree().get_nodes_in_group("props"):
		p.remove_from_group("props")
		p.queue_free()
	fx.clear_decals() # копоть от взрывов тоже убираем
	memes.play("powers") # «Здесь наши полномочия всё»


func toggle_gravity() -> void:
	if net.is_client():
		net.req_simple("gravity")
		return
	gravity_on = not gravity_on
	if not gravity_on:
		memes.play("magic")
	PhysicsServer3D.area_set_param(get_world_3d().space, PhysicsServer3D.AREA_PARAM_GRAVITY, 9.8 if gravity_on else 0.0)
	for p in get_tree().get_nodes_in_group("props"):
		if p is RigidBody3D:
			p.sleeping = false
	_emit_status()
	net.send_world()


func toggle_slowmo() -> void:
	if net.is_client():
		net.req_simple("slowmo")
		return
	slowmo = not slowmo
	if slowmo:
		memes.play("not_now") # «Всё будет, но не сразу»
	Engine.time_scale = 0.25 if slowmo else 1.0
	_emit_status()
	net.send_world()


## AR-режим: прячем небо и декор, пол становится невидимым «ловцом теней»,
## остаются реальная комната и предметы. camera_bg — фон рисует слой камеры телефона.
func set_ar(on: bool, camera_bg := false) -> void:
	challenges.set_ar(on)
	race.set_ar(on)
	water.set_ar(on)
	floor_mesh.material_override = _shadow_catcher if on else _grid_material
	if on and camera_bg:
		env.background_mode = Environment.BG_CANVAS
		env.background_canvas_max_layer = -1
	elif on:
		# passthrough шлема: свой фон с альфой 0 (BG_CLEAR_COLOR — непрозрачный серый цвет очистки проекта)
		env.background_mode = Environment.BG_COLOR
		env.background_color = Color(0, 0, 0, 0)
	else:
		env.background_mode = Environment.BG_SKY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR if on else Environment.AMBIENT_SOURCE_SKY
	# туман и glow в AR выключаем (туман красит реальную комнату, glow даёт ореолы поверх
	# камеры/passthrough), при выходе возвращаем как было. В шлеме этим владеет XRAdapt (по уровню).
	var adapt := get_node_or_null("QualityAdapt")
	if adapt and adapt.has_method("set_ar"):
		adapt.set_ar(on)
	elif on and not env.has_meta("ar_fx"):
		env.set_meta("ar_fx", [env.fog_enabled, env.glow_enabled])
		env.fog_enabled = false
		env.glow_enabled = false
	elif not on and env.has_meta("ar_fx"):
		var fx_was: Array = env.get_meta("ar_fx")
		env.remove_meta("ar_fx")
		env.fog_enabled = fx_was[0]
		env.glow_enabled = fx_was[1]
	for d in decor:
		d.visible = not on
		# и слой, и маска: пара сталкивается, если слой одного есть в маске другого (в любую сторону)
		d.collision_layer = 0 if on else 1
		d.collision_mask = 0 if on else 1
		for c in d.get_children():
			if c is SoftBody3D: # полотно флага: своё тело со своим слоем, ветер не считаем
				var sb := c as SoftBody3D
				sb.collision_layer = 0 if on else 1
				sb.collision_mask = 0 if on else 1
				sb.set_physics_process(not on)
	# снимок зонда — площадка, которой в AR нет: иначе на глянце отражается невидимый декор
	var probe := get_node_or_null("Reflections") as ReflectionProbe
	if probe:
		probe.visible = not on


func _emit_status() -> void:
	status_changed.emit("Предмет: %s | Гравитация: %s | Замедление: %s" % [
		Props.NAMES[current_kind()],
		"вкл" if gravity_on else "выкл",
		"вкл" if slowmo else "выкл",
	])


# --- Режимы ---

## Без шлема: телефон (сенсор) или ПК. Сенсорный режим на ПК: запуск с аргументом `-- --touch`
## (мышь тогда изображает палец).
func _start_desktop() -> void:
	var touch := OS.has_feature("mobile") or OS.get_cmdline_user_args().has("--touch")
	var player := DesktopPlayer.new()
	player.sandbox = self
	player.touch_mode = touch
	player.position = Vector3(0, 0.1, 3)
	add_child(player)
	if touch:
		Input.emulate_touch_from_mouse = true
		var thud := TouchHud.new()
		thud.player = player
		add_child(thud)
		status_changed.connect(thud.set_status)
	else:
		var hud := Hud.new()
		add_child(hud)
		status_changed.connect(hud.set_status)


func _start_xr() -> void:
	get_viewport().use_xr = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	# частота экрана известна только после старта сессии; физика под неё — плавный хват
	var oxr := xr_interface as OpenXRInterface
	if oxr:
		oxr.session_begun.connect(func() -> void:
			var hz := oxr.get_display_refresh_rate()
			if hz > 0.0:
				# не выше 90 Гц: на 120-герцовых шлемах физика иначе удваивается
				Engine.physics_ticks_per_second = mini(int(hz), 90)
		)
	var player := XRPlayer.new()
	player.sandbox = self
	add_child(player)


# --- Мир ---

func _build_world() -> void:
	var we := WorldEnvironment.new()
	env = Environment.new()
	# Небо: диск солнца рисуется по направлению DirectionalLight3D (sky_mode по умолчанию —
	# LIGHT_AND_SKY), размер диска — light_angular_distance солнца.
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.22, 0.42, 0.72)
	sky_mat.sky_horizon_color = Color(0.64, 0.73, 0.83)
	sky_mat.sky_curve = 0.12
	sky_mat.ground_horizon_color = Color(0.58, 0.62, 0.66)
	sky_mat.ground_bottom_color = Color(0.16, 0.15, 0.14)
	sky_mat.ground_curve = 0.04
	sky_mat.sun_angle_max = 18.0
	sky_mat.sun_curve = 0.08
	var sky := Sky.new()
	sky.sky_material = sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_256 # Quality уменьшает на XR/телефоне
	env.background_mode = Environment.BG_SKY
	env.background_color = Color(0, 0, 0, 0)
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_color = Color(0.6, 0.6, 0.6) # для AR (AMBIENT_SOURCE_COLOR)
	env.ambient_light_sky_contribution = 1.0
	env.ambient_light_energy = 0.9
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# AgX (есть в 4.7, работает в Mobile; там белая точка фиксирована 2.0)
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.05
	env.tonemap_agx_contrast = 1.2
	# лёгкая дымка для глубины; включается только на ПК (Quality). Цвет = горизонт,
	# поэтому край пола растворяется в небе. Небо туман не трогает.
	env.fog_enabled = false
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_depth_begin = 18.0
	env.fog_depth_end = 70.0
	env.fog_depth_curve = 1.6
	env.fog_density = 0.35
	env.fog_light_color = Color(0.64, 0.71, 0.79)
	env.fog_aerial_perspective = 0.4
	env.fog_sky_affect = 0.0
	env.fog_sun_scatter = 0.08
	we.environment = env
	add_child(we)

	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-42, -30, 0)
	sun.light_color = Color(1.0, 0.95, 0.88)
	sun.light_energy = 1.25
	# реальный диск ~0.5°; в Mobile PCSS нет, так что на стоимость теней не влияет
	sun.light_angular_distance = 0.6
	sun.shadow_enabled = true
	sun.shadow_bias = 0.05
	sun.shadow_normal_bias = 1.5
	sun.directional_shadow_max_distance = 40.0
	add_child(sun)

	# отражения металла/лака: один снимок площадки при старте (UPDATE_ONCE); Quality
	# убирает зонд на телефоне
	var probe := ReflectionProbe.new()
	probe.name = "Reflections"
	probe.update_mode = ReflectionProbe.UPDATE_ONCE
	probe.position = Vector3(0, 2.5, -1.0)
	probe.size = Vector3(34, 9, 34)
	probe.box_projection = true
	probe.enable_shadows = false
	probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	probe.cull_mask = 1 # только статичная площадка: предметы на слое 2, иначе на глянце «призраки»
	add_child(probe)

	var ground := StaticBody3D.new()
	var gshape := CollisionShape3D.new()
	var gbox := BoxShape3D.new()
	gbox.size = Vector3(80, 1, 80)
	gshape.shape = gbox
	gshape.position.y = -0.5
	ground.add_child(gshape)
	floor_mesh = MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(80, 80)
	floor_mesh.mesh = plane
	var sh := Shader.new()
	sh.code = GRID_SHADER
	_grid_material = ShaderMaterial.new()
	_grid_material.shader = sh
	floor_mesh.material_override = _grid_material
	_shadow_catcher = StandardMaterial3D.new()
	_shadow_catcher.shadow_to_opacity = true
	_shadow_catcher.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_shadow_catcher.albedo_color = Color(0, 0, 0, 0.6)
	_shadow_catcher.metallic_specular = 0.0 # без бликов неба на «невидимом» полу в тенях
	ground.add_child(floor_mesh)
	add_child(ground)

	# props_root — до площадки: Playground.build сразу ставит кегли через spawn()
	props_root = Node3D.new()
	props_root.name = "Props"
	add_child(props_root)

	# площадка: трамплин, боулинг, башня, полупайп, мишень, столы, бортики (в AR скрываются)
	decor.append_array(Playground.build(self))
	var flag := Cloth.flag(self, Vector3(12, 0, 1)) as StaticBody3D # не в "props": «Очистить»/лимит не трогают
	decor.append(flag) # в AR скрывается вместе с площадкой
	challenges = Challenges.new()
	challenges.name = "Challenges"
	add_child(challenges)
	challenges.setup(self)
	race = Race.new() # гоночная трасса вокруг площадки
	race.name = "Race"
	add_child(race)
	race.setup()
	missions = Missions.new() # задания и звания (панель справа сверху, J — список)
	missions.name = "Missions"
	add_child(missions)
	water = Water.new()
	water.name = "Water"
	add_child(water)
	water.setup(Vector3(4, 0.8, 3))
	water.position = Vector3(7, 0, 6)
	decor.append(water.get_static())


func _add_static_box(size: Vector3, pos: Vector3, rot_deg: Vector3, color: Color) -> void:
	var body := StaticBody3D.new()
	body.position = pos
	body.rotation_degrees = rot_deg
	var col := CollisionShape3D.new()
	var shape := BoxShape3D.new()
	shape.size = size
	col.shape = shape
	body.add_child(col)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	# общий материал площадки (тип по цвету, текстуры общие), а не свой на каждую коробку
	mi.material_override = Playground.surface(color)
	body.add_child(mi)
	add_child(body)
	decor.append(body)

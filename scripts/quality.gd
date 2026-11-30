extends RefCounted
## Профили качества по режиму: тени, MSAA, масштаб 3D, фовеация, лимит предметов, а также
## окружение (туман, glow, отражательный зонд, разрешение radiance неба).
##
## Подключение в main.gd:
##   1) const Quality := preload("res://scripts/quality.gd")
##      var max_props := 300   (вместо const MAX_PROPS; в spawn() заменить MAX_PROPS на max_props)
##      var sun: DirectionalLight3D   (в _build_world: `sun = DirectionalLight3D.new()` вместо `var sun := ...`)
##   2) в _ready() после выбора режима (после if/else с _start_xr/_start_desktop):
##      var mode := "xr" if get_viewport().use_xr else ("phone" if OS.has_feature("mobile") else "pc")
##      max_props = Quality.apply(self, mode, sun, env)["max_props"]
## Для сенсорного режима на ПК (`-- --touch`) можно передать "phone" вручную.
## Зонд отражений main._build_world создаёт узлом "Reflections" (UPDATE_ONCE).
## В Mobile-рендерере нет SSAO/SSR/SDFGI и PCSS у направленного света — их не включаем.
## Мягкость теней — RenderingServer.directional_soft_shadow_filter_set_quality (глобально).
## Сейчас без профиля: ПК — SOFT_LOW, Quest/телефон — HARD (.mobile-оверрайд проекта по умолчанию).
## Физика (итерации солвера Jolt, CCD, max_physics_steps_per_frame) — только в project.godot [physics]:
## Jolt читает свои настройки при старте, ProjectSettings.set_setting в рантайме не действует (проверено).


const Materials := preload("res://scripts/materials.gd")

const XR_SHADOW_DIST := 15.0
const XR_GLOW := 0.35
const XR_SOFT := RenderingServer.SHADOW_QUALITY_SOFT_LOW


## Применяет профиль. Возвращает {"max_props": int}.
static func apply(main: Node3D, mode: String, sun: DirectionalLight3D, env: Environment) -> Dictionary:
	var vp := main.get_viewport()
	var probe := main.get_node_or_null("Reflections") as ReflectionProbe
	var max_props := 300
	# дальность прорисовки предметов и тени мелочи: телефон ×0.7 и без теней у мельче 0.15 м
	Materials.range_scale = 0.7 if mode == "phone" else (0.8 if mode == "pc_low" else 1.0)
	Materials.small_shadow_off = mode == "phone" or mode == "pc_low"
	match mode:
		"pc_low":
			# слабый ПК (встроенная графика: Intel N100/Celeron, UHD Graphics): главные расходы —
			# MSAA, четыре каскада теней (каждый — ещё один проход по всем предметам), glow и
			# разрешение 3D. Интерфейс остаётся в полном разрешении, уменьшается только 3D.
			max_props = 180
			vp.msaa_3d = Viewport.MSAA_DISABLED
			vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA # сглаживание почти даром
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
			# масштаб по числу пикселей окна: 1080p → ~0.76, 1366×768 → 0.85, 1440p/4K → 0.55
			vp.scaling_3d_scale = _budget_scale(PC_LOW_PIXELS, 0.55, 0.85)
			# не больше 3 шагов физики за кадр: при просадке игра чуть замедляется, а не уходит
			# в «спираль» (каждый медленный кадр требует ещё больше шагов физики — ещё медленнее)
			Engine.max_physics_steps_per_frame = 3
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL # 1 каскад
			sun.directional_shadow_max_distance = 22.0
			sun.directional_shadow_blend_splits = false
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_HARD)
			env.glow_enabled = false
			env.fog_enabled = false
			_set_radiance(env, Sky.RADIANCE_SIZE_64)
			if probe:
				probe.queue_free()
		"xr":
			# Quest 3 / Pico 4 Ultra (XR2 Gen 2) тянут высокий профиль; на случай недобора
			# XRAdapt ниже ступенчато снижает качество и возвращает его при запасе.
			max_props = 150
			vp.msaa_3d = Viewport.MSAA_4X
			vp.scaling_3d_scale = 1.0
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			sun.directional_shadow_max_distance = XR_SHADOW_DIST
			sun.directional_shadow_blend_splits = false
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(XR_SOFT)
			# лёгкий glow и дымка: в Mobile глубинный туман — пара ALU в шейдере, glow — несколько
			# проходов размытия на уменьшенном буфере. aerial perspective (выборка кубмапы) — выкл.
			env.glow_enabled = true
			env.glow_intensity = XR_GLOW
			env.glow_strength = 0.8
			env.glow_bloom = 0.0
			env.glow_hdr_threshold = 0.9
			env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT
			env.fog_enabled = true
			env.fog_aerial_perspective = 0.0
			env.fog_sun_scatter = 0.0
			_set_radiance(env, Sky.RADIANCE_SIZE_128)
			# зонд остаётся: снимок один раз при старте, дальше — только выборка кубмапы
			if probe:
				probe.update_mode = ReflectionProbe.UPDATE_ONCE
			# foveation_level сам по себе действует только в Compatibility; в Mobile (Vulkan)
			# фовеация (VRS / fragment density map от OpenXR) включается режимом VRS вьюпорта
			vp.vrs_mode = Viewport.VRS_XR
			_setup_foveation(2)
			var adapt := XRAdapt.new()
			adapt.name = "QualityAdapt"
			adapt.setup(vp, sun, env)
			main.add_child(adapt)
		"phone":
			max_props = 120
			vp.msaa_3d = Viewport.MSAA_2X
			vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
			# у телефонов экраны 2400×1080 и больше — фиксированные 80% это ~1,7 Мп на слабом GPU.
			# Считаем от бюджета пикселей: 2400×1080 → ~0.65, 1600×720 и меньше → 0.8
			vp.scaling_3d_scale = _budget_scale(PHONE_PIXELS, 0.6, 0.8)
			Engine.max_physics_steps_per_frame = 3 # см. pc_low
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL # 1 сплит
			sun.directional_shadow_max_distance = 15.0
			# атлас по умолчанию 4096² — для одного каскада на 15 м хватает 2048² (в 4 раза меньше заливки)
			RenderingServer.directional_shadow_atlas_set_size(2048, true)
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_HARD)
			env.glow_enabled = false
			env.fog_enabled = false
			_set_radiance(env, Sky.RADIANCE_SIZE_64)
			# без зонда: блики металла берутся из radiance неба
			if probe:
				probe.queue_free()
			Engine.max_fps = 60
		_:
			max_props = 300
			vp.msaa_3d = Viewport.MSAA_4X
			sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
			sun.directional_shadow_max_distance = 40.0
			sun.directional_shadow_blend_splits = true
			sun.shadow_blur = 1.3
			RenderingServer.directional_soft_shadow_filter_set_quality(RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM)
			# мягкий glow: в Mobile диапазон ниже, порог ~0.9 (см. документацию Environment)
			env.glow_enabled = true
			env.glow_intensity = 0.5
			env.glow_strength = 0.9
			env.glow_bloom = 0.0
			env.glow_hdr_threshold = 0.9
			env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SOFTLIGHT
			env.fog_enabled = true
			_set_radiance(env, Sky.RADIANCE_SIZE_256)
	# без шлема — автоподстройка под реальный FPS (FlatAdapt): на слабом ПК/телефоне сама снижает
	# разрешение 3D и тени, пока игра не пойдёт плавно, и возвращает их, когда есть запас
	if mode != "xr" and DisplayServer.get_name() != "headless" and not OS.has_feature("movie"):
		var fa := FlatAdapt.new()
		fa.name = "QualityAdapt"
		var soft := RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM if mode == "pc" else RenderingServer.SHADOW_QUALITY_HARD
		fa.setup(vp, sun, env, vp.scaling_3d_scale, soft)
		main.add_child(fa)
	# предметы стартовой сцены (кегли) созданы до apply — пересчитываем их
	for p in main.get_tree().get_nodes_in_group("props"):
		Materials.apply_profile(p)
	return {"max_props": max_props}


## Слабый ПК: процессоры Intel N-серии / Celeron / Pentium / Atom, встроенная графика Intel (UHD/HD),
## или не больше 4 потоков. Для таких «авто» = профиль "pc_low".
static func is_weak_pc() -> bool:
	var cpu := OS.get_processor_name().to_lower()
	for key in ["n95", "n97", "n100", "n150", "n200", "n305", "celeron", "pentium", "atom", "athlon", "a4-", "a6-"]:
		if cpu.contains(key):
			return true
	var gpu := RenderingServer.get_video_adapter_name().to_lower()
	if gpu.contains("intel") and (gpu.contains("uhd") or gpu.contains("hd graphics")):
		return true
	return OS.get_processor_count() <= 4


## Бюджет пикселей 3D (ширина × высота × scale²) для слабого ПК и телефона.
const PC_LOW_PIXELS := 1.2e6
const PHONE_PIXELS := 1.1e6


## Масштаб 3D, при котором окно (в физических пикселях) укладывается в budget пикселей.
static func _budget_scale(budget: float, lo: float, hi: float) -> float:
	var s := DisplayServer.window_get_size()
	var px := float(s.x) * float(s.y)
	if px <= 1.0:
		return hi
	return clampf(snappedf(sqrt(budget / px), 0.05), lo, hi)


static func _set_radiance(env: Environment, size: Sky.RadianceSize) -> void:
	if env.sky and env.sky.radiance_size != size:
		env.sky.radiance_size = size


## Фовеация OpenXR (0..3, динамическая). Нужна инициализированная сессия интерфейса.
static func _setup_foveation(level := 3) -> void:
	XRAdapt.foveate(level)


## Адаптивное качество в шлеме. Узел создаётся в apply("xr") как ребёнок main — подключать
## ничего не нужно; main.set_ar сообщает ему про passthrough (туман/glow тогда выкл при любом уровне).
## Следит за реальным (без time_scale) временем кадра против частоты шлема:
##   недобор ≥ 2 с  → шаг вниз; запас ≥ 10 с → шаг вверх (после каждого спуска ждём дольше,
##   чтобы не качаться между уровнями). Уровни:
##   0 полное · 1 фовеация 3 + scale 0.9 · 2 scale 0.8 · 3 без glow/тумана (плавно гаснут)
##   4 жёсткие тени · 5 один сплит, дальность теней 10 м
class XRAdapt extends Node:
	const MAX_LEVEL := 5
	const DOWN_AFTER := 2.0
	const UP_AFTER := 10.0
	const WARMUP := 4.0

	var level := 0
	var _vp: Viewport
	var _sun: DirectionalLight3D
	var _env: Environment
	var _fog_density := 0.35
	var _slow := 0.0
	var _fast := 0.0
	var _warm := WARMUP
	var _up_penalty := 0.0 # добавка к UP_AFTER после спусков
	var _avg_dt := 0.0
	var _tween: Tween
	var _ar := false # passthrough: туман/glow выключены при любом уровне
	var _oxr: OpenXRInterface
	var _last_us := 0

	static func foveate(l: int) -> void:
		var oxr := XRServer.find_interface("OpenXR") as OpenXRInterface
		if oxr == null or not oxr.is_initialized():
			return
		oxr.foveation_level = l
		oxr.foveation_dynamic = true

	func setup(vp: Viewport, sun: DirectionalLight3D, env: Environment) -> void:
		_vp = vp
		_sun = sun
		_env = env
		_fog_density = env.fog_density
		RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)

	## AR (passthrough) вкл/выкл — вызывает main.set_ar.
	func set_ar(on: bool) -> void:
		_ar = on
		_apply_effects()

	func _target_hz() -> float:
		if _oxr == null:
			_oxr = XRServer.find_interface("OpenXR") as OpenXRInterface
		var hz := 0.0
		if _oxr and _oxr.is_initialized():
			hz = _oxr.get_display_refresh_rate()
		return hz if hz > 1.0 else 72.0

	func _process(_delta: float) -> void:
		# реальное время кадра: delta масштабируется Engine.time_scale (замедление 0.25 выглядело бы
		# как огромный запас и поднимало качество при недоборе)
		var now := Time.get_ticks_usec()
		var delta := 0.0 if _last_us == 0 else (now - _last_us) * 0.000001
		_last_us = now
		if delta > 0.25: # пауза, снятый шлем, загрузка — не нехватка производительности
			_warm = 1.0
			_slow = 0.0
			return
		if _warm > 0.0: # загрузка, снимок зонда, компиляция шейдеров, смена уровня — не считаем
			_warm -= delta
			_avg_dt = delta
			return
		_avg_dt = lerpf(_avg_dt, delta, 0.1)
		var budget := 1.0 / _target_hz()
		# время рендера (мс) от RenderingServer; 0, если драйвер не отдаёт таймстемпы
		var rid := _vp.get_viewport_rid()
		var work := maxf(RenderingServer.viewport_get_measured_render_time_cpu(rid),
			RenderingServer.viewport_get_measured_render_time_gpu(rid)) * 0.001
		var missing := _avg_dt > budget * 1.12
		var headroom := _avg_dt < budget * 1.03 and (work <= 0.0 or work < budget * 0.7)
		_slow = _slow + delta if missing else 0.0
		_fast = _fast + delta if headroom else 0.0
		if _slow >= DOWN_AFTER and level < MAX_LEVEL:
			_slow = 0.0
			_fast = 0.0
			_up_penalty = minf(_up_penalty + 10.0, 60.0)
			_set_level(level + 1)
		elif _fast >= UP_AFTER + _up_penalty and level > 0:
			_fast = 0.0
			_slow = 0.0
			_set_level(level - 1)

	func _set_level(l: int) -> void:
		level = l
		foveate(3 if l >= 1 else 2)
		_vp.scaling_3d_scale = 1.0 if l == 0 else (0.9 if l == 1 else 0.8)
		_apply_effects()
		# пересоздание буферов под новый scale даёт разовый провал — не принимаем его за недобор
		_warm = 1.0
		RenderingServer.directional_soft_shadow_filter_set_quality(
			XR_SOFT if l < 4 else RenderingServer.SHADOW_QUALITY_HARD)
		if l < 5:
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
			_sun.directional_shadow_max_distance = XR_SHADOW_DIST
		else:
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			_sun.directional_shadow_max_distance = 10.0

	## Туман/glow по уровню и AR: плавно (твины без Engine.time_scale), в AR — сразу выкл.
	func _apply_effects() -> void:
		if _tween:
			_tween.kill()
			_tween = null
		if _ar:
			_env.glow_enabled = false
			_env.fog_enabled = false
			# с нуля: при выходе из AR эффекты плавно проявятся, а не включатся скачком
			_env.glow_intensity = 0.0
			_env.fog_density = 0.0
			return
		_tween = create_tween().set_parallel().set_ignore_time_scale()
		if level < 3:
			_env.glow_enabled = true
			_env.fog_enabled = true
			_tween.tween_property(_env, "glow_intensity", XR_GLOW, 1.0)
			_tween.tween_property(_env, "fog_density", _fog_density, 1.0)
		else:
			# гасим за секунду, потом выключаем проходы — без резкого скачка картинки
			_tween.tween_property(_env, "glow_intensity", 0.0, 1.0)
			_tween.tween_property(_env, "fog_density", 0.0, 1.0)
			_tween.chain().tween_callback(func() -> void:
				if level >= 3 or _ar:
					_env.glow_enabled = false
					_env.fog_enabled = false
			)


## Автоподстройка качества без шлема (ПК и телефон). Смотрит на реальное время кадра:
##   меньше ~45 кадров/с дольше 2 с → ступень вниз; запас по времени рендера дольше 12 с → вверх.
## Ступени (от базового масштаба 3D профиля): 0 как в профиле · 1 без MSAA · 2 масштаб ×0.85, без glow
##   и тумана · 3 ×0.7, жёсткие тени, не больше 2 каскадов · 4 один каскад теней до 15 м, не больше
##   2 шагов физики за кадр · 5 ×0.55 · 6 тени выключены.
## В AR (main.set_ar) туман/glow выключены при любой ступени.
## Сообщает уровень в статус (один раз на изменение), чтобы игрок понимал, почему картинка мягче.
class FlatAdapt extends Node:
	const MAX_LEVEL := 6
	const DOWN_AFTER := 2.0
	const UP_AFTER := 12.0
	const WARMUP := 5.0
	const SLOW_DT := 1.0 / 45.0
	const SCALES: Array[float] = [1.0, 1.0, 0.85, 0.7, 0.7, 0.55, 0.55]

	var level := 0
	var _vp: Viewport
	var _sun: DirectionalLight3D
	var _base_scale := 1.0
	var _base_msaa := Viewport.MSAA_DISABLED
	var _base_shadow_mode := DirectionalLight3D.SHADOW_ORTHOGONAL
	var _base_shadow_dist := 20.0
	var _env: Environment
	var _base_glow := false
	var _base_fog := false
	var _base_soft := RenderingServer.SHADOW_QUALITY_HARD
	var _base_steps := 5
	var _ar := false
	var _slow := 0.0
	var _fast := 0.0
	var _warm := WARMUP
	var _up_penalty := 0.0
	var _avg_dt := 0.016
	var _last_us := 0

	func setup(vp: Viewport, sun: DirectionalLight3D, env: Environment, base_scale: float,
			base_soft: RenderingServer.ShadowQuality) -> void:
		_vp = vp
		_sun = sun
		_env = env
		_base_glow = env.glow_enabled
		_base_fog = env.fog_enabled
		_base_soft = base_soft
		_base_steps = Engine.max_physics_steps_per_frame
		_base_scale = base_scale
		_base_msaa = vp.msaa_3d
		_base_shadow_mode = sun.directional_shadow_mode
		_base_shadow_dist = sun.directional_shadow_max_distance
		RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)

	## AR вкл/выкл — вызывает main.set_ar (вместо своего сохранения тумана/glow).
	func set_ar(on: bool) -> void:
		_ar = on
		_apply_env()

	func _apply_env() -> void:
		var fx := not _ar and level < 2
		_env.glow_enabled = _base_glow and fx
		_env.fog_enabled = _base_fog and fx

	func _process(_delta: float) -> void:
		var now := Time.get_ticks_usec()
		var delta := 0.0 if _last_us == 0 else (now - _last_us) * 0.000001
		_last_us = now
		if delta > 0.25 or not get_window().has_focus(): # пауза, загрузка, окно свёрнуто — не считаем
			_warm = maxf(_warm, 1.0)
			_slow = 0.0
			return
		if _warm > 0.0:
			_warm -= delta
			return
		_avg_dt = lerpf(_avg_dt, delta, 0.1)
		var rid := _vp.get_viewport_rid()
		var work := maxf(RenderingServer.viewport_get_measured_render_time_cpu(rid),
			RenderingServer.viewport_get_measured_render_time_gpu(rid)) * 0.001
		var missing := _avg_dt > SLOW_DT
		# запас: кадр укладывается в 60 Гц и сам рендер занимает меньше половины кадра
		# (без замеров времени рендера вверх не идём — иначе качались бы между ступенями)
		var headroom := _avg_dt < 1.0 / 57.0 and work > 0.0 and work < 0.008
		_slow = _slow + delta if missing else 0.0
		_fast = _fast + delta if headroom else 0.0
		if _slow >= DOWN_AFTER and level < MAX_LEVEL:
			_slow = 0.0
			_fast = 0.0
			_up_penalty = minf(_up_penalty + 20.0, 120.0)
			_set_level(level + 1)
		elif _fast >= UP_AFTER + _up_penalty and level > 0:
			_fast = 0.0
			_slow = 0.0
			_set_level(level - 1)

	func _set_level(l: int) -> void:
		level = l
		_warm = 1.5 # пересоздание буферов даёт разовый провал
		_vp.msaa_3d = _base_msaa if l < 1 else Viewport.MSAA_DISABLED
		if l >= 1 and _vp.screen_space_aa == Viewport.SCREEN_SPACE_AA_DISABLED:
			_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		if l >= 2:
			_vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		_vp.scaling_3d_scale = maxf(_base_scale * SCALES[l], 0.4)
		_apply_env()
		if l < 3:
			_sun.directional_shadow_mode = _base_shadow_mode
			_sun.directional_shadow_max_distance = _base_shadow_dist
		elif l < 4:
			# 4 каскада = 4 прохода по всем предметам; 2 каскада почти так же чётко вблизи
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS 					if _base_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS else _base_shadow_mode
			_sun.directional_shadow_max_distance = minf(_base_shadow_dist, 25.0)
		else:
			_sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
			_sun.directional_shadow_max_distance = minf(_base_shadow_dist, 15.0)
		_sun.shadow_enabled = l < 6
		RenderingServer.directional_soft_shadow_filter_set_quality(
			_base_soft if l < 3 else RenderingServer.SHADOW_QUALITY_HARD)
		# процессор не успевает: меньше шагов физики за кадр (игра чуть замедляется вместо лавины лагов)
		Engine.max_physics_steps_per_frame = _base_steps if l < 4 else mini(_base_steps, 2)
		var main := get_parent()
		if main and main.has_signal("status_changed"):
			main.status_changed.emit("Автокачество: ступень %d из %d (%d%% разрешения 3D)" % [l, MAX_LEVEL, roundi(_vp.scaling_3d_scale * 100.0)])

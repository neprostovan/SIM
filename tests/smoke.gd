extends SceneTree
const UserGuard := preload("res://tests/user_guard.gd")
## Дымовой тест: запускает игру без окна и прогоняет основные действия.
## Запуск:  godot --headless -s res://tests/smoke.gd            (ПК-режим)
##          godot --headless -s res://tests/smoke.gd -- --touch (сенсорный режим)
## Успех: в выводе есть «SMOKE OK» и нет строк «SCRIPT ERROR» / «ERROR:».
## Сохранение пишет в слот 9, слот игрока (1) не трогается.

const SLOT := 9

var main: Node3D
var player: Node


func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _step(name: String) -> void:
	print("[smoke] ", name, " | props: ", get_nodes_in_group("props").size())


func _hit(body: Node3D) -> Dictionary:
	return {"collider": body, "position": body.global_position + Vector3.UP * 0.1, "normal": Vector3.UP}


## Сколько предметов каждого вида сейчас в мире (обломки без вида — «?»).
func _census() -> Dictionary:
	var out := {}
	for n in get_nodes_in_group("props"):
		if n.is_queued_for_deletion() or n.has_meta("contraption_part"):
			continue
		var k := str(n.get_meta("contraption", n.get_meta("kind", "?")))
		if n is SoftBody3D:
			k = "sheet"
		elif n.get_meta("tool_magnet", false):
			k = "magnet"
		out[k] = out.get(k, 0) + 1
	return out


## Сколько связей каждого вида (сварка/мотор/верёвка) и магнитов в мире.
func _link_census() -> Dictionary:
	var out := {}
	for n in get_nodes_in_group("tool_links"):
		if not n.is_queued_for_deletion():
			var k := str(n.get_meta("tool_kind", "?"))
			out[k] = out.get(k, 0) + 1
	for n in get_nodes_in_group("props"):
		if not n.is_queued_for_deletion() and n.get_meta("tool_magnet", false):
			out["magnet"] = out.get("magnet", 0) + 1
	return out


func _run() -> void:
	UserGuard.backup()
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	main = current_scene as Node3D
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	assert(main and player, "нет сцены или игрока")
	var kinds: Array = main.Props.KINDS

	_step("спавн всех видов")
	for i in kinds.size():
		main.spawn(kinds[i], Vector3(-14.0 + i, 1.2, -8.0))
		await _frames(3)
	await _frames(60)

	_step("инструменты")
	var tools: RefCounted = player.tools
	for t in tools.TOOL_NAMES.size():
		var a: RigidBody3D = main.spawn("box", Vector3(-6 + t, 0.5, 9))
		var b: RigidBody3D = main.spawn("plank", Vector3(-6 + t, 1.2, 9))
		await _frames(2)
		tools.tool = t
		tools.click(_hit(a), a.global_position + Vector3.BACK * 2.0)
		tools.click(_hit(b), b.global_position + Vector3.BACK * 2.0)
		await _frames(5)
		tools.cancel()
		tools.unjoin(a)
	# провод: батарея → выключатель → лампа
	var wired: Array = []
	for k in ["battery", "switch", "lamp"]:
		wired.append(main.spawn(k, Vector3(3 + wired.size(), 0.5, 9)))
	await _frames(5)
	if "WIRE" in tools:
		tools.tool = tools.WIRE
		for pair in [[0, 1], [1, 2]]:
			if wired[pair[0]] and wired[pair[1]]:
				tools.click(_hit(wired[pair[0]]))
				tools.click(_hit(wired[pair[1]]))
	tools.tool = tools.GRAB
	await _frames(30)

	_step("действия игрока")
	for m in ["build_wall", "build_dominoes", "spawn_selected", "grab", "throw_held", "grab", "release",
			"push", "toggle_freeze", "toggle_freeze", "use_tool", "cycle_tool", "unjoin_target", "reset_pins",
			"toggle_build_mode", "toggle_build_mode", "delete_target", "jump"]:
		player.call(m)
		await _frames(6)
	for i in kinds.size():
		main.cycle_kind()
		await _frames(1)

	_step("гравитация, замедление, AR")
	main.toggle_gravity()
	await _frames(20)
	main.toggle_gravity()
	main.toggle_slowmo()
	await _frames(20)
	main.toggle_slowmo()
	player.set_ar_mode(true)
	await _frames(20)
	player.set_ar_mode(false)
	await _frames(10)
	player.set_vr_mode(true)
	await _frames(30)
	player.vr_action()
	await _frames(10)
	player.set_vr_mode(false)
	await _frames(10)

	_step("оружие")
	player.global_position = Vector3(0, 0.1, 3)
	for i in 6:
		player.cycle_weapon()
		await _frames(2)
		for shot in 4:
			player.use_tool()
			await _frames(8)
		player.fire_held = false
	await _frames(200) # ракета и граната долетают и взрываются
	player.cycle_weapon() # убрать оружие
	assert(not player.tools.is_weapon(), "оружие не убралось")

	_step("падение за край")
	player.global_position = Vector3(60, -40, 60)
	await _frames(5)
	if player.global_position.y < -1.0:
		push_error("smoke: игрок не вернулся после падения за край")

	_step("бомбы, стекло, ломкий ящик")
	var bombs: Array = []
	for i in 3:
		bombs.append(main.spawn("bomb", Vector3(-3 + i * 0.6, 0.4, -6)))
	main.spawn("pane", Vector3(-2.5, 0.6, -5))
	main.spawn("crate", Vector3(-2.0, 0.4, -6.6))
	main.spawn("bottle", Vector3(-3.0, 0.4, -6.6))
	main.spawn("flashbang", Vector3(-1.0, 0.4, -6.6))
	await _frames(20)
	bombs[0].explode()
	await _frames(240)

	_step("пиротехника и пчёлы")
	main.clear_all()
	await _frames(5)
	main.spawn("garlic", Vector3(4, 0.2, 4))
	await _frames(90)
	var garlic_n: int = _census().get("garlic", 0)
	main.spawn("firecracker", Vector3(4.2, 0.2, 4))
	main.spawn("firework", Vector3(-4, 0.2, 4))
	await _frames(260) # петарда хлопает рядом — чесночки должны хлопнуть цепочкой
	print("[smoke] чесночков до петарды: ", garlic_n, ", после: ", _census().get("garlic", 0))
	if garlic_n == 0 or _census().get("garlic", 0) >= garlic_n:
		push_error("smoke: чесночки не хлопнули от петарды")
	if _census().has("firecracker") or _census().has("firework"):
		push_error("smoke: петарда/салют не сработали")
	var spin: RigidBody3D = main.spawn("spinner", Vector3(-6, 0.2, 6))
	var spin_top := 0.0
	for i in 240: # фитиль 1.5 с + 3.5 с горения
		await _frames(1)
		if is_instance_valid(spin):
			spin_top = maxf(spin_top, spin.global_position.y)
	print("[smoke] пчёлка (салют) поднялась до ", snappedf(spin_top, 0.1), " м, жива: ", is_instance_valid(spin))
	if spin_top < 1.0:
		push_error("smoke: пчёлка не взлетела")
	await _frames(480)
	if is_instance_valid(spin) and spin.is_in_group("props"):
		push_error("smoke: огарок пчёлки не исчез")
	player.global_position = Vector3(0, 0.1, -3)
	var hp0: float = player.get("hp") if "hp" in player else 0.0
	main.spawn("bees", Vector3(0, 0.3, -5))
	print("[smoke] после роя: ", _census())
	await _frames(360)
	print("[smoke] пчёл: ", _census().get("bees", 0), ", здоровье игрока ", hp0, " → ", player.get("hp"))
	main.spawn("bomb", Vector3(0, 0.3, -4))
	await _frames(240)
	main.clear_all()
	await _frames(5)

	_step("связи для проверки сохранения")
	var la: RigidBody3D = main.spawn("box", Vector3(10, 0.2, -10))
	var lb: RigidBody3D = main.spawn("box", Vector3(10.4, 0.2, -10))
	var lc: RigidBody3D = main.spawn("cylinder", Vector3(10.8, 0.4, -10))
	await _frames(3)
	tools.make_weld(la, lb, Transform3D(Basis(), Vector3(10.2, 0.2, -10)))
	tools.make_rope(lb, lc, Vector3.ZERO, Vector3.ZERO, 0.6)
	tools.make_rope(la, null, Vector3.ZERO, Vector3(10, 2, -10), 2.0)
	tools.make_motor(lc, null, Transform3D(Basis(), lc.global_position), 5.0)
	tools.make_magnet(main.props_root, Transform3D(Basis(), Vector3(12, 0.1, -10)))
	await _frames(10)
	var links_before := _link_census()
	var sheet_pos := Vector3.INF
	for n in get_nodes_in_group("props"):
		if n is SoftBody3D:
			sheet_pos = n.get_point_transform(0)

	_step("сохранение, очистка, загрузка, отмена")
	var before := get_nodes_in_group("props").size()
	var kinds_before := _census()
	main.save_scene(SLOT)
	main.clear_all()
	await _frames(10)
	assert(get_nodes_in_group("props").is_empty(), "«Очистить» оставила предметы")
	main.load_scene(SLOT)
	await _frames(30)
	var after := get_nodes_in_group("props").size()
	print("[smoke] до сохранения: ", before, ", после загрузки: ", after)
	var links_after := _link_census()
	print("[smoke] связи до: ", links_before, ", после: ", links_after)
	if links_before != links_after:
		push_error("smoke: связи не пережили сохранение")
	var kinds_after := _census()
	for n in get_nodes_in_group("props"):
		if n is SoftBody3D and not n.is_queued_for_deletion():
			print("[smoke] простыня: угол до ", sheet_pos, ", угол после ", n.get_point_transform(0))
	for k in kinds_before:
		if kinds_after.get(k, 0) != kinds_before[k]:
			print("[smoke] разница после загрузки: ", k, " ", kinds_before[k], " → ", kinds_after.get(k, 0))
			if k != "?": # обломки («?») не сохраняются намеренно
				push_error("smoke: вид «%s» не пережил сохранение" % k)
	for i in 6:
		main.undo()
		await _frames(5)
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://sandbox_slot_%d.json" % SLOT))

	_step("автокачество и профиль слабого ПК")
	print("[smoke] слабый ПК по мнению игры: ", main.Quality.is_weak_pc(), " (", OS.get_processor_name(), ")")
	var fa: Node = main.Quality.FlatAdapt.new()
	var steps0 := Engine.max_physics_steps_per_frame
	main.env.glow_enabled = true
	main.env.fog_enabled = true
	fa.setup(main.get_viewport(), main.sun, main.env, 1.0, RenderingServer.SHADOW_QUALITY_SOFT_MEDIUM)
	main.add_child(fa)
	for l in [1, 2, 3, 4, 5, 6, 3, 0]:
		fa._set_level(l)
		await _frames(3)
		if l >= 2 and main.env.glow_enabled:
			push_error("smoke: автокачество %d не выключило glow" % l)
		if l >= 4 and Engine.max_physics_steps_per_frame > 2:
			push_error("smoke: автокачество %d не ограничило шаги физики" % l)
	if not main.env.glow_enabled or not main.env.fog_enabled or Engine.max_physics_steps_per_frame != steps0:
		push_error("smoke: ступень 0 не вернула glow/туман/шаги физики")
	fa.set_ar(true)
	if main.env.glow_enabled or main.env.fog_enabled:
		push_error("smoke: в AR туман/glow должны быть выключены")
	fa.set_ar(false)
	fa.queue_free()
	for prof in ["phone", "pc_low"]:
		main.Quality.apply(main, prof, main.sun, main.env)
		print("[smoke] профиль ", prof, ": 3D ", main.get_viewport().scaling_3d_scale,
				", шагов физики ", Engine.max_physics_steps_per_frame)
		await _frames(10)

	_step("босс")
	main.clear_all()
	await _frames(5)
	main.spawn("ragdoll", Vector3(0, 1.0, -8))
	await _frames(30)
	main.spawn("knight_kit", Vector3(0, 1.4, -8))
	await _frames(240)
	var boss := get_first_node_in_group("boss")
	print("[smoke] босс появился: ", boss != null)
	if boss:
		await _frames(900)
		boss.take_damage(1.0e6)
		await _frames(600)
	main.clear_all()
	await _frames(30)

	print("SMOKE OK")
	UserGuard.restore()
	quit()

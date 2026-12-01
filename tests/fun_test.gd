extends SceneTree
## Постройки, пушка, комбо разрушения, задания: godot --headless -s res://tests/fun_test.gd → «FUN OK».
const UserGuard := preload("res://tests/user_guard.gd")


func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	UserGuard.backup()
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	var main := current_scene as Node3D
	var player: Node3D
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	player.global_position = Vector3(0, 0.1, 33)
	var ms = main.missions
	ms.reset_all()
	var n0 := get_nodes_in_group("props").size()
	main.spawn("house", Vector3(20, 0.5, 22))
	main.spawn("crate_tower", Vector3(-20, 0.5, 34))
	main.spawn("barrel_pyramid", Vector3(-30, 0.5, 34))
	await _frames(60)
	var n1 := get_nodes_in_group("props").size()
	print("[fun] тел в постройках: ", n1 - n0)
	var moving := 0
	for b in get_nodes_in_group("props"):
		if b is RigidBody3D and (b as RigidBody3D).linear_velocity.length() > 0.5:
			moving += 1
	print("[fun] движется сразу после постройки: ", moving)
	if moving > 5:
		push_error("fun: постройки сами разваливаются")
	# пушка в 8 м от дома, смотрит на него
	var cannon: RigidBody3D = main.spawn("cannon", Vector3(20, 0.5, 31))
	await _frames(30)
	cannon.global_basis = Basis.looking_at(Vector3(0, 0, -1), Vector3.UP)
	await _frames(5)
	print("[fun] пушка: ", cannon.fire(), " / ", cannon.fire())
	await _frames(20)
	var peak := 0
	for i in 120:
		await _frames(1)
		peak = maxi(peak, ms.combo_now())
	print("[fun] комбо от ядра в дом: ", peak)
	# пирамида: одна бочка — рвутся все
	var barrels := get_nodes_in_group("props").filter(func(n): return n.get_meta("kind", "") == "barrel")
	print("[fun] бочек: ", barrels.size())
	barrels[0].explode()
	var peak2 := 0
	for i in 150:
		await _frames(1)
		peak2 = maxi(peak2, ms.combo_now())
	var left := get_nodes_in_group("props").filter(func(n): return n.get_meta("kind", "") == "barrel").size()
	print("[fun] после взрыва бочек осталось ", left, ", комбо ", peak2, ", задания: barrels ", ms.is_done("barrels"))
	if left > 2:
		push_error("fun: бочки не взорвались цепочкой")
	if not ms.is_done("barrels"):
		push_error("fun: задание «3 бочки за 2 с» не засчитано")
	await _frames(120)
	print("[fun] выполнено заданий: ", ms.done_count())
	# J: панель → список → скрыто → панель
	ms.toggle_list()
	ms.toggle_list()
	print("[fun] панель скрыта: ", ms._hidden)
	ms.toggle_list()
	main.clear_all()
	await _frames(5)
	print("FUN OK")
	UserGuard.restore()
	quit()

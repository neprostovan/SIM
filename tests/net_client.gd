extends SceneTree
## Сетевой тест, сторона клиента: подключается к 127.0.0.1 и проверяет, что мир пришёл с хоста
## и что запросы (создать, взять, выстрелить, очистить) доходят.

var main: Node
var player: Node


func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _synced() -> int:
	var n := 0
	for id in main.net._nodes:
		if is_instance_valid(main.net._nodes[id]):
			n += 1
	return n


func _fail(text: String) -> void:
	push_error("net: " + text)


func _run() -> void:
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	main = current_scene
	player = get_first_node_in_group("player")
	# поиск серверов в локальной сети: сервер должен появиться в списке сам
	main.net.player_name = "Тестер"
	main.net._start_listen()
	for i in 40:
		await _frames(10)
		main.net._poll_listen(0.2)
		if not main.net._lan.is_empty():
			break
	print("[client] серверы в сети: ", main.net.server_list())
	if main.net._lan.is_empty():
		_fail("сервер не найден в локальной сети")
	main.net.join("127.0.0.1")
	var waited := 0
	while not main.net.is_client() or _synced() < 30:
		await _frames(10)
		waited += 10
		if waited > 900:
			_fail("мир с хоста не пришёл (тел: %d)" % _synced())
			quit(1)
			return
	await _frames(60)
	print("[client] тел с хоста: ", _synced(), ", предметов в группе: ", get_nodes_in_group("props").size())
	print("[client] игроков вижу: ", main.net._avatars.size(), ", ники: ", main.net._names.values())
	if main.net._names.is_empty():
		_fail("ники не пришли")

	# создать предмет через хоста
	var before := _synced()
	player.spawn_selected()
	main.spawn("ball", Vector3(1, 1, 1))
	await _frames(40)
	print("[client] после спавна: ", _synced())
	if _synced() < before + 2:
		_fail("спавн через хоста не сработал")

	# взять мяч и поднять
	var ball: RigidBody3D
	for n in get_nodes_in_group("props"):
		if str(n.get_meta("kind", "")) == "ball":
			ball = n
			break
	if ball:
		var y0 := ball.global_position.y
		main.net.req_body("grab", ball)
		for i in 60:
			main.net.send_hold(Transform3D(Basis(), Vector3(ball.global_position.x, 3.0, ball.global_position.z)))
			await _frames(1)
		print("[client] мяч: высота ", snappedf(y0, 0.01), " → ", snappedf(ball.global_position.y, 0.01))
		if ball.global_position.y < y0 + 1.0:
			_fail("хват через хоста не сработал")
		main.net.req_simple("throw", Vector3(0, 5, -5))
	else:
		_fail("мяч не найден")

	# инструменты и оружие
	player.global_position = Vector3(0, 0.1, 3)
	player.cycle_tool() # сварка
	player.use_tool()
	await _frames(5)
	player.use_tool()
	for i in 6:
		player.cycle_weapon()
		player.use_tool()
		await _frames(12)
	player.fire_held = false
	player.push()
	player.toggle_freeze()
	player.delete_target()
	player.build_wall()
	main.toggle_slowmo()
	await _frames(40)
	if not main.slowmo:
		_fail("замедление с хоста не пришло")
	main.toggle_slowmo()
	main.toggle_gravity()
	await _frames(40)
	main.toggle_gravity()
	await _frames(120) # взрывы ракеты и гранаты

	# очистить всё
	main.clear_all()
	await _frames(60)
	print("[client] после очистки тел: ", _synced())
	if _synced() > 0:
		_fail("очистка через хоста не сработала")
	main.net.leave()
	await _frames(10)
	print("CLIENT OK")
	quit()

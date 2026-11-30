extends SceneTree
## Сетевой тест, «лёгкий» клиент: подключается к 127.0.0.1 (или -- --addr=хост), ждёт мир, немного играет и выходит.
## Нужен, чтобы проверить сервер с большим числом игроков (запускается в нескольких копиях).

func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	var main := current_scene
	main.net.player_name = "Бот %d" % (randi() % 1000)
	# адрес сервера: -- --addr=ivica-studio.ru (по умолчанию — эта же машина)
	var addr := "127.0.0.1"
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--addr="):
			addr = arg.trim_prefix("--addr=")
	print("net light: подключение к ", addr)
	main.net.join(addr)
	var waited := 0
	while not main.net.is_client() or main.net._nodes.size() < 20:
		await _frames(10)
		waited += 10
		if waited > 1500:
			push_error("net light: мир не пришёл")
			quit(1)
			return
	var player := get_first_node_in_group("player")
	player.global_position = Vector3(randf_range(-6, 6), 0.1, randf_range(2, 8))
	main.spawn("ball", player.global_position + Vector3(0, 1.5, -1.5))
	await _frames(500)
	print("LIGHT OK peers=", main.multiplayer.get_peers().size(), " avatars=", main.net._avatars.size(), " names=", main.net._names.size())
	main.net.leave()
	await _frames(5)
	quit()

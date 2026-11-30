extends SceneTree
## Сетевой тест, сторона хоста. Запускается вместе с tests/net_client.gd (см. README, «Проверка без окна»).

func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	var main := current_scene
	main.net.host()
	assert(main.net.is_host(), "хост не запустился")
	var waited := 0
	while multiplayer_peers(main) == 0 and waited < 1800:
		await _frames(10)
		waited += 10
	print("[host] клиентов: ", multiplayer_peers(main))
	main.spawn("ragdoll", Vector3(2, 1.0, 0))
	main.spawn("bomb", Vector3(-2, 0.3, -2))
	var seen_max := 0
	for i in 150:
		await _frames(10)
		seen_max = maxi(seen_max, get_nodes_in_group("props").size())
		if multiplayer_peers(main) == 0:
			break
	print("[host] предметов максимум: ", seen_max, ", сейчас: ", get_nodes_in_group("props").size())
	print("HOST OK")
	quit()


func multiplayer_peers(main: Node) -> int:
	return main.multiplayer.get_peers().size()

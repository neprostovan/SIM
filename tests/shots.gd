extends SceneTree
const UserGuard := preload("res://tests/user_guard.gd")
## Снимки экрана мастерской и новых предметов: godot --path . -s res://tests/shots.gd -- --out=папка

var out := "user://"


func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out = a.substr(6)
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await process_frame


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	root.get_viewport().get_texture().get_image().save_png(out.path_join(name + ".png"))


func _run() -> void:
	UserGuard.backup()
	change_scene_to_file("res://main.tscn")
	await _frames(40)
	var main := current_scene as Node3D
	var player: Node
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	player.global_position = Vector3(20, 0.1, 25)
	player.rotation.y = PI * 0.5
	player.toggle_build_mode()
	await _frames(5)
	var b = player.builder
	b.place("thruster", Vector3i(0, 0, 2), 4, 0)
	b.place("light_block", Vector3i(1, 0, 0), 0, 0)
	b.place("light_block", Vector3i(-1, 0, 0), 1, 0)
	b.place("wing", Vector3i(2, 0, 0), 0, 0)
	b.place("wing", Vector3i(-2, 0, 0), 1, 0)
	b.place("item:radio", Vector3i(0, 1, 1), 2, 0)
	b.place("item:super_balloon", Vector3i(0, 1, -1), 2, 0)
	b.place("item:tv", Vector3i(0, 1, 0), 2, 1)
	b.select_tab(1)
	b.select_part(0)
	await _frames(20)
	b._mouse = Vector2(560, 300)
	await _frames(5)
	await _shot("1_workshop")
	player.toggle_build_mode()
	await _frames(30)
	player.touch_move = Vector2(0, 1)
	await _frames(90)
	await _shot("2_driving")
	player.touch_move = Vector2.ZERO
	player.stand_up()
	player.global_position = Vector3(-20, 0.1, -10)
	player.rotation.y = 0
	main.clear_all()
	var x := -23.0
	for k in ["ramp", "trampoline", "cone", "barrel", "tire", "brick", "watermelon", "anvil"]:
		main.spawn(k, Vector3(x, 0.6, -15))
		x += 1.2 if k != "ramp" else 2.0
	await _frames(60)
	await _shot("3_items")
	UserGuard.restore()
	quit()

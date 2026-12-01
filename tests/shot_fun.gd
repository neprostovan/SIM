extends SceneTree
## Снимки: постройки, пушка, комбо, трасса. godot --path . -s res://tests/shot_fun.gd -- --out=папка
const UserGuard := preload("res://tests/user_guard.gd")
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
	var player: Node3D
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	main.missions.reset_all()
	player.global_position = Vector3(26, 0.1, 37)
	player.rotation.y = 0.55
	main.spawn("house", Vector3(20, 0.5, 24))
	main.spawn("barrel_pyramid", Vector3(16, 0.5, 26))
	var cannon: RigidBody3D = main.spawn("cannon", Vector3(21, 0.5, 33))
	await _frames(40)
	cannon.global_basis = Basis.looking_at(Vector3(-0.05, 0, -1), Vector3.UP)
	await _frames(20)
	player.camera.rotation.x = -0.12
	await _frames(5)
	await _shot("5_house")
	cannon.fire()
	await _frames(25)
	await _shot("6_combo")
	main.clear_all()
	player.global_position = Vector3(-6, 0.1, 37)
	player.rotation.y = -0.9
	player.camera.rotation.x = -0.05
	await _frames(30)
	await _shot("7_track")
	UserGuard.restore()
	quit()

extends SceneTree
const UserGuard := preload("res://tests/user_guard.gd")
## Снимок босса «Бактерия»: godot --path . -s res://tests/shot_bacteria.gd -- --out=папка
var out := "user://"
func _initialize() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out = a.substr(6)
	_run.call_deferred()
func _frames(n: int) -> void:
	for i in n:
		await process_frame
func _run() -> void:
	UserGuard.backup()
	change_scene_to_file("res://main.tscn")
	await _frames(40)
	var main := current_scene as Node3D
	var player: Node3D
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	player.global_position = Vector3(0, 0.1, 25)
	player.rotation.y = 0.0
	var b = main.spawn("bacteria", Vector3(0, 0.5, 15))
	await _frames(150)
	b.set_physics_process(false)
	b.freeze = true
	b.global_position = player.global_position + Vector3(0.6, 0, -4.5)
	b.rotation.y = PI
	b._fear = 0.7
	await _frames(10)
	var cam: Camera3D = player.camera
	cam.look_at(b.global_position + Vector3.UP * 1.6)
	await _frames(3)
	await RenderingServer.frame_post_draw
	root.get_viewport().get_texture().get_image().save_png(out.path_join("4_bacteria.png"))
	UserGuard.restore()
	quit()

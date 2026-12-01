extends SceneTree
const UserGuard := preload("res://tests/user_guard.gd")
## Босс «Бактерия»: godot --headless -s res://tests/bacteria_test.gd → «BACTERIA OK», без «ERROR».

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
	player.global_position = Vector3(0, 0.1, 20)
	player.rotation.y = 0.0 # смотрим на -Z
	var sun_e: float = main.sun.light_energy
	var b: RigidBody3D = main.spawn("bacteria", Vector3(0, 0.5, 17))
	assert(b != null, "босс не появился")
	print("[bac] появилась в ", b.global_position.snapped(Vector3.ONE * 0.1), ", до игрока ",
			snappedf(b.global_position.distance_to(player.global_position), 0.1), " м")
	assert(main.spawn("bacteria", Vector3(5, 0.5, 5)) == null, "второй босс не должен появиться")
	await _frames(150)
	print("[bac] после интро: ", b.debug_state())
	# отвернулись — должна быстро приблизиться
	player.rotation.y = PI
	var d0 := b.global_position.distance_to(player.global_position)
	await _frames(60)
	var d1 := b.global_position.distance_to(player.global_position)
	print("[bac] отвернулись: дистанция ", snappedf(d0, 0.1), " → ", snappedf(d1, 0.1), ", состояние ", b.debug_state())
	if d1 > d0 - 2.0 and b.debug_state() == "stalk":
		push_error("bacteria: не бросается, когда игрок отвернулся")
	var hp0: float = player.hp
	await _frames(240)
	if b.hp < 790.0:
		push_error("bacteria: ранит сама себя (HP %d без ударов)" % b.hp)
	print("[bac] здоровье игрока ", hp0, " → ", player.hp, ", страх ", snappedf(b._fear, 0.01))
	if player.hp >= hp0:
		push_error("bacteria: за 4 с вплотную ни разу не ударила")
	# бомба рядом ранит
	var hp_b: float = b.hp
	var bomb: RigidBody3D = main.spawn("bomb", b.global_position + Vector3(1.0, 0.3, 0))
	bomb.explode()
	await _frames(20)
	print("[bac] HP босса после бомбы: ", hp_b, " → ", b.hp)
	if b.hp >= hp_b:
		push_error("bacteria: взрыв не ранит")
	b.take_damage(b.hp - 300.0)
	await _frames(5)
	print("[bac] фаза ", b.phase)
	if b.phase != 2:
		push_error("bacteria: не перешла во 2-ю фазу")
	b.take_damage(9999.0)
	await _frames(300)
	print("[bac] после победы: босс жив ", is_instance_valid(b), ", солнце ", main.sun.light_energy, " (было ", sun_e, "), шина ",
			AudioServer.get_bus_index(&"BacteriaMusic"))
	if is_instance_valid(b):
		push_error("bacteria: не исчезла после победы")
	if not is_equal_approx(main.sun.light_energy, sun_e):
		push_error("bacteria: свет не восстановился")
	if AudioServer.get_bus_index(&"BacteriaMusic") >= 0:
		push_error("bacteria: аудиошина осталась")
	print("BACTERIA OK")
	UserGuard.restore()
	quit()

extends SceneTree
const UserGuard := preload("res://tests/user_guard.gd")
## Мастерская и машины: godot --headless -s res://tests/vehicle_test.gd
## Успех — «VEHICLE OK» и нет «ERROR».

var main: Node3D
var player: Node


func _initialize() -> void:
	_run.call_deferred()


func _frames(n: int) -> void:
	for i in n:
		await physics_frame


func _run() -> void:
	UserGuard.backup()
	change_scene_to_file("res://main.tscn")
	await _frames(30)
	main = current_scene as Node3D
	for c in main.get_children():
		if c is CharacterBody3D:
			player = c
	player.global_position = Vector3(25, 0.1, 30)
	player.rotation.y = PI * 0.5 # смотрим на -X: впереди пусто
	main.missions.reset_all()

	# мастерская: чертёж по умолчанию + ускоритель сзади и крылья
	player.toggle_build_mode()
	await _frames(5)
	var b: Node3D = player.builder
	assert(b != null, "мастерская не открылась")
	b.place("thruster", Vector3i(0, 0, 2), 4, 0) # сопло назад (+Z) — толкает вперёд
	b.place("wing", Vector3i(2, 0, 0), 0, 0) # висит в воздухе: не связано — не должно войти
	b.place("block", Vector3i(0, 1, 0), 2, 0)
	b.place("item:radio", Vector3i(0, 1, 1), 2, 0) # на блок сзади ядра
	b.place("item:lamp", Vector3i(0, 1, -1), 2, 0)
	b.select_tab(1)
	b.select_part(2)
	print("[veh] вкладка предметов: ", b.current_part(), ", кнопок ", b._palette_btns.size())
	b.select_tab(0)
	b.click(Vector2(480, 270))
	b.remove_at(Vector3i(0, 1, 0))
	await _frames(5)
	print("[veh] деталей в чертеже: ", b.parts.size())
	player.toggle_build_mode() # «В путь»
	await _frames(10)
	var v: VehicleBody3D = player.my_vehicle
	assert(v != null, "машина не собралась")
	assert(player.riding == v, "игрок не сел в машину")
	var items: Array = v.get_meta("items", [])
	print("[veh] предметов на машине: ", items.size(), " ", items.map(func(n): return n.get_meta("kind", "?")))
	if items.size() != 2:
		push_error("vehicle: предметы не приварились")
	print("[veh] масса ", v.mass, " колёс ", v._wheels.size(), " ускорителей ", v._thrusters.size())
	await _frames(60)
	var p0 := v.global_position
	var fwd0 := -v.global_basis.z
	v.drive(0.0, 1.0, false)
	# drive перезаписывает _ride каждый кадр — эмулируем зажатый газ через touch_move
	player.touch_move = Vector2(0, 1)
	for k in 6:
		await _frames(30)
		print("[veh]   t=", k, " pos ", v.global_position.snapped(Vector3.ONE * 0.01), " v ", snappedf(v.linear_velocity.length(), 0.1),
				" up ", v.global_basis.y.snapped(Vector3.ONE * 0.01), " контакт ", v._wheels.map(func(w): return w.is_in_contact()),
				" eng ", snappedf(v._wheels[0].engine_force, 1))
	var moved := (v.global_position - p0).dot(fwd0)
	for it in items:
		var off: float = (it as Node3D).global_position.distance_to(v.global_position)
		print("[veh] предмет ", it.get_meta("kind"), " от машины ", snappedf(off, 0.01), " м")
		if off > 1.5:
			push_error("vehicle: предмет отстал от машины")
	print("[veh] газ 3 с: вперёд на ", snappedf(moved, 0.01), " м, скорость ", snappedf(v.linear_velocity.length(), 0.1))
	if moved < 3.0:
		push_error("vehicle: машина не едет вперёд")
	var yaw0 := v.global_rotation.y
	player.touch_move = Vector2(1, 1) # вправо
	await _frames(90)
	var dyaw := wrapf(v.global_rotation.y - yaw0, -PI, PI)
	print("[veh] руль вправо: поворот ", snappedf(rad_to_deg(dyaw), 1), "°")
	if dyaw > -0.15:
		push_error("vehicle: руль вправо не поворачивает вправо")
	player.touch_move = Vector2(0, -1) # тормоз
	for k in 4:
		await _frames(30)
		print("[veh]   тормоз v ", snappedf(v.linear_velocity.length(), 0.1), " up ", v.global_basis.y.snapped(Vector3.ONE * 0.01), " brake ", v._wheels[0].brake)
	print("[veh] после тормоза скорость ", snappedf(v.linear_velocity.length(), 0.1))
	player.touch_move = Vector2.ZERO
	await _frames(60)
	var sp0 := v.linear_velocity.length()
	player.boost_held = true
	await _frames(60)
	player.boost_held = false
	print("[veh] ускоритель 1 с: скорость ", snappedf(sp0, 0.1), " → ", snappedf(v.linear_velocity.length(), 0.1))
	if v.linear_velocity.length() < sp0 + 2.0:
		push_error("vehicle: ускоритель не разгоняет")

	# гоночная трасса: проводим машину через ворота по порядку
	var race = main.race
	if race.is_on():
		push_error("race: трасса должна быть выключена по умолчанию")
	main.settings.set_value("race_track", true)
	await _frames(2)
	var gates: Array = race.GATES
	for k in gates.size() + 1:
		var gi: int = k % gates.size()
		var dir: Vector3 = race._dir_at(gi)
		v.global_transform = Transform3D(Basis.looking_at(dir, Vector3.UP), gates[gi] - dir * 3.0 + Vector3.UP * 0.6)
		v.linear_velocity = dir * 8.0
		await _frames(40)
	print("[veh] трасса: ", race.debug_state(), " заданий выполнено ", main.missions.done_count())
	if not main.missions.is_done("race_lap"):
		push_error("race: круг не засчитан")
	main.settings.set_value("race_track", false)
	await _frames(10)
	# авария: в бетонную стену на скорости
	var parts_before: int = v.get_meta("blueprint").size()
	var wall := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = Vector3(8, 4, 1)
	cs.shape = bs
	wall.add_child(cs)
	main.add_child(wall)
	wall.global_transform = Transform3D(v.global_basis, v.global_position - v.global_basis.z * 4.0 + Vector3.UP)
	v.linear_velocity = -v.global_basis.z * 20.0
	await _frames(60)
	var parts_after: int = v.get_meta("blueprint").size()
	print("[veh] сильнейший удар ", snappedf(v.max_hit, 0.1), " м/с, скорость после ", snappedf(v.linear_velocity.length(), 0.1))
	print("[veh] авария: деталей ", parts_before, " → ", parts_after)
	if parts_after >= parts_before:
		push_error("vehicle: удар об стену ничего не оторвал")
	wall.queue_free()

	# сохранение и загрузка с машиной
	player.stand_up()
	main.save_scene(9)
	main.clear_all()
	await _frames(5)
	main.load_scene(9)
	await _frames(20)
	var found := false
	for n in get_nodes_in_group("props"):
		if n is VehicleBody3D:
			found = true
	print("[veh] машина после загрузки: ", found)
	if not found:
		push_error("vehicle: машина не пережила сохранение")
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://sandbox_slot_9.json"))

	# повторный вход в мастерскую убирает прошлую машину
	player.my_vehicle = null
	player.toggle_build_mode()
	await _frames(5)
	player.toggle_build_mode(false)
	await _frames(5)
	# новые предметы
	main.clear_all()
	await _frames(5)
	var tr: RigidBody3D = main.spawn("trampoline", Vector3(-20, 0.5, -20))
	var melon: RigidBody3D = main.spawn("watermelon", Vector3(-15, 4.0, -20))
	var barrel: RigidBody3D = main.spawn("barrel", Vector3(-10, 0.5, -20))
	for k in ["ramp", "cone", "tire", "brick", "anvil"]:
		main.spawn(k, Vector3(-25 + ["ramp", "cone", "tire", "brick", "anvil"].find(k) * 2.5, 0.5, -15))
	await _frames(10)
	var ball: RigidBody3D = main.spawn("ball", tr.global_position + Vector3(0, 2.5, 0))
	var top := 0.0
	for i in 150:
		await _frames(1)
		if i > 40 and is_instance_valid(ball):
			top = maxf(top, ball.global_position.y)
	print("[veh] мяч с батута подлетел до ", snappedf(top, 0.1), " м")
	if top < 3.0:
		push_error("extra: батут не подбрасывает")
	print("[veh] арбуз разбился: ", not is_instance_valid(melon) or not melon.is_in_group("props"))
	if is_instance_valid(melon) and melon.is_in_group("props"):
		push_error("extra: арбуз с 4 м не разбился")
	barrel.set("fuse", 0.0)
	await _frames(5)
	print("[veh] бочка взорвалась: ", not is_instance_valid(barrel))
	if is_instance_valid(barrel):
		push_error("extra: бочка не взорвалась")
	main.clear_all()
	await _frames(5)
	print("VEHICLE OK")
	UserGuard.restore()
	quit()

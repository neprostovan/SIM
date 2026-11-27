extends RigidBody3D
## Бомба: мигает и через несколько секунд разбрасывает всё вокруг.
## Корпус — Materials.METAL (материал, масса ~4 кг и физматериал ставит props.gd).

const RADIUS := 4.0
const POWER := 14.0 # скорость (м/с), которую получает предмет в эпицентре
const WAVE_SPEED := 40.0 # м/с: скорость ударной волны (импульс дальним телам — позже)

var fuse := 3.0
var _mat: StandardMaterial3D


func _ready() -> void:
	var mi := get_node_or_null("Mesh") as MeshInstance3D
	if mi:
		_mat = mi.material_override as StandardMaterial3D


func _physics_process(delta: float) -> void:
	fuse -= delta
	if _mat:
		var rate := 8.0 if fuse < 1.0 else 2.0
		# мигаем яркостью, а не emission_enabled — иначе пересборка шейдера и фризы на мобилках
		_mat.emission_energy_multiplier = 3.0 if fmod(fuse * rate, 1.0) < 0.5 else 0.0
	if fuse <= 0.0:
		explode()


func explode() -> void:
	set_physics_process(false)
	var _mm = get_tree().get_first_node_in_group("memes")
	if _mm:
		_mm.play_at("attacked", global_position) # «На нас напали!»
	var q := PhysicsShapeQueryParameters3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = RADIUS
	q.shape = sphere
	q.transform = Transform3D(Basis(), global_position)
	q.exclude = [get_rid()]
	# fx без типа: методы fx.gd (blast, queue_impulse). Вспышка/волна/копоть — пулы в fx, тут ничего не создаём.
	var fx = get_tree().get_first_node_in_group("fx")
	for hit in get_world_3d().direct_space_state.intersect_shape(q, 128):
		var body := hit["collider"] as RigidBody3D
		if body == null:
			continue
		var d := body.global_position - global_position
		var dist := d.length()
		var delay := dist / WAVE_SPEED # волна доходит до дальних тел позже
		# цепная реакция — и для замороженных бомб (их фитиль всё равно тикает); соседи рвутся, когда их накроет волна
		if body.has_method("explode"):
			body.set("fuse", minf(body.get("fuse"), 0.15 + delay))
		if body.freeze:
			continue
		var k := 1.0 - clampf(dist / RADIUS, 0.0, 1.0)
		var dir := (d + Vector3.UP * 0.5).normalized()
		var imp := dir * POWER * k * body.mass
		if fx:
			fx.queue_impulse(body, imp, delay)
		else:
			body.sleeping = false
			body.apply_central_impulse(imp)
	var sfx = get_tree().get_first_node_in_group("sfx")
	if sfx:
		sfx.play("explosion", global_position)
	if fx:
		fx.burst("explosion", global_position)
		var ex: Array[RID] = [get_rid()]
		fx.blast(global_position, RADIUS, ex)
	queue_free()

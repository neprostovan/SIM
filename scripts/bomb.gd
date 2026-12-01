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
	var ex: Array[RID] = [get_rid()]
	detonate(self, global_position, ex)
	queue_free()


## Взрыв в точке pos: ударная волна по телам, цепная реакция, звук, огонь, копоть. node — любой узел
## в дереве (нужен мир и группы), exclude — RID самого источника. Его же зовут ракеты и гранаты
## (weapons.gd); player_dmg > 0 — урон игрокам и боссу в эпицентре (у обычной бомбы 0: песочница).
static func detonate(node: Node3D, pos: Vector3, exclude: Array[RID], radius := RADIUS, power := POWER, player_dmg := 0.0) -> void:
	var tree := node.get_tree()
	load("res://scripts/missions.gd").report(tree, "destroy", 2)
	var q := PhysicsShapeQueryParameters3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = radius
	q.shape = sphere
	q.transform = Transform3D(Basis(), pos)
	q.exclude = exclude
	# fx без типа: методы fx.gd (blast, queue_impulse). Вспышка/волна/копоть — пулы в fx, тут ничего не создаём.
	var fx = tree.get_first_node_in_group("fx")
	var seen := {} # тело с несколькими формами (машинка, бутылка) приходит по разу на форму — толкаем один раз
	for hit in node.get_world_3d().direct_space_state.intersect_shape(q, 128):
		var col: Object = hit["collider"]
		if col == null or seen.has(col):
			continue
		seen[col] = true
		if player_dmg > 0.0 and col is Node3D and col.has_method("take_damage"):
			var pd: Vector3 = (col as Node3D).global_position + Vector3.UP * 0.9 - pos
			var pk := 1.0 - clampf(pd.length() / radius, 0.0, 1.0)
			if pk > 0.0:
				col.take_damage(player_dmg * pk, (pd.normalized() + Vector3.UP * 0.4) * power * 0.6 * pk)
		var body := col as RigidBody3D
		if body == null:
			continue
		var d := body.global_position - pos
		var dist := d.length()
		var delay := dist / WAVE_SPEED # волна доходит до дальних тел позже
		# цепная реакция — и для замороженных бомб (их фитиль всё равно тикает); соседи рвутся, когда их накроет волна
		if body.has_method("explode") and "fuse" in body:
			body.set("fuse", minf(body.get("fuse"), 0.15 + delay))
		if body.freeze:
			continue
		var k := 1.0 - clampf(dist / radius, 0.0, 1.0)
		var dir := (d + Vector3.UP * 0.5).normalized()
		var imp := dir * power * k * body.mass
		if fx:
			fx.queue_impulse(body, imp, delay)
		else:
			body.sleeping = false
			body.apply_central_impulse(imp)
	var net = tree.get_first_node_in_group("net")
	if net:
		net.broadcast_boom(pos, radius) # сетевая игра: клиентам — звук и вспышка
	var sfx = tree.get_first_node_in_group("sfx")
	if sfx:
		sfx.play("explosion", pos)
	if fx:
		fx.burst("explosion", pos)
		fx.blast(pos, radius, exclude)

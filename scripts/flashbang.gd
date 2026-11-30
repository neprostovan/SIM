extends RigidBody3D
## Светошумовая граната: через FUSE с хлопает (звук пользователя flashbang.mp3), яркая вспышка,
## лёгкий толчок. Если игрок (ПК/телефон) рядом и смотрит в её сторону — экран белеет и медленно отходит.
## В шлеме экран не засвечиваем (резкая белая засветка в VR неприятна) — только звук и свет.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")

const FUSE := 2.0
const BLIND_RANGE := 15.0 # м — дальше не слепит
const BLIND_TIME := 2.5 # с — сколько отходит белый экран
const PUSH_RADIUS := 3.0
const PUSH := 3.0 # м/с в эпицентре — не разрушает, только подталкивает
const R := 0.04
const H := 0.12

var fuse := FUSE
var _done := false

static var _mesh: ArrayMesh


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "flashbang")
	Materials.setup_body(self, Materials.METAL, PI * R * R * H, 0.4)
	if _mesh == null:
		_mesh = Meshes.rounded_cylinder(R, H)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = _mesh
	mi.layers = Materials.PROP_LAYERS
	mi.material_override = Materials.material(Materials.METAL, Color(0.32, 0.38, 0.28))
	Materials.lod(mi, Materials.RANGE_SMALL)
	add_child(mi)
	var col := CollisionShape3D.new()
	var cs := CylinderShape3D.new()
	cs.radius = R
	cs.height = H
	col.shape = cs
	add_child(col)


func _physics_process(delta: float) -> void:
	fuse -= delta
	if fuse <= 0.0 and not _done:
		explode()


## Тоже взрывается от бомбы рядом (bomb.gd укорачивает fuse у тел с методом explode).
func explode() -> void:
	if _done or not is_inside_tree():
		return
	_done = true
	var pos := global_position
	var mm = get_tree().get_first_node_in_group("memes")
	if mm:
		mm.play_at("flashbang", pos)
	_flash_light(pos)
	_push(pos)
	_blind_player(pos)
	queue_free()


func _push(pos: Vector3) -> void:
	var q := PhysicsShapeQueryParameters3D.new()
	var sphere := SphereShape3D.new()
	sphere.radius = PUSH_RADIUS
	q.shape = sphere
	q.transform = Transform3D(Basis(), pos)
	q.exclude = [get_rid()]
	var seen := {} # тело с несколькими формами приходит по разу на форму
	for hit in get_world_3d().direct_space_state.intersect_shape(q, 32):
		var b := hit["collider"] as RigidBody3D
		if b == null or b.freeze or seen.has(b):
			continue
		seen[b] = true
		var d := b.global_position - pos
		var k := 1.0 - clampf(d.length() / PUSH_RADIUS, 0.0, 1.0)
		b.sleeping = false
		b.apply_central_impulse((d + Vector3.UP * 0.3).normalized() * PUSH * k * b.mass)


## Короткая очень яркая вспышка (свет без теней, гаснет за 0.4 с).
func _flash_light(pos: Vector3) -> void:
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.97, 0.9)
	l.light_energy = 25.0
	l.omni_range = 14.0
	l.shadow_enabled = false
	get_parent().add_child(l)
	l.global_position = pos + Vector3.UP * 0.2
	var tw := l.create_tween()
	tw.tween_property(l, "light_energy", 0.0, 0.4)
	tw.tween_callback(l.queue_free)


## Белый экран: сила — по расстоянию и тому, смотрит ли игрок в сторону вспышки.
func _blind_player(pos: Vector3) -> void:
	if get_viewport().use_xr:
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var to := pos - cam.global_position
	var dist := to.length()
	if dist > BLIND_RANGE:
		return
	var facing := clampf(-cam.global_basis.z.dot(to.normalized()), 0.0, 1.0)
	var k := (1.0 - dist / BLIND_RANGE) * (0.35 + 0.65 * facing)
	if k < 0.05:
		return
	var layer := CanvasLayer.new()
	layer.layer = 100
	var rect := ColorRect.new()
	rect.color = Color(1, 1, 1, clampf(k * 1.3, 0.0, 1.0))
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(rect)
	get_tree().root.add_child(layer)
	var tw := layer.create_tween()
	tw.tween_interval(0.25 * k) # секунду-другую «ничего не видно», потом отходит
	tw.tween_property(rect, "color:a", 0.0, BLIND_TIME * k).set_ease(Tween.EASE_IN)
	tw.tween_callback(layer.queue_free)

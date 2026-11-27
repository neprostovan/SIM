extends RigidBody3D
## «Комплект рыцаря»: связка шлем + нагрудник + меч. Коснулся манекена (или его сварили с частью
## манекена) — манекен и комплект исчезают, на месте таза появляется босс (boss.gd). Босс один.

const Materials := preload("res://scripts/materials.gd")
const Meshes := preload("res://scripts/meshes.gd")
const Boss := preload("res://scripts/boss.gd")

const SIZE := Vector3(0.42, 0.5, 0.22)
const CHECK_EVERY := 0.3

var _check_t := 0.0
var _done := false
var _toast_t := -100.0


func _init() -> void:
	add_to_group("props")
	set_meta("kind", "knight_kit")
	Materials.setup_body(self, Materials.METAL, SIZE.x * SIZE.y * SIZE.z, 0.12)
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 4
	var steel := Materials.material(Materials.METAL, Color(0.55, 0.57, 0.62))
	var dark := Materials.shared_material(Materials.METAL, Color(0.25, 0.22, 0.2))
	# нагрудник — главный меш "Mesh" (его красят/подсвечивают инструменты)
	var mi := MeshInstance3D.new()
	mi.name = "Mesh"
	mi.mesh = Meshes.rounded_box(Vector3(0.38, 0.42, 0.14), 0.05)
	mi.layers = Materials.PROP_LAYERS
	mi.material_override = steel
	Materials.lod(mi, Materials.RANGE_MEDIUM)
	add_child(mi)
	# шлем сверху
	_part(Meshes.rounded_box(Vector3(0.2, 0.22, 0.22), 0.06), Vector3(0, 0.3, 0), steel)
	_part(Meshes.rounded_box(Vector3(0.16, 0.025, 0.02)), Vector3(0, 0.32, -0.115), dark) # прорезь
	# меч — по диагонали поверх нагрудника
	var tilt := Basis(Vector3(0, 0, 1), 0.5)
	_part(Meshes.rounded_box(Vector3(0.05, 0.62, 0.015)), Vector3(0.02, 0.0, -0.09), steel, tilt)
	_part(Meshes.rounded_box(Vector3(0.18, 0.03, 0.03)), Vector3(0.17, -0.27, -0.09), dark, tilt)
	_part(Meshes.rounded_cylinder(0.018, 0.12), Vector3(0.22, -0.36, -0.09), dark, tilt)
	var col := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = SIZE
	col.shape = bs
	col.position.y = 0.04
	add_child(col)
	body_entered.connect(_on_body_entered)


func _part(mesh: Mesh, pos: Vector3, mat: Material, b := Basis()) -> void:
	var m := MeshInstance3D.new()
	m.mesh = mesh
	m.layers = Materials.PROP_LAYERS
	m.material_override = mat
	m.transform = Transform3D(b, pos)
	Materials.lod(m, Materials.RANGE_MEDIUM)
	add_child(m)


static func is_dummy(n: Variant) -> bool:
	if not is_instance_valid(n) or not (n is RigidBody3D):
		return false
	var b := n as Node
	if b.is_queued_for_deletion() or not b.is_in_group("props"):
		return false
	return str(b.get_meta("contraption", "")) == "ragdoll" or b.has_meta("contraption_part")


func _on_body_entered(b: Node) -> void:
	if is_dummy(b):
		_transform.call_deferred(b)


func _physics_process(delta: float) -> void:
	_check_t += delta
	if _check_t < CHECK_EVERY or _done:
		return
	_check_t = 0.0
	# сварка инструментом: связи в группе tool_links с meta tool_a/tool_b
	for link in get_tree().get_nodes_in_group("tool_links"):
		var a = link.get_meta("tool_a", null)
		var b = link.get_meta("tool_b", null)
		if not is_instance_valid(a) or not is_instance_valid(b):
			continue
		if a == self and is_dummy(b):
			_transform(b)
			return
		if b == self and is_dummy(a):
			_transform(a)
			return


## Таз манекена по любой его части.
func _pelvis_of(part: Node) -> Node3D:
	if str(part.get_meta("contraption", "")) == "ragdoll":
		return part as Node3D
	for n in get_tree().get_nodes_in_group("props"):
		if str(n.get_meta("contraption", "")) == "ragdoll" and part in (n.get_meta("contraption_parts", []) as Array):
			return n as Node3D
	return null


func _transform(part: Node) -> void:
	if _done or not is_inside_tree() or not is_dummy(part):
		return
	var main = get_tree().current_scene
	if not get_tree().get_nodes_in_group("boss").is_empty():
		var now := Time.get_ticks_msec() / 1000.0
		if now - _toast_t > 3.0 and main and main.has_signal("status_changed"):
			_toast_t = now
			main.status_changed.emit("Босс уже здесь")
		return
	var pelvis := _pelvis_of(part)
	if pelvis == null:
		return
	_done = true
	var pos := pelvis.global_position
	var parts: Array = pelvis.get_meta("contraption_parts", [pelvis])
	var ex: Array[RID] = [get_rid()]
	for p in parts:
		if is_instance_valid(p) and p is CollisionObject3D:
			ex.append((p as CollisionObject3D).get_rid())
	var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * 0.5, pos + Vector3.DOWN * 10.0)
	q.exclude = ex
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	var ground: Vector3 = hit["position"] if not hit.is_empty() else Vector3(pos.x, 0.0, pos.z)
	for p in parts:
		if is_instance_valid(p):
			p.remove_from_group("props")
			p.queue_free()
	remove_from_group("props")
	var parent := get_parent()
	var boss: RigidBody3D = Boss.new()
	boss.home = ground
	parent.add_child(boss)
	boss.global_position = ground
	queue_free()

extends RefCounted
## Удержание предмета через скорости: объект тянется к цели, но остаётся физическим
## (сталкивается, а после отпускания летит с текущей скоростью — бросок).

const STIFFNESS := 0.6
const MAX_SPEED := 40.0


static func drive(body: RigidBody3D, target: Transform3D, delta: float, follow_rotation := true) -> void:
	var step := maxf(delta, 0.0001)
	var v := (target.origin - body.global_position) / step * STIFFNESS
	body.linear_velocity = v.limit_length(MAX_SPEED)
	if not follow_rotation:
		body.angular_velocity *= 0.8
		return
	var q := (target.basis.orthonormalized() * body.global_basis.orthonormalized().inverse()).get_rotation_quaternion()
	if q.w < 0.0:
		q = -q
	var angle := q.get_angle()
	if angle < 0.0001:
		body.angular_velocity = Vector3.ZERO
	else:
		body.angular_velocity = q.get_axis() * angle / step * STIFFNESS

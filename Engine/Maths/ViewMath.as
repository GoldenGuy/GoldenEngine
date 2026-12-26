
// Shared first-person camera math. ViewDirection is the actual aim direction
// (positive pitch looks down); ViewOrientation adds roll around the camera's
// local forward axis so sway stays lateral at every heading.
Vec3f ViewDirection(float yaw_deg, float pitch_deg)
{
	float yaw = yaw_deg * Maths::Pi / 180.0f;
	float pitch = pitch_deg * Maths::Pi / 180.0f;
	float horizontal = Maths::Cos(pitch);
	return Vec3f(horizontal * Maths::Sin(yaw), -Maths::Sin(pitch),
		horizontal * Maths::Cos(yaw));
}

Quaternion ViewOrientation(float yaw_deg, float pitch_deg, float roll_deg)
{
	float yaw = yaw_deg * Maths::Pi / 180.0f;
	float pitch = pitch_deg * Maths::Pi / 180.0f;
	float roll = roll_deg * Maths::Pi / 180.0f;
	Quaternion look(pitch, yaw, 0.0f);
	Vec3f local_forward(0.0f, 0.0f, 1.0f);
	Quaternion local_roll = QuatFromAngleAxis(roll, local_forward);
	return look.opMul(local_roll);
}

Vec3f ViewRight(const Quaternion&in orientation)
{
	Vec3f local_right(1.0f, 0.0f, 0.0f);
	return orientation.opMul(local_right);
}

Vec3f ViewForward(const Quaternion&in orientation)
{
	Vec3f local_forward(0.0f, 0.0f, 1.0f);
	return orientation.opMul(local_forward);
}

// Free-fly steering: forward/back follows the full view direction, strafing
// stays horizontal, and vertical input is world up/down.
Vec3f ViewRelativeMoveDirection(float yaw_deg, float pitch_deg,
	float forward_axis, float right_axis, float up_axis)
{
	float yaw = yaw_deg * Maths::Pi / 180.0f;
	Vec3f right(Maths::Cos(yaw), 0.0f, -Maths::Sin(yaw));
	Vec3f direction = ViewDirection(yaw_deg, pitch_deg) * forward_axis
		+ right * right_axis + Vec3f(0.0f, up_axis, 0.0f);
	if (direction.Length() > 0.0f)
		direction.Normalize();
	return direction;
}

// End of a third-person camera boom: behind the view pivot along the actual
// look direction, with an optional over-the-shoulder lateral offset.
Vec3f ViewThirdPersonCameraPosition(Vec3f pivot, Vec3f forward, Vec3f right,
	float distance, float shoulder)
{
	return pivot - forward * distance + right * shoulder;
}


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

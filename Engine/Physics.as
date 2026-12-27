// GoldenEngine physics facade. The implementation is split by responsibility:
// values/math/shapes, broadphase, narrowphase, world/solver, public handles,
// and kinematic movement. Include this file; do not depend on the private files.

#include "Physics/Foundation.as"
#include "Physics/Broadphase.as"
#include "Physics/Collision.as"
#include "Physics/Facades.as"
#include "Physics/World.as"
#include "Physics/PhysicsMovement.as"

PhysicsWorld@ g_physics;

PhysicsWorld@ GetPhysics()
{
	if (g_physics is null) @g_physics = PhysicsWorld();
	return g_physics;
}

// Projectile/aiming code still tests a ray against a box that is already a
// logical target (a player hitbox or a rigid/AABB cube), not a world collider.
// Kept as a small public utility after the old procedural physics was removed.
bool RayAABB(Vec3f start, Vec3f end, AABB box, float&out hit_t,
	Vec3f&out normal)
{
	Vec3f delta = end - start;
	float[] s = { start.x, start.y, start.z };
	float[] d = { delta.x, delta.y, delta.z };
	float[] lo = { box.min.x, box.min.y, box.min.z };
	float[] hi = { box.max.x, box.max.y, box.max.z };
	float tmin = 0.0f;
	float tmax = 1.0f;
	int hit_axis = -1;
	float hit_sign = 0.0f;
	for (uint axis = 0; axis < 3; axis++)
	{
		if (d[axis] > -0.00001f && d[axis] < 0.00001f)
		{
			if (s[axis] < lo[axis] || s[axis] > hi[axis]) return false;
			continue;
		}
		float a = (lo[axis] - s[axis]) / d[axis];
		float b = (hi[axis] - s[axis]) / d[axis];
		if (a > b) { float swap = a; a = b; b = swap; }
		if (a > tmin)
		{
			tmin = a;
			hit_axis = int(axis);
			hit_sign = d[axis] > 0.0f ? -1.0f : 1.0f;
		}
		if (b < tmax) tmax = b;
		if (tmin > tmax) return false;
	}
	hit_t = tmin;
	normal = Vec3f(0.0f, 0.0f, 0.0f);
	if (hit_axis == 0) normal.x = hit_sign;
	else if (hit_axis == 1) normal.y = hit_sign;
	else if (hit_axis == 2) normal.z = hit_sign;
	return true;
}

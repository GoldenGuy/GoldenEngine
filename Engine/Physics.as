
// Minimal fixed-step 3D physics: gravity plus axis-aligned box collision.
// It is intentionally small; the game layer owns movement intent and calls
// MoveActor once per server tick.

class PhysicsMoveResult
{
	Vec3f position;
	Vec3f velocity;
	bool grounded = false;
};

class PhysicsWorld
{
	AABB[] boxes;
	Vec3f gravity = Vec3f(0.0f, -25.0f, 0.0f);

	void Clear()
	{
		boxes.clear();
	}

	void AddBox(AABB box)
	{
		boxes.push_back(box);
	}

	// Cheap point test for hitscan/projectile collision against the same
	// static world the character controller uses.
	bool PointBlocked(Vec3f point)
	{
		if (point.y <= 0.0f) return true;
		for (uint i = 0; i < boxes.size(); i++)
		{
			AABB box = boxes[i];
			if (point.x >= box.min.x && point.x <= box.max.x
				&& point.y >= box.min.y && point.y <= box.max.y
				&& point.z >= box.min.z && point.z <= box.max.z)
				return true;
		}
		return false;
	}

	// Integrates velocity and resolves in two phases: vertical first, then
	// horizontal. Resolving the axes separately is what keeps a character
	// standing on one box from being pushed inside a neighbouring box when
	// the two boxes share an edge.
	PhysicsMoveResult MoveActor(Vec3f position, Vec3f velocity, Vec3f half_extents, float dt)
	{
		PhysicsMoveResult result;
		result.position = position;
		result.velocity = velocity;
		result.grounded = false;

		// ---- vertical ------------------------------------------------------
		float start_y = position.y;
		result.position.y = start_y + velocity.y * dt;

		if (result.position.y - half_extents.y < 0.0f)
		{
			result.position.y = half_extents.y;
			if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
			result.grounded = true;
		}

		for (uint i = 0; i < boxes.size(); i++)
		{
			AABB box = boxes[i];
			Vec3f pmin = result.position - half_extents;
			Vec3f pmax = result.position + half_extents;

			float ox = Maths::Min(pmax.x, box.max.x) - Maths::Max(pmin.x, box.min.x);
			if (ox <= 0.0f) continue;
			float oz = Maths::Min(pmax.z, box.max.z) - Maths::Max(pmin.z, box.min.z);
			if (oz <= 0.0f) continue;

			// Only resolve a vertical contact if the actor crossed the box's
			// top or bottom plane this tick. Otherwise a body standing next
			// to a box (and overlapping it only vertically) would be treated
			// as if it had fallen through it.
			float start_bottom = start_y - half_extents.y;
			float start_top = start_y + half_extents.y;
			float end_bottom = result.position.y - half_extents.y;
			float end_top = result.position.y + half_extents.y;

			// Land only when the feet actually cross the top plane this tick;
			// otherwise a body merely above the box would snap down to it as
			// soon as vertical velocity turns negative.
			if (velocity.y <= 0.0f
				&& start_bottom >= box.max.y - 0.001f
				&& end_bottom <= box.max.y + 0.001f)
			{
				result.position.y = box.max.y + half_extents.y;
				if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
				result.grounded = true;
			}
			else if (velocity.y > 0.0f
				&& start_top <= box.min.y + 0.001f
				&& end_top >= box.min.y - 0.001f)
			{
				result.position.y = box.min.y - half_extents.y;
				result.velocity.y = 0.0f;
			}
		}

		// ---- horizontal ----------------------------------------------------
		result.position.x += velocity.x * dt;
		result.position.z += velocity.z * dt;

		for (uint i = 0; i < boxes.size(); i++)
		{
			AABB box = boxes[i];
			Vec3f pmin = result.position - half_extents;
			Vec3f pmax = result.position + half_extents;

			float oy = Maths::Min(pmax.y, box.max.y) - Maths::Max(pmin.y, box.min.y);
			// A body resting exactly on top of a box can produce a tiny
			// floating-point overlap; never treat that as a side collision.
			if (oy <= 0.001f) continue;
			float ox = Maths::Min(pmax.x, box.max.x) - Maths::Max(pmin.x, box.min.x);
			if (ox <= 0.0f) continue;
			float oz = Maths::Min(pmax.z, box.max.z) - Maths::Max(pmin.z, box.min.z);
			if (oz <= 0.0f) continue;

			Vec3f box_center = (box.min + box.max) * 0.5f;
			if (ox <= oz)
			{
				if (result.position.x < box_center.x)
				{
					result.position.x -= ox;
					if (result.velocity.x > 0.0f) result.velocity.x = 0.0f;
				}
				else
				{
					result.position.x += ox;
					if (result.velocity.x < 0.0f) result.velocity.x = 0.0f;
				}
			}
			else
			{
				if (result.position.z < box_center.z)
				{
					result.position.z -= oz;
					if (result.velocity.z > 0.0f) result.velocity.z = 0.0f;
				}
				else
				{
					result.position.z += oz;
					if (result.velocity.z < 0.0f) result.velocity.z = 0.0f;
				}
			}
		}

		return result;
	}
};

PhysicsWorld@ g_physics;

PhysicsWorld@ GetPhysics()
{
	if (g_physics is null) @g_physics = PhysicsWorld();
	return g_physics;
}

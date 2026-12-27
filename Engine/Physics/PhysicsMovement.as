// Character movement stays a swept, kinematic query against the world's
// static layer. It is deterministic and shared by server and client
// prediction; dynamic bodies are not involved unless the caller explicitly
// asks for them in the mask.

bool PhysMoveSweep(PhysicsWorld@ world, Vec3f start, Vec3f delta,
	Vec3f half, u16 mask, float&out hit_t, Vec3f&out hit_normal)
{
	PhysicsSweepResult@ r = world.SweepBox(start, delta, half, mask);
	if (r is null || !r.hit) return false;
	hit_t = r.t;
	hit_normal = r.normal;
	return true;
}

PhysicsMoveResult PhysMoveActor(PhysicsWorld@ world, Vec3f position,
	Vec3f velocity, Vec3f half_extents, float dt,
	u16 layer_mask = PHYS_LAYER_ALL, bool was_grounded = false,
	float ground_snap = PHYS_GROUND_SNAP_DOWN)
{
	PhysicsMoveResult result;
	result.position = position;
	result.velocity = velocity;
	result.grounded = false;
	result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
	Vec3f remaining = velocity * dt;
	float time_left = 1.0f;
	for (int iter = 0; iter < 10; iter++)
	{
		if (remaining.Length() < 0.0000001f) break;
		float hit_t; Vec3f normal;
		if (!PhysMoveSweep(world, result.position, remaining, half_extents,
			layer_mask, hit_t, normal))
		{
			result.position += remaining;
			break;
		}
		if (hit_t < 0.0f) hit_t = 0.0f;
		if (hit_t > 1.0f) hit_t = 1.0f;
		result.position += remaining * hit_t;
		result.position += normal * 0.0005f;
		remaining *= (1.0f - hit_t);
		time_left *= (1.0f - hit_t);
		Vec3f incoming = result.velocity;
		if (normal.y >= PHYS_WALKABLE_SLOPE_COS)
		{
			result.velocity = Vec3f(incoming.x, 0.0f, incoming.z);
			if (!result.grounded || normal.y >= result.ground_normal.y)
				result.ground_normal = normal;
			result.grounded = true;
			if (time_left > 0.000001f)
			{
				float vx = result.velocity.x;
				float vz = result.velocity.z;
				float vy = -(vx * normal.x + vz * normal.z) / Maths::Max(0.001f, normal.y);
				remaining = Vec3f(vx, vy, vz) * (dt * time_left);
			}
			else remaining = Vec3f_ZERO;
		}
		else
		{
			float vn = PhysDot(result.velocity, normal);
			if (vn < 0.0f) result.velocity -= normal * vn;
			remaining -= normal * PhysDot(remaining, normal);
			if (normal.y > 0.0f)
			{
				Vec3f uphill(-normal.x * normal.y, 1.0f - normal.y * normal.y,
					-normal.z * normal.y);
				float uphill_sq = PhysDot(uphill, uphill);
				float vu = PhysDot(result.velocity, uphill);
				if (vu > 0.0f && uphill_sq > 0.000001f)
					result.velocity -= uphill * (vu / uphill_sq);
				float ru = PhysDot(remaining, uphill);
				if (ru > 0.0f && uphill_sq > 0.000001f)
					remaining -= uphill * (ru / uphill_sq);
			}
		}
	}
	if (remaining.Length() < 0.0000001f && !result.grounded
		&& result.velocity.y <= 0.0000001f)
	{
		const float support_probe = 0.0011f;
		float st; Vec3f sn;
		if (PhysMoveSweep(world, result.position + Vec3f(0.0f, support_probe, 0.0f),
			Vec3f(0.0f, -support_probe * 2.0f, 0.0f), half_extents, layer_mask, st, sn)
			&& sn.y >= PHYS_WALKABLE_SLOPE_COS)
		{
			result.grounded = true;
			result.ground_normal = sn;
			result.velocity.y = 0.0f;
		}
	}
	if (result.grounded)
	{
		const float support_probe = 0.0011f;
		float st; Vec3f sn;
		if (!PhysMoveSweep(world, result.position,
			Vec3f(0.0f, -support_probe * 2.0f, 0.0f), half_extents, layer_mask, st, sn)
			|| sn.y < PHYS_WALKABLE_SLOPE_COS)
		{
			result.grounded = false;
			result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
		}
	}
	if (ground_snap > 0.0f && was_grounded && !result.grounded
		&& result.velocity.y <= 0.0f)
	{
		float st; Vec3f sn;
		if (PhysMoveSweep(world, result.position,
			Vec3f(0.0f, -ground_snap, 0.0f), half_extents, layer_mask, st, sn)
			&& sn.y >= PHYS_WALKABLE_SLOPE_COS)
		{
			result.position += Vec3f(0.0f, -ground_snap * st, 0.0f) + sn * 0.0005f;
			result.velocity.y = 0.0f;
			result.grounded = true;
			result.ground_normal = sn;
		}
	}
	return result;
}

PhysicsMoveResult PhysMoveCharacter(PhysicsWorld@ world, Vec3f position,
	Vec3f velocity, Vec3f half_extents, float dt, float step_height,
	u16 layer_mask = PHYS_LAYER_ALL, bool was_grounded = false)
{
	float ground_snap = PHYS_GROUND_SNAP_DOWN;
	if (step_height > ground_snap) ground_snap = step_height;
	PhysicsMoveResult result = PhysMoveActor(world, position, velocity,
		half_extents, dt, layer_mask, was_grounded, ground_snap);
	if (step_height <= 0.0f || !result.grounded) return result;
	float requested = Vec3f(velocity.x * dt, 0.0f, velocity.z * dt).Length();
	if (requested < 0.0001f) return result;
	float moved = Vec3f(result.position.x - position.x, 0.0f,
		result.position.z - position.z).Length();
	if (moved >= requested - 0.00001f) return result;
	Vec3f raised = position + Vec3f(0.0f, step_height, 0.0f);
	if (world.OverlapsWorld(raised, half_extents, layer_mask)) return result;
	PhysicsMoveResult step = PhysMoveActor(world, raised,
		Vec3f(velocity.x, 0.0f, velocity.z), half_extents, dt, layer_mask);
	float ray_start_y = step.position.y - half_extents.y + 0.02f;
	float ray_end_y = step.position.y - half_extents.y - step_height - 0.05f;
	float landing_y = -1000000.0f;
	float probe_x = half_extents.x - 0.02f;
	float probe_z = half_extents.z - 0.02f;
	if (probe_x < 0.0f) probe_x = 0.0f;
	if (probe_z < 0.0f) probe_z = 0.0f;
	Vec3f[] samples = {
		Vec3f(-probe_x, 0.0f, -probe_z), Vec3f(probe_x, 0.0f, -probe_z),
		Vec3f(-probe_x, 0.0f, probe_z), Vec3f(probe_x, 0.0f, probe_z),
		Vec3f(0.0f, 0.0f, 0.0f)
	};
	for (uint s = 0; s < samples.size(); s++)
	{
		float px = step.position.x + samples[s].x;
		float pz = step.position.z + samples[s].z;
		PhysicsHit@ hit = world.Raycast(Vec3f(px, ray_start_y, pz),
			Vec3f(px, ray_end_y, pz), layer_mask);
		if (hit !is null && hit.hit && hit.normal.y >= PHYS_WALKABLE_SLOPE_COS
			&& hit.point.y > landing_y) landing_y = hit.point.y;
	}
	if (landing_y < -100000.0f) return result;
	if (landing_y + half_extents.y < position.y - 0.02f) return result;
	if (landing_y + half_extents.y > raised.y + 0.01f) return result;
	PhysicsMoveResult drop;
	drop.position = Vec3f(step.position.x, landing_y + half_extents.y + 0.001f, step.position.z);
	if (world.OverlapsWorld(drop.position, half_extents, layer_mask)) return result;
	drop.velocity = step.velocity;
	drop.velocity.y = 0.0f;
	drop.grounded = true;
	float step_moved = Vec3f(drop.position.x - position.x, 0.0f,
		drop.position.z - position.z).Length();
	Vec3f requested_dir = Vec3f(velocity.x, 0.0f, velocity.z);
	if (requested_dir.Length() > 0.0001f) requested_dir.Normalize();
	Vec3f moved_dir = Vec3f(result.position.x - position.x, 0.0f, result.position.z - position.z);
	Vec3f step_dir = Vec3f(drop.position.x - position.x, 0.0f, drop.position.z - position.z);
	float moved_along = PhysDot(moved_dir, requested_dir);
	float step_along = PhysDot(step_dir, requested_dir);
	if (step_moved <= moved + 0.0001f && step_along <= moved_along + 0.0001f) return result;
	return drop;
}

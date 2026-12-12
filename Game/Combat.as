
// Demo combat: swept projectile vs player AABBs, damage and kill scoring.
// Server-only; the client observes health/alive/score through replication.

const u16 PLAYER_HIT_DAMAGE = 34;

bool SegmentAABB(Vec3f from, Vec3f to, Vec3f center, Vec3f half_extents,
	float&out hit_t)
{
	Vec3f min = center - half_extents;
	Vec3f max = center + half_extents;
	Vec3f delta = to - from;

	float[] start = { from.x, from.y, from.z };
	float[] move = { delta.x, delta.y, delta.z };
	float[] low = { min.x, min.y, min.z };
	float[] high = { max.x, max.y, max.z };

	float tmin = 0.0f;
	float tmax = 1.0f;
	for (uint axis = 0; axis < 3; axis++)
	{
		float d = move[axis];
		if (d > -0.00001f && d < 0.00001f)
		{
			if (start[axis] < low[axis] || start[axis] > high[axis])
				return false;
			continue;
		}

		float a = (low[axis] - start[axis]) / d;
		float b = (high[axis] - start[axis]) / d;
		if (a > b)
		{
			float swap = a;
			a = b;
			b = swap;
		}
		if (a > tmin) tmin = a;
		if (b < tmax) tmax = b;
		if (tmin > tmax) return false;
	}

	hit_t = tmin;
	return true;
}

void DamagePlayer(EntityManager@ entities, PlayerEntity@ target,
	u16 amount, u16 attacker_netid)
{
	if (target is null || !target.alive.Get()) return;

	bool was_alive = target.alive.Get();
	target.TakeDamage(amount);
	if (was_alive && !target.alive.Get())
	{
		PlayerEntity@ attacker = cast<PlayerEntity>(
			entities.GetPlayerEntity(attacker_netid));
		if (attacker !is null && attacker !is target)
			attacker.kills.Set(attacker.kills.Get() + 1);
	}
}

void ResolveProjectileHits(EntityManager@ entities)
{
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		ProjectileEntity@ projectile = cast<ProjectileEntity>(all[i]);
		if (projectile is null || projectile.dead) continue;

		PlayerEntity@ best_target;
		float best_t = 2.0f;

		for (uint j = 0; j < all.size(); j++)
		{
			PlayerEntity@ target = cast<PlayerEntity>(all[j]);
			if (target is null) continue;
			if (!target.alive.Get()) continue;
			if (target.owner_netid == projectile.owner_netid) continue;

			// Body plus head. Position is the physics capsule centre.
			Vec3f center = target.GetPosition() + Vec3f(0.0f, 0.2f, 0.0f);
			float t = 0.0f;
			if (!SegmentAABB(projectile.prev_position, projectile.GetPosition(),
				center, Vec3f(0.4f, 1.05f, 0.4f), t)) continue;
			if (t >= best_t) continue;
			best_t = t;
			@best_target = target;
		}

		if (best_target is null) continue;

		projectile.dead = true;
		DamagePlayer(entities, best_target, PLAYER_HIT_DAMAGE,
			projectile.owner_netid);
	}
}


// Demo combat: swept projectile vs player AABBs, damage and kill scoring.
// Server-only; the client observes health/alive/score through replication.

const u16 PLAYER_HIT_DAMAGE = 34;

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
		PhysicsBody@ best_push_body;
		float best_t = 2.0f;
		bool hit_world = false;
		if (projectile.world_hit)
		{
			best_t = projectile.world_hit_t;
			hit_world = true;
		}

		for (uint j = 0; j < all.size(); j++)
		{
			PlayerEntity@ target = cast<PlayerEntity>(all[j]);
			if (target is null) continue;
			if (!target.alive.Get()) continue;
			if (target.owner_netid == projectile.owner_netid) continue;

			// The damage volume spans the same full model as the movement hitbox.
			Vec3f center = target.GetPosition()
				+ Vec3f(0.0f, PLAYER_HITBOX_CENTER_OFFSET, 0.0f);
			Vec3f half(0.4f, PLAYER_HITBOX_HALF_HEIGHT, 0.4f);
			float t = 0.0f;
			Vec3f normal;
			if (!RayAABB(projectile.prev_position, projectile.GetPosition(),
				AABB(center - half, center + half), t, normal)) continue;
			if (t >= best_t) continue;
			best_t = t;
			@best_target = target;
			@best_push_body = null;
		}

		for (uint j = 0; j < all.size(); j++)
		{
			Pushable@ pushable = cast<Pushable>(all[j]);
			if (pushable is null) continue;
			PhysicsBody@ target_body = pushable.GetPushBody();
			if (!CanPushPhysicsBody(target_body)) continue;
			float t = 2.0f;
			if (!RaycastPushableBody(target_body, projectile.prev_position,
				projectile.GetPosition(), t)) continue;
			if (t >= best_t) continue;
			best_t = t;
			@best_push_body = target_body;
			@best_target = null;
		}

		if (best_target is null && best_push_body is null)
		{
			if (hit_world) projectile.dead = true;
			continue;
		}

		projectile.dead = true;
		if (best_push_body !is null)
			PushPhysicsBody(best_push_body, projectile.velocity);
		else
			DamagePlayer(entities, best_target, PLAYER_HIT_DAMAGE,
				projectile.owner_netid);
	}
}

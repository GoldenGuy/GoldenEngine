
// Server-simulated projectile. Position is replicated by the normal entity
// snapshots; velocity/lifetime are server-only.

class ProjectileEntity : Entity
{
	Vec3f velocity;
	Vec3f prev_position;
	float lifetime = 3.0f;
	bool world_hit = false;
	float world_hit_t = -1.0f;

	ProjectileEntity()
	{
		// Constant-velocity motion is safe to extrapolate for one or two ticks.
		extrapolate = true;
	}

	void TickServer()
	{
		world_hit = false;
		world_hit_t = -1.0f;
		float dt = 1.0f / float(getTicksASecond());
		lifetime -= dt;
		if (lifetime <= 0.0f)
		{
			dead = true;
			return;
		}

		prev_position = GetPosition();
		Vec3f next = GetPosition() + velocity * dt;
		SetPosition(next);
		PhysicsHit@ hit = GetPhysics().Raycast(prev_position, next,
			PHYS_LAYER_WORLD);
		if (hit !is null && hit.hit)
		{
			world_hit = true;
			world_hit_t = hit.t;
		}
	}

	void Render(float render_tick)
	{
		if (dead) return;
		DrawCube(GetRenderPosition(render_tick),
			Vec3f(0.18f, 0.18f, 0.18f), 0.0f, SColor(0xffff8020));
	}
}

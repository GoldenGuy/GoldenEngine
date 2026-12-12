
// Server-simulated projectile. Position is replicated by the normal entity
// snapshots; velocity/lifetime are server-only.

class ProjectileEntity : Entity
{
	Vec3f velocity;
	float lifetime = 3.0f;

	void TickServer()
	{
		float dt = 1.0f / float(getTicksASecond());
		lifetime -= dt;
		if (lifetime <= 0.0f)
		{
			dead = true;
			return;
		}

		Vec3f next = GetPosition() + velocity * dt;
		SetPosition(next);
		if (GetPhysics().PointBlocked(next))
			dead = true;
	}

	void Render(float render_tick)
	{
		DrawCube(CUBE_PROJECTILE, GetRenderPosition(render_tick),
			Vec3f(0.18f, 0.18f, 0.18f), 0.0f, SColor(0xffff8020));
	}
}

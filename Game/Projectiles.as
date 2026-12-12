
// Demo projectile spawning: one server-only system rather than keeping this
// logic inside DemoGame.

void SpawnProjectile(EntityManager@ entities, PlayerEntity@ player)
{
	float yaw = player.last_input.yaw * Maths::Pi / 180.0f;
	Vec3f direction(Maths::Sin(yaw), 0.0f, Maths::Cos(yaw));
	Vec3f origin = player.GetPosition()
		+ Vec3f(0.0f, 0.6f, 0.0f) + direction * 0.9f;

	ProjectileEntity@ projectile = ProjectileEntity();
	projectile.type = 3;
	projectile.owner_netid = player.owner_netid;
	projectile.velocity = direction * 35.0f;
	projectile.SetPosition(origin);
	projectile.prev_position = origin;
	projectile.SetName("projectile");
	entities.Add(projectile);
}

void TickPlayerFiring(EntityManager@ entities)
{
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		PlayerEntity@ player = cast<PlayerEntity>(all[i]);
		if (player is null || !player.fire_pressed) continue;
		player.fire_pressed = false;
		SpawnProjectile(entities, player);
	}
}

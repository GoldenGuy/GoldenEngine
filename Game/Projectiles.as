
// Demo projectile spawning: one server-only system rather than keeping this
// logic inside DemoGame.

void SpawnProjectile(EntityManager@ entities, PlayerEntity@ player)
{
	Vec3f direction = ViewDirection(player.last_input.yaw,
		player.last_input.pitch);
	Vec3f origin = PlayerEyePosition(player.GetPosition());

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

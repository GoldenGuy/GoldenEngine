// Player-owned pickup integration tests. These use an isolated world and
// entity manager so they exercise the real player and cube classes without
// touching the live match.

class PickupTestRunner
{
	int passed = 0;
	int failed = 0;

	void Check(bool condition, const string&in name)
	{
		if (condition) passed++;
		else
		{
			failed++;
			Print("[GE] pickup-test FAIL: " + name, PrintColor::RED);
		}
	}
};

// Deliberately not a cube: the player only knows that this is Pickupable.
class PickupTestFutureObject : Entity, Pickupable
{
	PhysicsBody@ body;

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.AddBody(position, Vec3f(0.35f, 0.25f, 0.45f),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	}

	PhysicsBody@ GetPickupBody() { return body; }
}

// Has no Pickupable tag and must never become a target just because it has a
// body or happens to sit under the crosshair.
class PickupTestUntaggedObject : Entity
{
	PhysicsBody@ body;

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.AddBody(position, Vec3f(0.5f, 0.5f, 0.5f),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	}
}

void PickupTestAim(PlayerEntity@ player, Vec3f target)
{
	Vec3f eye = PlayerEyePosition(player.GetPosition());
	Vec3f delta = target - eye;
	float horizontal = Maths::Sqrt(delta.x * delta.x + delta.z * delta.z);
	float yaw = horizontal > 0.00001f
		? Maths::ATan2(delta.x, delta.z) * 180.0f / Maths::Pi : 0.0f;
	float pitch = Maths::ATan2(delta.y, horizontal) * 180.0f / Maths::Pi;
	player.SetRotation(Vec3f(pitch, yaw, 0.0f));
}

void PickupTestTap(PlayerEntity@ player, EntityManager@ entities, PhysicsWorld@ world)
{
	player.interact_pressed = true;
	player.TickPickup(entities, world);
}

void RunGamePickupTests()
{
	PickupTestRunner t;

	// --- The original pickupable AABB entity, through the common player path.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 41;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);

		TestCubeEntity cube;
		cube.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f));
		entities.Add(cube);

		PickupTestAim(player, cube.body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is cube && player.carried_pickup is cube,
			"player picks up a TestCube through Pickupable");
		t.Check(!cube.body.IsEnabled() && SelfTestVecClose(cube.body.position,
			Vec3f(0.0f, 3.05f, 1.65f)), "picked cube is held one carry distance ahead");

		// Turning the view must move a held object; a large turn also exercises
		// the release-speed cap rather than teleporting with unbounded speed.
		player.SetRotation(Vec3f(0.0f, 90.0f, 0.0f));
		player.TickPickup(entities, world);
		t.Check(SelfTestVecClose(cube.body.position, Vec3f(1.65f, 3.05f, 0.0f))
			&& SelfTestVecClose(cube.GetPosition(), cube.body.position),
			"held cube follows the player's aim and replicated transform");
		t.Check(SelfTestVecClose(cube.body.velocity, Vec3f(16.97056f, 0.0f, -16.97056f),
			0.02f), "held cube tracks player motion with a capped velocity");

		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is null && player.carried_pickup is null
			&& cube.body.IsEnabled() && !player.interact_pressed,
			"interact releases the held cube and consumes the press edge");
		t.Check(cube.body.velocity.Length() > 10.0f
			&& cube.body.velocity.Length() <= PLAYER_PICKUP_MAX_SPEED + 0.01f,
			"released cube keeps a capped throw velocity");
		Vec3f released = cube.body.position;
		player.TickPickup(entities, world);
		world.Step(1.0f / 30.0f);
		t.Check(!player.IsCarryingEntity(cube)
			&& (cube.body.position - released).Length() > 0.05f,
			"released cube simulates again without being re-picked on the same tick");

		// A second player may not steal a body already carried by the first.
		PickupTestAim(player, cube.body.position);
		player.SetPosition(cube.body.position - Vec3f(0.0f, 1.05f, 1.5f));
		PickupTestAim(player, cube.body.position);
		PickupTestTap(player, entities, world);
		PlayerEntity other;
		other.owner_netid = 42;
		other.SetPosition(cube.body.position - Vec3f(0.0f, 1.05f, 1.5f));
		entities.Add(other);
		PickupTestAim(other, cube.body.position);
		other.interact_pressed = true;
		other.TickPickup(entities, world);
		t.Check(other.carried_entity is null && player.IsCarryingEntity(cube),
			"another player cannot steal a carried physics body");
		player.ReleasePickup(world, false);
		entities.Reset();
	}

	// --- A genuinely different Pickupable type proves the player is generic.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 43;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);

		PickupTestFutureObject future;
		future.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f));
		entities.Add(future);
		PickupTestAim(player, future.body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is future && !future.body.IsEnabled(),
			"player picks up a non-cube Pickupable with its own body");
		player.ReleasePickup(world, false);
		entities.Reset();
	}

	// --- Merely having a physics body does not make something pickupable.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 44;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);
		PickupTestUntaggedObject untagged;
		untagged.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f));
		entities.Add(untagged);
		PickupTestAim(player, untagged.body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is null && untagged.body.IsEnabled(),
			"an entity without Pickupable is ignored even when it has a body");
		entities.Reset();
	}

	// --- Tilted quaternion rigid cube: the reported regression.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 45;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);

		RigidCubeEntity rigid;
		Quaternion tilted = QuatFromAngleAxis(0.7f, Vec3f(0.0f, 0.0f, 1.0f));
		rigid.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f), tilted);
		entities.Add(rigid);
		PhysicsBody@ rigid_body = rigid.GetPickupBody();
		t.Check(rigid_body !is null && rigid_body.IsDynamic(),
			"rigid cube exposes its dynamics through the Pickupable interface");

		PickupTestAim(player, rigid_body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is rigid
			&& player.carried_pickup is rigid,
			"player picks up an oriented rigid cube");
		t.Check(!rigid_body.IsEnabled()
			&& SelfTestVecClose(rigid_body.position, Vec3f(0.0f, 3.05f, 1.65f))
			&& SelfTestVecClose(rigid.GetPosition(), rigid_body.position),
			"picked rigid cube follows the same carry anchor as the AABB cube");

		player.SetRotation(Vec3f(0.0f, 90.0f, 0.0f));
		player.TickPickup(entities, world);
		t.Check(SelfTestVecClose(rigid_body.position, Vec3f(1.65f, 3.05f, 0.0f)),
			"held rigid cube follows aim without relying on cube-specific carry code");
		t.Check(SelfTestVecClose(rigid_body.angular_velocity, Vec3f_ZERO),
			"held rigid cube is kept steady while carried");

		// Near the floor, a downward look must retreat the carry anchor to a
		// non-penetrating point instead of shoving the whole cube into terrain.
		player.SetPosition(Vec3f(5.0f, 1.2f, 5.0f));
		player.SetRotation(Vec3f(89.0f, 0.0f, 0.0f));
		player.TickPickup(entities, world);
		Vec3f tilted_extents = (rigid_body.GetBounds().max
			- rigid_body.GetBounds().min) * 0.5f;
		t.Check(!world.OverlapsWorld(rigid_body.position, tilted_extents,
			PHYS_LAYER_WORLD), "downward carry clears the floor using conservative rotated extents");

		player.interact_pressed = true;
		player.TickPickup(entities, world);
		t.Check(player.carried_entity is null && rigid_body.IsEnabled()
			&& !rigid_body.IsSleeping(),
			"released rigid cube re-enters simulation and wakes");
		entities.Reset();
	}

	// --- World geometry owns the aim ray, so terrain blocks a pick.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		world.AddBox(AABB(Vec3f(-2.0f, 0.0f, 0.9f),
			Vec3f(2.0f, 6.0f, 1.1f)), PHYS_LAYER_WORLD);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 46;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);
		TestCubeEntity cube;
		cube.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.5f));
		entities.Add(cube);
		PickupTestAim(player, cube.body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.carried_entity is null && cube.body.IsEnabled(),
			"a wall between player and pickupable blocks interaction");
		entities.Reset();
	}

	// --- Removing the carried entity must not wake its body as an orphan.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 47;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);

		PickupTestFutureObject future;
		future.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f));
		entities.Add(future);
		PhysicsBody@ body = future.GetPickupBody();
		PickupTestAim(player, body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.IsCarryingEntity(future),
			"removal regression starts with the future object held");

		entities.Remove(future.id);
		player.TickPickup(entities, world);
		t.Check(player.carried_entity is null && player.carried_pickup is null
			&& !body.IsValid(),
			"removing a carried Pickupable destroys its body and clears the owner");
		entities.Reset();
	}

	// --- If moving the player leaves no clear carry pose, drop at the last
	// valid pose rather than returning the player's feet (inside the floor).
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PlayerEntity player;
		player.owner_netid = 48;
		player.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entities.Add(player);
		TestCubeEntity cube;
		cube.BeginInWorld(world, Vec3f(0.0f, 3.05f, 2.0f));
		entities.Add(cube);
		PickupTestAim(player, cube.body.position);
		PickupTestTap(player, entities, world);
		t.Check(player.IsCarryingEntity(cube), "no-clearance regression starts held");

		// Teleport the player inside a solid block while the held cube stays at
		// a clear pose outside it. The carry ray is blocked at every distance.
		world.AddBox(AABB(Vec3f(-2.0f, 0.0f, 7.0f), Vec3f(2.0f, 6.0f, 9.0f)),
			PHYS_LAYER_WORLD);
		player.SetPosition(Vec3f(0.0f, 2.0f, 8.0f));
		Vec3f last_clear = cube.body.position;
		player.TickPickup(entities, world);
		t.Check(player.carried_entity is null && player.carried_pickup is null
			&& cube.body.IsEnabled()
			&& SelfTestVecClose(cube.body.position, last_clear)
			&& !world.OverlapsWorld(cube.body.position, cube.body.half_extents,
				PHYS_LAYER_WORLD)
			&& cube.body.velocity.Length() < 0.001f,
			"no clear carry pose drops the body at its last clear pose");
		entities.Reset();
	}

	if (t.failed == 0)
		Print("[GE] pickup tests " + t.passed + "/" + t.passed + " passed");
	else
		Print("[GE] pickup tests " + t.passed + " passed, " + t.failed + " failed",
			PrintColor::RED);
}

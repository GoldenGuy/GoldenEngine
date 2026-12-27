// Game-level push integration tests. They exercise projectile hit resolution
// and the shared Pushable contract in isolated worlds, without touching the
// live match.

class PushTestRunner
{
	int passed = 0;
	int failed = 0;

	void Check(bool condition, const string&in name)
	{
		if (condition) passed++;
		else
		{
			failed++;
			Print("[GE] push-test FAIL: " + name, PrintColor::RED);
		}
	}
};

// A non-cube entity that opts into pushing without joining the pickup system.
class PushTestFutureObject : Entity, Pushable
{
	PhysicsBody@ body;

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position, float mass)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.AddBody(position, Vec3f(0.35f, 0.35f, 0.35f),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		if (body is null) return;
		body.SetMass(mass);
	}

	PhysicsBody@ GetPushBody() { return body; }
}

// A multi-collider body must use all of its attached geometry, not just the
// box extents at the body origin.
class PushTestCompoundObject : Entity, Pushable
{
	PhysicsBody@ body;

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.CreateBody(position,
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_DYNAMIC);
		if (body is null) return;
		u16 mask = PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR;
		PhysicsCollider@ primary = physics.AddBoxToBody(body,
			Vec3f(0.25f, 0.25f, 0.25f), -1.0f, -1.0f, PHYS_LAYER_ACTOR, mask);
		int offset_shape = physics.AddBoxShape(Vec3f(0.25f, 0.25f, 0.25f));
		if (primary is null || offset_shape < 0) return;
		physics.AttachShape(body, offset_shape, Vec3f(1.0f, 1.0f, 0.0f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), -1.0f, -1.0f,
			PHYS_LAYER_ACTOR, mask);
		body.SetMass(2.0f);
	}

	PhysicsBody@ GetPushBody() { return body; }
}

// Pickupable must not imply pushable: the two capabilities are separate tags.
class PushTestPickupOnlyObject : Entity, Pickupable
{
	PhysicsBody@ body;

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.AddBody(position, Vec3f(0.5f, 0.5f, 0.5f),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	}

	PhysicsBody@ GetPickupBody() { return body; }
}

// Merely owning a dynamic body is not enough to become a projectile target.
class PushTestUntaggedObject : Entity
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

ProjectileEntity@ PushTestShoot(EntityManager@ entities, Vec3f target,
	Vec3f velocity)
{
	ProjectileEntity@ projectile = ProjectileEntity();
	Vec3f unit = velocity * (1.0f / velocity.Length());
	projectile.velocity = velocity;
	projectile.prev_position = target - unit * 2.0f;
	// End far enough past the aim point to reach objects behind it too.
	projectile.SetPosition(target + unit * 4.0f);
	entities.Add(projectile);
	ResolveProjectileHits(entities);
	return projectile;
}

void RunGamePushTests()
{
	PushTestRunner t;

	// --- The original AABB cube goes through the generic projectile path.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		TestCubeEntity cube;
		cube.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		entities.Add(cube);
		cube.body.grounded = true;

		t.Check(cube.GetPushBody() is cube.body,
			"TestCube exposes its body through Pushable");
		ProjectileEntity@ shot = PushTestShoot(entities, cube.body.position,
			Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(shot.dead && SelfTestVecClose(cube.body.velocity,
			Vec3f(4.0f, 0.0f, 0.0f)) && !cube.body.IsGrounded(),
			"a bullet pushes the old cube along its shot direction");

		Vec3f before = cube.body.velocity;
		t.Check(!PushPhysicsBody(cube.body, Vec3f_ZERO)
			&& SelfTestVecClose(cube.body.velocity, before),
			"a zero-length push direction is ignored");
		t.Check(!PushPhysicsBody(cube.body, Vec3f(1.0e31f, 0.0f, 0.0f))
			&& SelfTestVecClose(cube.body.velocity, before),
			"a non-finite push direction is ignored");
		entities.Reset();
	}

	// --- Oriented rigid cubes receive the same shared push response.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		RigidCubeEntity rigid;
		Quaternion tilted = QuatFromAngleAxis(0.6f,
			Vec3f(0.0f, 0.0f, 1.0f));
		rigid.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f), tilted);
		entities.Add(rigid);
		rigid.body.grounded = true;

		t.Check(rigid.GetPushBody() is rigid.body,
			"RigidCube exposes its body through Pushable");
		ProjectileEntity@ shot = PushTestShoot(entities, rigid.body.position,
			Vec3f(30.0f, 40.0f, 0.0f));
		t.Check(shot.dead && SelfTestVecClose(rigid.body.velocity,
			Vec3f(2.4f, 3.2f, 0.0f), 0.002f)
			&& !rigid.body.IsGrounded()
			&& SelfTestVecClose(rigid.body.angular_velocity, Vec3f_ZERO),
			"a bullet pushes an oriented rigid cube with a normalized impulse");
		entities.Reset();
	}
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		RigidCubeEntity corner;
		Quaternion diamond = QuatFromAngleAxis(0.785398163f,
			Vec3f(0.0f, 0.0f, 1.0f));
		corner.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f), diamond);
		entities.Add(corner);

		// This segment lies in a world-AABB corner but outside the local box.
		ProjectileEntity@ miss = ProjectileEntity();
		Vec3f direction = Vec3f(1.0f, 1.0f, 0.0f);
		miss.velocity = direction * (20.0f / direction.Length());
		miss.prev_position = corner.body.position + Vec3f(0.55f, 0.55f, 0.0f);
		miss.SetPosition(corner.body.position + Vec3f(0.72f, 0.72f, 0.0f));
		entities.Add(miss);
		ResolveProjectileHits(entities);
		t.Check(!miss.dead && SelfTestVecClose(corner.body.velocity,
			Vec3f_ZERO) && SelfTestVecClose(corner.body.angular_velocity,
			Vec3f_ZERO),
			"oriented rigid cubes reject shots through empty world-AABB corners");
		entities.Reset();
	}

	// --- Compound bodies are ray-tested against every attached collider.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PushTestCompoundObject compound;
		compound.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		entities.Add(compound);
		Vec3f lobe = compound.body.position + Vec3f(1.0f, 1.0f, 0.0f);
		PhysicsHit@ hit = world.RaycastBody(compound.body,
			lobe + Vec3f(-1.5f, 0.0f, 0.0f),
			lobe + Vec3f(1.5f, 0.0f, 0.0f));
		t.Check(hit !is null && hit.hit
				&& hit.body_id == compound.body.GetId() && hit.t < 1.0f,
			"the one-body raycast includes an offset compound box");
		ProjectileEntity@ shot = PushTestShoot(entities, lobe,
			Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(shot.dead && SelfTestVecClose(compound.body.velocity,
			Vec3f(2.0f, 0.0f, 0.0f)),
			"a bullet pushes a compound Pushable through its offset collider");
		entities.Reset();
	}

	// --- Any other entity can opt in by implementing Pushable.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PushTestFutureObject future;
		future.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f), 2.0f);
		entities.Add(future);

		Pushable@ tag = cast<Pushable>(future);
		t.Check(tag is future && tag.GetPushBody() is future.body,
			"a non-cube entity can opt into pushing through its interface");
		ProjectileEntity@ shot = PushTestShoot(entities, future.body.position,
			Vec3f(0.0f, 0.0f, 30.0f));
		t.Check(shot.dead && SelfTestVecClose(future.body.velocity,
			Vec3f(0.0f, 0.0f, 2.0f)),
			"a non-cube Pushable receives an impulse scaled by its mass");
		entities.Reset();
	}
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PushTestFutureObject inertialess;
		inertialess.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f), 0.0f);
		entities.Add(inertialess);
		ProjectileEntity@ shot = PushTestShoot(entities,
			inertialess.body.position, Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(inertialess.body.IsDynamic() && inertialess.body.mass == 0.0f
			&& !shot.dead && SelfTestVecClose(inertialess.body.velocity,
			Vec3f_ZERO),
			"a zero-mass dynamic body is not a pushable target");
		t.Check(!PushPhysicsBody(inertialess.body, Vec3f(20.0f, 0.0f, 0.0f)),
			"the shared push rejects a massless dynamic body");
		entities.Reset();
	}

	// --- Merely having a body or being Pickupable is not an opt-in to pushes.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PushTestPickupOnlyObject pickup_only;
		pickup_only.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		entities.Add(pickup_only);
		ProjectileEntity@ shot = PushTestShoot(entities,
			pickup_only.body.position, Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(!shot.dead && SelfTestVecClose(pickup_only.body.velocity,
			Vec3f_ZERO), "a Pickupable without Pushable is ignored by bullets");
		entities.Reset();
	}
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		PushTestUntaggedObject untagged;
		untagged.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		entities.Add(untagged);
		ProjectileEntity@ shot = PushTestShoot(entities,
			untagged.body.position, Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(!shot.dead && SelfTestVecClose(untagged.body.velocity,
			Vec3f_ZERO), "a physics object without Pushable is ignored by bullets");
		entities.Reset();
	}

	// --- Eligibility is dynamic and enabled, and sleeping bodies wake.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		TestCubeEntity disabled;
		disabled.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		disabled.body.SetSimulationEnabled(false);
		entities.Add(disabled);
		ProjectileEntity@ shot = PushTestShoot(entities,
			disabled.body.position, Vec3f(20.0f, 0.0f, 0.0f));
		t.Check(!shot.dead && SelfTestVecClose(disabled.body.velocity,
			Vec3f_ZERO), "a disabled Pushable is ignored by bullets");
		t.Check(!PushPhysicsBody(disabled.body, Vec3f(20.0f, 0.0f, 0.0f)),
			"the shared push rejects a disabled body");
		entities.Reset();
	}
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PushTestFutureObject fixed_object;
		fixed_object.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f), 1.0f);
		fixed_object.body.dynamic = false;
		t.Check(!PushPhysicsBody(fixed_object.body, Vec3f(20.0f, 0.0f, 0.0f))
			&& SelfTestVecClose(fixed_object.body.velocity, Vec3f_ZERO),
			"the shared push rejects a static Pushable");
	}
	{
		PhysicsWorld world;
		EntityManager entities;
		entities.Reset();
		TestCubeEntity resting;
		resting.BeginInWorld(world, Vec3f(0.0f, 0.5f, 0.0f));
		for (int i = 0; i < 240 && !resting.body.IsSleeping(); i++)
			world.Step(1.0f / 60.0f);
		t.Check(resting.body.IsSleeping(),
			"push-wake fixture reaches the sleeping state");
		t.Check(PushPhysicsBody(resting.body, Vec3f(20.0f, 0.0f, 0.0f))
			&& resting.body.IsAwake()
			&& SelfTestVecClose(resting.body.velocity,
				Vec3f(4.0f, 0.0f, 0.0f)),
			"pushing a sleeping Pushable wakes and accelerates it");
		entities.Reset();
	}

	// --- Candidate selection is by swept distance across object types.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		RigidCubeEntity far_rigid;
		far_rigid.BeginInWorld(world, Vec3f(2.0f, 1.0f, 0.0f),
			QuatFromAngleAxis(0.4f, Vec3f(0.0f, 0.0f, 1.0f)));
		entities.Add(far_rigid);
		TestCubeEntity near_cube;
		near_cube.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f));
		entities.Add(near_cube);

		ProjectileEntity@ shot = PushTestShoot(entities, Vec3f(0.0f, 1.0f, 0.0f),
			Vec3f(30.0f, 0.0f, 0.0f));
		t.Check(shot.dead && SelfTestVecClose(near_cube.body.velocity,
			Vec3f(4.0f, 0.0f, 0.0f))
			&& SelfTestVecClose(far_rigid.body.velocity, Vec3f_ZERO),
			"only the nearest Pushable of any type is pushed");
		entities.Reset();
	}

	// --- World geometry is resolved before a pushable behind it is reached.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		EntityManager entities;
		entities.Reset();
		world.AddBox(AABB(Vec3f(-0.75f, 0.4f, -1.0f),
			Vec3f(-0.65f, 1.6f, 1.0f)), PHYS_LAYER_WORLD);
		RigidCubeEntity shielded;
		shielded.BeginInWorld(world, Vec3f(0.0f, 1.0f, 0.0f),
			QuatFromAngleAxis(0.6f, Vec3f(0.0f, 0.0f, 1.0f)));
		entities.Add(shielded);
		ProjectileEntity@ shot = ProjectileEntity();
		shot.velocity = Vec3f(20.0f, 0.0f, 0.0f);
		shot.prev_position = Vec3f(-2.0f, 1.0f, 0.0f);
		shot.SetPosition(Vec3f(2.0f, 1.0f, 0.0f));
		entities.Add(shot);
		PhysicsHit@ world_hit = world.Raycast(shot.prev_position,
			shot.GetPosition(), PHYS_LAYER_WORLD);
		if (world_hit !is null && world_hit.hit)
		{
			shot.world_hit = true;
			shot.world_hit_t = world_hit.t;
		}
		ResolveProjectileHits(entities);
		t.Check(shot.dead && shot.world_hit
			&& SelfTestVecClose(shielded.body.velocity, Vec3f_ZERO),
			"world geometry absorbs a projectile before it can push a body behind it");
		entities.Reset();
	}

	if (t.failed == 0)
		Print("[GE] push tests " + t.passed + "/" + t.passed + " passed");
	else
		Print("[GE] push tests " + t.passed + " passed, " + t.failed + " failed",
			PrintColor::RED);
}

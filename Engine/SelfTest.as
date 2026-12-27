// Deterministic regression suite for the planned physics core. It runs during
// module startup on both ends, so it only uses public physics APIs and avoids
// renderer or network state.

class SelfTestRunner
{
	int passed = 0;
	int failed = 0;
	void Check(bool condition, const string&in name)
	{
		if (condition) passed++;
		else
		{
			failed++;
			Print("[GE] self-test FAIL: " + name, PrintColor::RED);
		}
	}
};

bool SelfTestVecClose(Vec3f a, Vec3f b, float tolerance = 0.001f)
{
	return (a - b).Length() <= tolerance;
}

float SelfTestAbs(float v) { return v < 0.0f ? -v : v; }

void SelfTestStep(PhysicsWorld@ world, float dt, int count)
{
	for (int i = 0; i < count; i++) world.Step(dt);
}

void RunPhysicsCoreSelfTests(SelfTestRunner@ t)
{
	// Values and canonical network orientation.
	Quaternion qn = PhysQuatNormalized(Quaternion(0.0f, 0.0f, 0.0f, -2.0f));
	t.Check(qn.w > 0.0f && SelfTestAbs(qn.w - 1.0f) < 0.00001f, "quaternion normalizes to canonical hemisphere");
	Quaternion qa = Quaternion(0.0f, 0.0f, 0.6f, 0.8f);
	Quaternion qnet = RigidQuatFromNet(Vec3f(qa.x, qa.y, qa.z));
	t.Check(SelfTestAbs(qnet.w - 0.8f) < 0.0001f && PhysValidQuaternion(qnet), "network quaternion reconstructs positive w");
	Quaternion qlerp = RigidQuatLerp(Quaternion(0.0f, 0.0f, 0.0f, 1.0f),
		Quaternion(0.0f, 0.0f, 0.0f, -1.0f), 0.5f);
	t.Check(qlerp.w > 0.99f, "quaternion interpolation takes the shortest hemisphere");

	// Static geometry, layer masks and deterministic raycasts.
	{
		PhysicsWorld world;
		int wall = world.AddBox(AABB(Vec3f(2.0f, 0.0f, -2.0f), Vec3f(3.0f, 4.0f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsHit@ hit = world.Raycast(Vec3f_ZERO, Vec3f(6.0f, 0.0f, 0.0f), PHYS_LAYER_WORLD);
		t.Check(hit.hit && SelfTestAbs(hit.t - 1.0f / 3.0f) < 0.0001f
			&& SelfTestVecClose(hit.normal, Vec3f(-1.0f, 0.0f, 0.0f)), "ray hits an authored box at the expected face");
		PhysicsHit@ masked = world.Raycast(Vec3f_ZERO, Vec3f(6.0f, 0.0f, 0.0f), PHYS_LAYER_ACTOR);
		t.Check(!masked.hit, "ray layer mask excludes world colliders");
		PhysicsHit@ floor_hit = world.Raycast(Vec3f(0.0f, 2.0f, 0.0f), Vec3f(0.0f, -2.0f, 0.0f), PHYS_LAYER_WORLD);
		t.Check(floor_hit.hit && SelfTestAbs(floor_hit.point.y) < 0.0001f, "implicit ground plane closes the world below y=0");
		PhysicsCollider@ wall_col = world.FindCollider(wall);
		t.Check(wall_col !is null && hit.collider_id == wall && hit.body_id == wall_col.GetBodyId()
			&& hit.body_id > 0 && floor_hit.collider_id > 0 && floor_hit.body_id > 0
			&& floor_hit.shape_kind == PHYS_SHAPE_PLANE,
			"ray hits expose stable collider and body identities including the floor");
		t.Check(world.OverlapsWorld(Vec3f(2.2f, 1.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_WORLD),
			"world overlap detects a box penetrating static geometry");
		t.Check(!world.OverlapsWorld(Vec3f(0.0f, 1.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_WORLD),
			"world overlap ignores bodies outside the mask");
		world.RemoveColliderById(wall);
		t.Check(!world.Raycast(Vec3f_ZERO, Vec3f(6.0f, 0.0f, 0.0f), PHYS_LAYER_WORLD).hit,
			"removed collider immediately leaves the broadphase");
	}

	// Swept queries use the same static representation and report entry t.
	{
		PhysicsWorld world;
		world.AddBox(AABB(Vec3f(2.5f, -1.0f, -1.0f), Vec3f(3.5f, 1.0f, 1.0f)), PHYS_LAYER_WORLD);
		PhysicsSweepResult@ sweep = world.SweepBox(Vec3f(0.0f, 0.5f, 0.0f), Vec3f(5.0f, 0.0f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_WORLD);
		t.Check(sweep.hit && SelfTestAbs(sweep.t - 0.4f) < 0.0001f
			&& SelfTestVecClose(sweep.normal, Vec3f(-1.0f, 0.0f, 0.0f)), "swept box stops at a vertical wall");
		PhysicsSweepResult@ floor_sweep = world.SweepBox(Vec3f(10.0f, 2.0f, 0.0f), Vec3f(0.0f, -4.0f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_WORLD);
		t.Check(floor_sweep.hit && SelfTestAbs(floor_sweep.t - 0.375f) < 0.0001f
			&& SelfTestVecClose(floor_sweep.normal, Vec3f(0.0f, 1.0f, 0.0f))
			&& floor_sweep.collider_id > 0, "swept box uses the authored implicit floor collider");
	}

	// Legacy dynamic AABB falls, comes to rest, sleeps and hard-disables.
	{
		PhysicsWorld world;
		PhysicsBody@ box = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		t.Check(box !is null && box.IsDynamic() && box.IsEnabled(), "AddBody creates an enabled dynamic body");
		SelfTestStep(world, 1.0f / 60.0f, 240);
		t.Check(SelfTestAbs(box.position.y - 0.5f) < 0.02f && box.IsGrounded(),
			"dynamic AABB falls and rests on the implicit plane");
		t.Check(box.IsSleeping(), "resting AABB enters sleep");
		box.AddLinearVelocity(Vec3f(0.0f, 4.0f, 0.0f));
		t.Check(!box.IsSleeping(), "velocity change wakes a sleeping body");
		box.SetSimulationEnabled(false);
		Vec3f held = box.position;
		SelfTestStep(world, 1.0f / 60.0f, 60);
		t.Check(box.position == held && !box.IsEnabled(), "disabled body is excluded from integration");
		box.SetSimulationEnabled(true);
		box.SetLinearVelocity(Vec3f_ZERO);
		t.Check(box.IsAwake(), "re-enabling wakes the body without moving it");
	}

	// Legacy body drag distinguishes air from sliding and uses the previous
	// contact state rather than aliasing both values to rigid damping.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsBody@ glider = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		glider.air_drag = 0.25f;
		glider.sliding_drag = 4.0f;
		t.Check(SelfTestAbs(glider.air_drag - 0.25f) < 0.00001f
			&& SelfTestAbs(glider.sliding_drag - 4.0f) < 0.00001f,
			"air and sliding drag are independent properties");
		glider.SetLinearVelocity(Vec3f(10.0f, 0.0f, 0.0f));
		glider.SetGrounded(false);
		world.Step(1.0f / 60.0f);
		float air_x = glider.velocity.x;
		glider.position = Vec3f(0.0f, 3.0f, 0.0f);
		glider.SetLinearVelocity(Vec3f(10.0f, 0.0f, 0.0f));
		glider.SetGrounded(true);
		world.Step(1.0f / 60.0f);
		t.Check(SelfTestAbs(air_x - 10.0f / (1.0f + 0.25f / 60.0f)) < 0.0001f
			&& SelfTestAbs(glider.velocity.x - 10.0f / (1.0f + 4.0f / 60.0f)) < 0.0001f,
			"air drag and grounded sliding drag apply the legacy response");
	}

	// A carried body can be moved while disabled. Re-enabling must publish its
	// current bounds/proxy in the same tick, before the next physics step.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsBody@ carried = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		carried.SetSimulationEnabled(false);
		carried.position = Vec3f(20.0f, 3.0f, 0.0f);
		carried.SetSimulationEnabled(true);
		AABB moved = carried.GetBounds();
		t.Check(SelfTestVecClose(moved.min, Vec3f(19.5f, 2.5f, -0.5f), 0.0001f)
			&& SelfTestVecClose(moved.max, Vec3f(20.5f, 3.5f, 0.5f), 0.0001f)
			&& world.QueryAABB(AABB(Vec3f(19.0f, 2.0f, -1.0f), Vec3f(21.0f, 4.0f, 1.0f))).size() == 1
			&& world.QueryAABB(AABB(Vec3f(-1.0f, 2.0f, -1.0f), Vec3f(1.0f, 4.0f, 1.0f))).size() == 0,
			"re-enabling a moved carried body refreshes its bounds and broadphase entry");
	}

	// Real level planes are rounded; a few millimetres of residual must not
	// discard an otherwise valid convex hull.
	{
		PhysicsWorld world;
		Vec3f[] vertices = {
			Vec3f(-1.0f, -1.0f, -1.0f), Vec3f(1.0f, -1.0f, -1.0f),
			Vec3f(1.0f, 1.0f, -1.0f), Vec3f(-1.0f, 1.0f, -1.0f),
			Vec3f(-1.0f, -1.0f, 1.0f), Vec3f(1.0f, -1.0f, 1.0f),
			Vec3f(1.0f, 1.0f, 1.0f), Vec3f(-1.0f, 1.0f, 1.0f)
		};
		float[] offsets = { 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f };
		Vec3f[] normals = {
			Vec3f(-1.004f, 0.0f, 0.0f), Vec3f(1.004f, 0.0f, 0.0f),
			Vec3f(0.0f, -1.004f, 0.0f), Vec3f(0.0f, 1.004f, 0.0f),
			Vec3f(0.0f, 0.0f, -1.004f), Vec3f(0.0f, 0.0f, 1.004f)
		};
		int hull_id = world.AddHull(vertices, normals, offsets, PHYS_LAYER_WORLD);
		t.Check(hull_id > 0 && world.OverlapsWorld(Vec3f_ZERO, Vec3f(0.1f, 0.1f, 0.1f), PHYS_LAYER_WORLD),
			"rounded authored plane data builds a solid hull instead of silently dropping it");
	}

	// Rigid boxes use full orientation, inertia, and the same sleep lifecycle.
	{
		PhysicsWorld world;
		PhysicsRigidBody@ cube = world.AddRigidBody(Vec3f(0.0f, 2.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f));
		t.Check(cube !is null && cube.IsDynamic(), "AddRigidBody creates a dynamic oriented body");
		SelfTestStep(world, 1.0f / 60.0f, 360);
		t.Check(SelfTestAbs(cube.position.y - 0.5f) < 0.04f
			&& SelfTestAbs(cube.orientation.w) > 0.999f,
			"rigid cube lands flat without tipping");
		t.Check(cube.IsSleeping(), "resting rigid cube enters sleep");
		t.Check(SelfTestVecClose(cube.GetBounds().min, Vec3f(-0.5f, 0.0f, -0.5f), 0.06f)
			&& SelfTestVecClose(cube.GetBounds().max, Vec3f(0.5f, 1.0f, 0.5f), 0.06f),
			"rigid body bounds are derived from its orientation");
		cube.SetSimulationEnabled(false);
		Vec3f held = cube.position;
		SelfTestStep(world, 1.0f / 60.0f, 30);
		t.Check(cube.position == held, "disabled rigid body remains fixed in place");
		cube.SetSimulationEnabled(true);
		t.Check(cube.IsAwake(), "enabling a carried rigid body wakes it");
	}

	// An off-centre impulse rotates the body and is conserved as velocity.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsRigidBody@ cube = world.AddRigidBody(Vec3f_ZERO,
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 2.0f);
		cube.ApplyImpulse(Vec3f(0.0f, 0.0f, 2.0f), Vec3f(0.5f, 0.0f, 0.0f));
		SelfTestStep(world, 1.0f / 120.0f, 10);
		t.Check(cube.velocity.z > 0.3f && cube.angular_velocity.y < -0.2f,
			"off-centre impulse changes both linear and angular velocity");
		Quaternion q = cube.orientation;
		t.Check(PhysValidQuaternion(q) && SelfTestAbs(q.w) > 0.5f, "integrated orientation stays normalized");
		Vec3f[] corners = RigidBodyCorners(cube);
		t.Check(corners.size() == 8, "rigid body exposes eight world-space corners");
	}

	// Stale facade handles must never revive or alias a recycled slot.
	{
		PhysicsWorld world;
		PhysicsBody@ old = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		world.DestroyBody(old);
		t.Check(!old.IsValid(), "destroyed body handle becomes invalid");
		PhysicsBody@ fresh = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		old.SetSimulationEnabled(false);
		old.SetPosition(Vec3f(8.0f, 8.0f, 8.0f));
		t.Check(fresh.IsValid() && fresh.IsEnabled() && fresh.position.x == 0.0f,
			"stale handle cannot affect a recycled body slot");
	}

	// Public identities survive slot reuse and agree across queries and handles.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsRigidBody@ first = world.AddRigidBody(Vec3f(0.0f, 1.0f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		int first_body_id = first.GetId();
		PhysicsCollider@ first_col = world.GetCollider(1);
		int first_col_id = first_col.GetId();
		t.Check(first_body_id > 0 && first_col_id > 0 && first_col.GetBodyId() == first_body_id,
			"body and collider expose distinct positive logical identities");
		t.Check(world.DestroyBody(first) && !first.IsValid() && !first_col.IsValid() && first_col.GetBodyId() < 0,
			"destroyed facade handles reject identity queries");
		PhysicsRigidBody@ second = world.AddRigidBody(Vec3f(0.0f, 1.0f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		PhysicsCollider@ second_col = world.GetCollider(1);
		PhysicsHit@ id_hit = world.Raycast(Vec3f(-3.0f, 1.0f, 0.0f), Vec3f(3.0f, 1.0f, 0.0f), PHYS_LAYER_ACTOR);
		t.Check(second.GetId() != first_body_id && second_col.GetId() != first_col_id
			&& second_col.GetBodyId() == second.GetId() && id_hit.hit
			&& id_hit.collider_id == second_col.GetId() && id_hit.body_id == second.GetId(),
			"logical identities are not recycled and ray hits agree with facades");
	}

	// Mass distribution: a solid cube of mass m and side d has I = m*d*d/6
	// about a principal axis. The old approximation understated that by 4x.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsRigidBody@ heavy = world.AddRigidBody(Vec3f_ZERO, Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 2.0f);
		heavy.ApplyImpulse(Vec3f(0.0f, 0.0f, 2.0f), Vec3f(0.5f, 0.0f, 0.0f));
		t.Check(SelfTestAbs(heavy.angular_velocity.y + 3.0f) < 0.01f,
			"solid-box rotational inertia uses the exact principal value");
		world.DestroyBody(heavy);
		PhysicsRigidBody@ light = world.AddRigidBody(Vec3f_ZERO, Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		t.Check(light.GetId() > heavy.GetId(), "body ids keep increasing after slot reuse");
	}

	// Material response: friction removes tangential speed, restitution returns
	// energy on a fast impact but not on gentle resting contact.
	{
		PhysicsWorld world;
		PhysicsBody@ slider = world.AddBody(Vec3f(0.0f, 0.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f));
		slider.SetLinearVelocity(Vec3f(4.0f, 0.0f, 0.0f));
		SelfTestStep(world, 1.0f / 60.0f, 30);
		t.Check(slider.velocity.x < 2.5f && slider.position.x > 0.0f && slider.IsGrounded(),
			"Coulomb friction slows a grounded sliding box");

		PhysicsWorld bounce_world;
		PhysicsRigidBody@ ball = bounce_world.AddRigidBody(Vec3f(0.0f, 2.0f, 0.0f),
			Vec3f(0.25f, 0.25f, 0.25f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		ball.SetRotationLocked(true);
		PhysicsCollider@ ball_col = bounce_world.GetCollider(1);
		ball_col.friction = 0.0f;
		ball_col.restitution = 1.0f;
		float max_up = 0.0f;
		for (int i = 0; i < 150; i++)
		{
			bounce_world.Step(1.0f / 60.0f);
			if (i > 2 && ball.velocity.y > max_up) max_up = ball.velocity.y;
		}
		t.Check(max_up > 2.5f, "restitution creates a rebound on impact");
	}

	// Rotated contact, thin-wall stopping and stacked islands.
	{
		PhysicsWorld rotate_world;
		PhysicsRigidBody@ diamond = rotate_world.AddRigidBody(Vec3f(0.0f, 0.8f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.3826834f, 0.9238795f), 1.0f);
		SelfTestStep(rotate_world, 1.0f / 60.0f, 180);
		AABB diamond_bounds = diamond.GetBounds();
		t.Check(diamond_bounds.min.y > -0.04f && diamond.position.y > 0.3f
			&& PhysValidQuaternion(diamond.orientation), "rotated contact resolves without sinking through the floor");

		PhysicsWorld bullet_world;
		bullet_world.SetGravity(Vec3f_ZERO);
		bullet_world.AddBox(AABB(Vec3f(-0.05f, 0.0f, -2.0f), Vec3f(0.05f, 2.0f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsRigidBody@ bullet = bullet_world.AddRigidBody(Vec3f(-4.0f, 1.0f, 0.0f),
			Vec3f(0.1f, 0.1f, 0.1f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		bullet.SetBullet(true);
		bullet.SetLinearVelocity(Vec3f(100.0f, 0.0f, 0.0f));
		SelfTestStep(bullet_world, 1.0f / 60.0f, 180);
		t.Check(bullet.position.x < -0.1f,
			"bullet substeps prevent a fast small box crossing a thin wall");

		PhysicsWorld stack_world;
		PhysicsRigidBody@ lower = stack_world.AddRigidBody(Vec3f(0.0f, 0.25f, 0.0f),
			Vec3f(0.6f, 0.25f, 0.6f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		PhysicsRigidBody@ middle = stack_world.AddRigidBody(Vec3f(0.0f, 0.75f, 0.0f),
			Vec3f(0.6f, 0.25f, 0.6f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		PhysicsRigidBody@ top = stack_world.AddRigidBody(Vec3f(0.0f, 1.25f, 0.0f),
			Vec3f(0.6f, 0.25f, 0.6f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
	SelfTestStep(stack_world, 1.0f / 60.0f, 360);
		t.Check(SelfTestAbs(lower.position.y - 0.25f) < 0.06f
			&& SelfTestAbs(middle.position.y - 0.75f) < 0.08f
			&& SelfTestAbs(top.position.y - 1.25f) < 0.10f,
			"three-box stack settles at the expected heights");
		t.Check(lower.IsSleeping() && middle.IsSleeping() && top.IsSleeping(),
			"resting contact island sleeps together");
		if (lower.IsSleeping())
		{
			lower.AddLinearVelocity(Vec3f(0.0f, 1.5f, 0.0f));
			stack_world.Step(1.0f / 60.0f);
			t.Check(lower.IsAwake() && middle.IsAwake() && top.IsAwake(),
				"waking one member propagates through the contact island");
		}
		else t.Check(false, "waking one member propagates through the contact island");

		// A slightly staggered stack used to rock forever because corner
		// impulses pulled the upper bodies up. Check both convergence and that
		// the warm solver does not push a resting stack above its drop pose.
		PhysicsWorld staggered_world;
		PhysicsRigidBody@ staggered_low = staggered_world.AddRigidBody(Vec3f(-0.03f, 0.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		PhysicsRigidBody@ staggered_mid = staggered_world.AddRigidBody(Vec3f(0.05f, 1.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.03f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		PhysicsRigidBody@ staggered_top = staggered_world.AddRigidBody(Vec3f(-0.04f, 2.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, -0.04f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
	for (int si = 0; si < 180; si++) staggered_world.Step(1.0f / 60.0f);
		t.Check(staggered_low.IsSleeping() && staggered_mid.IsSleeping() && staggered_top.IsSleeping(),
			"staggered rigid stack settles into sleep without rocking forever");
		t.Check(staggered_top.position.y < 2.505f
			&& staggered_top.position.y - staggered_mid.position.y > 0.98f
			&& staggered_mid.position.y - staggered_low.position.y > 0.98f,
			"staggered rigid stack stays compressed without warm-start rising");

		// Removing a sleeping support must wake its dependants before the old
		// contacts disappear, otherwise the upper body remains floating.
		PhysicsWorld support_world;
		PhysicsRigidBody@ support = support_world.AddRigidBody(Vec3f(0.0f, 0.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		PhysicsRigidBody@ supported = support_world.AddRigidBody(Vec3f(0.0f, 1.5f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, PHYS_LAYER_ACTOR, PHYS_LAYER_ALL);
		SelfTestStep(support_world, 1.0f / 60.0f, 120);
		if (supported.IsSleeping())
		{
			support.SetSimulationEnabled(false);
			t.Check(supported.IsAwake(), "removing a sleeping support wakes the resting body above it");
			SelfTestStep(support_world, 1.0f / 60.0f, 30);
			t.Check(supported.position.y < 1.3f && SelfTestAbs(support.position.y - 0.5f) < 0.03f,
				"unsupported waking body falls while the disabled support stays fixed");
		}
		else
		{
			t.Check(false, "removing a sleeping support wakes the resting body above it");
			t.Check(false, "unsupported waking body falls while the disabled support stays fixed");
		}
	}

	// Tilted impacts used to trade rotational energy back and forth forever.
	// Cover both shipped tick rates and both floor contact paths: the implicit
	// plane and ordinary box colliders such as stair treads.
	{
		float[] tilts = { 18.0f, 29.0f, 40.0f, 51.0f, 62.0f, 73.0f };
		for (int rate = 0; rate < 2; rate++)
		{
			float dt = rate == 0 ? 1.0f / 30.0f : 1.0f / 60.0f;
			int steps = rate == 0 ? 360 : 720;
			for (uint i = 0; i < tilts.size(); i++)
			{
				PhysicsWorld world;
				float radians = tilts[i] * 3.14159265f / 180.0f;
				PhysicsRigidBody@ box = world.AddRigidBody(Vec3f(0.0f, 2.5f, 0.0f),
					Vec3f(0.5f, 0.5f, 0.5f), QuatFromAngleAxis(radians, Vec3f(0.0f, 0.0f, 1.0f)), 1.0f);
				box.SetBullet(true);
				SelfTestStep(world, dt, steps);
				AABB bounds = box.GetBounds();
				t.Check(box.IsSleeping() && SelfTestAbs(bounds.min.y) < 0.015f
					&& SelfTestAbs(box.position.y - 0.5f) < 0.03f
					&& box.velocity.Length() < 0.001f && box.angular_velocity.Length() < 0.001f
					&& PhysValidQuaternion(box.orientation),
					"tilted rigid box settles supported on the plane at " + int(tilts[i]) + " degrees/" + (rate == 0 ? 30 : 60) + " Hz");
			}
		}

		float[] box_tilts = { 18.0f, 51.0f, 73.0f };
		for (uint i = 0; i < box_tilts.size(); i++)
		{
			PhysicsWorld world;
			world.AddBox(AABB(Vec3f(-2.0f, 0.0f, -2.0f), Vec3f(2.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
			float radians = box_tilts[i] * 3.14159265f / 180.0f;
			PhysicsRigidBody@ box = world.AddRigidBody(Vec3f(0.0f, 3.0f, 0.0f),
				Vec3f(0.5f, 0.5f, 0.5f), QuatFromAngleAxis(radians, Vec3f(0.0f, 0.0f, 1.0f)), 1.0f);
			box.SetBullet(true);
			SelfTestStep(world, 1.0f / 30.0f, 360);
			AABB bounds = box.GetBounds();
			t.Check(box.IsSleeping() && SelfTestAbs(bounds.min.y - 1.0f) < 0.015f
				&& SelfTestAbs(box.position.y - 1.5f) < 0.03f
				&& box.velocity.Length() < 0.001f && box.angular_velocity.Length() < 0.001f,
				"tilted rigid box settles on a static box tread at " + int(box_tilts[i]) + " degrees");
		}

		// A tilted cube that lands partly over a box edge has only a corner or
		// short edge in contact. It must stop rocking soon after landing rather
		// than continuing to bounce on a growing, shrinking contact manifold.
		for (int rate = 0; rate < 2; rate++)
		{
			float dt = rate == 0 ? 1.0f / 30.0f : 1.0f / 60.0f;
			PhysicsWorld world;
			world.AddBox(AABB(Vec3f(-2.0f, 0.0f, -2.0f), Vec3f(2.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
			PhysicsRigidBody@ box = world.AddRigidBody(Vec3f(1.82f, 3.2f, 0.0f),
				Vec3f(0.5f, 0.5f, 0.5f), QuatFromAngleAxis(0.55f, Vec3f(0.0f, 0.0f, 1.0f)), 1.0f);
			box.SetBullet(true);
			int quiet = -1;
			int slept = -1;
			for (int i = 0; i < 180; i++)
			{
				world.Step(dt);
				bool calm = box.velocity.Length() < 0.03f && box.angular_velocity.Length() < 0.12f;
				if (quiet < 0)
				{
					if (calm) quiet = i;
				}
				else if (!calm) quiet = -1; // Only count a calm period that stays calm.
				if (slept < 0 && box.IsSleeping()) slept = i;
			}
			int quiet_budget = rate == 0 ? 45 : 95;
			int sleep_budget = rate == 0 ? 70 : 135;
			t.Check(quiet >= 0 && quiet <= quiet_budget && slept >= 0 && slept <= sleep_budget,
				"tilted edge landing settles without persistent micro-rocking at "
					+ (rate == 0 ? 30 : 60) + " Hz");
		}
		{
			Vec3f closest_a;
			Vec3f closest_b;
			PhysClosestPointsOnSegments(Vec3f(-2.0f, 0.0f, 0.0f), Vec3f(2.0f, 0.0f, 0.0f),
				Vec3f(0.0f, -2.0f, 2.0f), Vec3f(0.0f, 2.0f, 2.0f), closest_a, closest_b);
			t.Check(SelfTestVecClose(closest_a, Vec3f(0.0f, 0.0f, 0.0f), 0.0001f)
				&& SelfTestVecClose(closest_b, Vec3f(0.0f, 0.0f, 2.0f), 0.0001f),
				"closest points on skew edges are used instead of arbitrary support corners");
			PhysClosestPointsOnSegments(Vec3f(0.0f, 0.0f, 0.0f), Vec3f(2.0f, 0.0f, 0.0f),
				Vec3f(-1.0f, 1.0f, 0.0f), Vec3f(1.0f, 1.0f, 0.0f), closest_a, closest_b);
			bool parallel_overlap = SelfTestVecClose(closest_a, Vec3f(0.5f, 0.0f, 0.0f), 0.0001f)
				&& SelfTestVecClose(closest_b, Vec3f(0.5f, 1.0f, 0.0f), 0.0001f);
			PhysClosestPointsOnSegments(Vec3f(0.0f, 0.0f, 0.0f), Vec3f(4.0f, 0.0f, 0.0f),
				Vec3f(3.0f, 1.0f, 0.0f), Vec3f(-1.0f, 1.0f, 0.0f), closest_a, closest_b);
			bool parallel_reversed = SelfTestVecClose(closest_a, Vec3f(1.5f, 0.0f, 0.0f), 0.0001f)
				&& SelfTestVecClose(closest_b, Vec3f(1.5f, 1.0f, 0.0f), 0.0001f);
			PhysClosestPointsOnSegments(Vec3f(0.0f, 0.0f, 0.0f), Vec3f(1.0f, 0.0f, 0.0f),
				Vec3f(2.0f, 1.0f, 0.0f), Vec3f(3.0f, 1.0f, 0.0f), closest_a, closest_b);
			bool parallel_disjoint = SelfTestVecClose(closest_a, Vec3f(1.0f, 0.0f, 0.0f), 0.0001f)
				&& SelfTestVecClose(closest_b, Vec3f(2.0f, 1.0f, 0.0f), 0.0001f);
			t.Check(parallel_overlap && parallel_reversed && parallel_disjoint,
				"parallel edge closest points cover overlap, reversed direction and gaps");
		}
		{
			// Four box edges share the same cross-product axis. The pair that
			// first generated that axis is not necessarily the pair carrying
			// the load; the contact must use A's highest support edge and B's
			// lowest one across the final oriented edge axis.
			PhysicsBoxShape edge_a_shape;
			PhysicsBoxShape edge_b_shape;
			edge_a_shape.Build(Vec3f(0.5f, 0.5f, 0.5f));
			edge_b_shape.Build(Vec3f(0.5f, 0.5f, 0.5f));
			PhysicsManifold edge_hit;
			bool hit = PhysCollideConvex(edge_a_shape, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f),
				edge_b_shape, Vec3f(0.0f, 0.70710678f, 0.70710678f),
				QuatFromAngleAxis(0.78539816f, Vec3f(0.70710678f, 0.70710678f, 0.0f)),
				0.02f, edge_hit);
			t.Check(hit && edge_hit.points.size() == 1 && edge_hit.feature_ids[0] < 0
				&& SelfTestVecClose(edge_hit.normal, Vec3f(0.0f, 0.816497f, 0.577350f), 0.001f)
				&& SelfTestVecClose(edge_hit.points[0], Vec3f(0.44281f, 0.38215f, 0.41667f), 0.005f),
				"edge-edge contact uses the support-edge closest points");
		}

		// A long fall builds much more speed than a normal spawn drop. Keep the
		// bullet path (adaptive substeps only near impact) and make sure the
		// small stable overlap left by position recovery cannot prevent sleep.
		PhysicsWorld drop_world;
		PhysicsRigidBody@ dropped = drop_world.AddRigidBody(Vec3f(0.0f, 100.0f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), QuatFromAngleAxis(0.31415927f, Vec3f(0.0f, 0.0f, 1.0f)), 1.0f);
		dropped.SetBullet(true);
		SelfTestStep(drop_world, 1.0f / 30.0f, 360);
		AABB dropped_bounds = dropped.GetBounds();
		t.Check(dropped.IsSleeping() && dropped_bounds.min.y > -0.015f
			&& dropped_bounds.min.y < 0.02f && dropped.position.y > 0.4f
			&& dropped.position.y < 0.75f,
			"high-drop rigid bullet lands, recovers and falls asleep");

		// A speculative point may stop a body that would cross the floor this
		// step, but it must not behave like contact while the gap is closing.
		PhysicsWorld gap_world;
		gap_world.SetGravity(Vec3f_ZERO);
		PhysicsRigidBody@ gap_box = gap_world.AddRigidBody(Vec3f(0.0f, 0.51f, 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f), Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		gap_box.SetLinearVelocity(Vec3f(0.0f, -0.1f, 0.0f));
		gap_world.Step(1.0f / 60.0f);
		t.Check(gap_box.velocity.y < -0.099f && gap_box.position.y < 0.51f,
			"speculative contact does not impulse a separated body before impact");

		// An interval wholly inside another has a larger minimum translation
		// than their intersection width. The old SAT formula reported the width.
		PhysicsBoxShape large_shape;
		large_shape.Build(Vec3f(2.0f, 2.0f, 2.0f));
		PhysicsBoxShape small_shape;
		small_shape.Build(Vec3f(0.25f, 0.25f, 0.25f));
		PhysicsManifold containment;
		bool contained = PhysCollideConvex(large_shape, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f),
			small_shape, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 0.02f, containment);
		t.Check(contained && containment.penetration > 2.0f,
			"SAT containment reports minimum translation instead of intersection width");
	}

	// Filtering, moved broadphase proxies, disabling and deterministic replay.
	{
		PhysicsWorld world;
		world.SetGravity(Vec3f_ZERO);
		PhysicsRigidBody@ mover = world.AddRigidBody(Vec3f_ZERO, Vec3f(0.25f, 0.25f, 0.25f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		PhysicsCollider@ mover_col = world.GetCollider(1);
		t.Check(world.QueryAABB(AABB(Vec3f(-0.3f, -0.3f, -0.3f), Vec3f(0.3f, 0.3f, 0.3f))).size() == 1,
			"broadphase query finds a collider at its initial location");
		mover.position = Vec3f(20.0f, 0.0f, 0.0f);
		t.Check(world.QueryAABB(AABB(Vec3f(-0.3f, -0.3f, -0.3f), Vec3f(0.3f, 0.3f, 0.3f))).size() == 0
			&& world.QueryAABB(AABB(Vec3f(19.6f, -0.3f, -0.3f), Vec3f(20.4f, 0.3f, 0.3f))).size() == 1,
			"moving a body updates its broadphase proxy immediately");
		mover_col.layer = PHYS_LAYER_ACTOR;
		mover_col.mask = PHYS_LAYER_ACTOR;
		t.Check(world.QueryAABB(AABB(Vec3f(19.6f, -0.3f, -0.3f), Vec3f(20.4f, 0.3f, 0.3f)), PHYS_LAYER_ACTOR).size() == 1
			&& world.QueryAABB(AABB(Vec3f(19.6f, -0.3f, -0.3f), Vec3f(20.4f, 0.3f, 0.3f)), PHYS_LAYER_WORLD).size() == 0,
			"broadphase queries respect collider layer filters");

		PhysicsWorld gate_world;
		int gate_id = gate_world.AddBox(AABB(Vec3f(2.0f, 0.0f, -1.0f), Vec3f(3.0f, 2.0f, 1.0f)), PHYS_LAYER_WORLD);
		PhysicsCollider@ gate = gate_world.FindCollider(gate_id);
		gate.SetEnabled(false);
		PhysicsHit@ blocked_ray = gate_world.Raycast(Vec3f(0.0f, 1.0f, 0.0f), Vec3f(5.0f, 1.0f, 0.0f), PHYS_LAYER_WORLD);
		PhysicsSweepResult@ blocked_sweep = gate_world.SweepBox(Vec3f(0.0f, 1.0f, 0.0f), Vec3f(5.0f, 0.0f, 0.0f),
			Vec3f(0.2f, 0.2f, 0.2f), PHYS_LAYER_WORLD);
		t.Check(!blocked_ray.hit && !blocked_sweep.hit, "disabled collider is excluded from ray and sweep queries");
		gate.SetEnabled(true);
		t.Check(gate_world.Raycast(Vec3f(0.0f, 1.0f, 0.0f), Vec3f(5.0f, 1.0f, 0.0f), PHYS_LAYER_WORLD).hit,
			"re-enabled collider returns to queries");

		PhysicsWorld one; PhysicsWorld two;
		one.AddRigidBody(Vec3f(0.4f, 2.5f, -0.2f), Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.1f, 0.2f, 0.0f, 0.97f), 1.0f);
		two.AddRigidBody(Vec3f(0.4f, 2.5f, -0.2f), Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.1f, 0.2f, 0.0f, 0.97f), 1.0f);
		SelfTestStep(one, 1.0f / 60.0f, 120);
		SelfTestStep(two, 1.0f / 60.0f, 120);
		PhysicsBody@ body_one = one.GetBody(1);
		PhysicsBody@ body_two = two.GetBody(1);
		t.Check(SelfTestVecClose(body_one.position, body_two.position, 0.00001f)
			&& SelfTestVecClose(body_one.velocity, body_two.velocity, 0.00001f),
			"identical worlds produce identical rigid-body trajectories");
	}

	// Kinematic movement against the same collider representation: landing,
	// airborne blocking, support probing, stair stepping and ledge transitions.
	{
		Vec3f half = Vec3f(0.25f, 0.3f, 0.25f);
		Vec3f walk_velocity = Vec3f(2.0f, 0.0f, 0.0f);
		float dt = 1.0f / 30.0f;

		PhysicsWorld land_world;
		PhysicsMoveResult landed = land_world.MoveActor(Vec3f(0.0f, 0.43f, 0.0f),
			Vec3f(0.0f, -4.0f, 0.0f), half, dt, PHYS_LAYER_WORLD);
		t.Check(landed.grounded && landed.position.y > 0.3f && landed.position.y < 0.34f
			&& SelfTestAbs(landed.velocity.y) < 0.0001f,
			"actor sweep lands on the implicit ground and reports support");

		PhysicsWorld wall_world;
		wall_world.AddBox(AABB(Vec3f(1.0f, -1.0f, -1.0f), Vec3f(2.0f, 2.0f, 1.0f)), PHYS_LAYER_WORLD);
		PhysicsMoveResult wall = wall_world.MoveActor(Vec3f(0.6f, 0.5f, 0.0f),
			Vec3f(20.0f, 0.0f, 0.0f), half, dt, PHYS_LAYER_WORLD);
		t.Check(wall.position.x > 0.7f && wall.position.x < 0.76f
			&& SelfTestAbs(wall.velocity.x) < 0.0001f && !wall.grounded,
			"actor sweep stops at a wall and removes blocked velocity");

		PhysicsWorld ceiling_world;
		ceiling_world.AddBox(AABB(Vec3f(-2.0f, 1.0f, -2.0f), Vec3f(2.0f, 1.2f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsMoveResult bonk = ceiling_world.MoveActor(Vec3f(0.0f, 0.3005f, 0.0f),
			Vec3f(0.0f, 6.0f, 0.0f), half, 0.1f, PHYS_LAYER_WORLD);
		t.Check(bonk.position.y < 0.71f && bonk.velocity.y <= 0.0001f && !bonk.grounded,
			"head contact cancels upward movement instead of grounding or tunnelling");

		PhysicsWorld support_world;
		support_world.AddBox(AABB(Vec3f(-2.0f, 0.0f, -2.0f), Vec3f(2.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsMoveResult resting = support_world.MoveActor(Vec3f(0.0f, 1.3005f, 0.0f),
			Vec3f_ZERO, half, dt, PHYS_LAYER_WORLD, true);
		t.Check(resting.grounded && SelfTestAbs(resting.position.y - 1.3005f) < 0.001f
			&& SelfTestVecClose(resting.ground_normal, Vec3f(0.0f, 1.0f, 0.0f), 0.001f),
			"support probe keeps a resting actor grounded with zero velocity");

		PhysicsWorld step_world;
		step_world.AddBox(AABB(Vec3f(0.5f, 0.0f, -2.0f), Vec3f(2.0f, 0.3f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsMoveResult stepped = step_world.MoveCharacter(Vec3f(0.0f, 0.3005f, 0.0f),
			Vec3f(10.0f, 0.0f, 0.0f), half, dt, 0.45f, PHYS_LAYER_WORLD, true);
		t.Check(stepped.grounded && stepped.position.y > 0.59f && stepped.position.x > 0.04f
			&& stepped.position.z > -0.001f && stepped.position.z < 0.001f,
			"character controller steps up onto a low box and stays supported");

		PhysicsWorld ledge_world;
		ledge_world.AddBox(AABB(Vec3f(-3.0f, 0.0f, -2.0f), Vec3f(0.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
		ledge_world.AddBox(AABB(Vec3f(0.0f, 0.0f, -2.0f), Vec3f(4.0f, 0.7f, 2.0f)), PHYS_LAYER_WORLD);
		PhysicsMoveResult snapped = ledge_world.MoveActor(Vec3f(0.26f, 1.3005f, 0.0f),
			Vec3f(2.0f, -0.1f, 0.0f), half, dt, PHYS_LAYER_WORLD, true);
		t.Check(snapped.grounded && snapped.position.y > 0.99f && snapped.position.y < 1.01f,
			"grounded movement snaps down to a lower ledge within the snap distance");

		PhysicsWorld drop_world;
		drop_world.AddBox(AABB(Vec3f(-3.0f, 0.0f, -2.0f), Vec3f(0.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
		Vec3f drop_pos(0.12f, 1.3005f, 0.0f);
		Vec3f drop_vel = Vec3f(3.0f, 0.0f, 0.0f);
		bool drop_grounded = true;
		bool lost_support = false;
		for (int i = 0; i < 8; i++)
		{
			drop_vel.y -= 20.0f * dt;
			PhysicsMoveResult r = drop_world.MoveActor(drop_pos, drop_vel, half, dt,
				PHYS_LAYER_WORLD, drop_grounded);
			drop_pos = r.position;
			drop_vel = r.velocity;
			drop_grounded = r.grounded;
			if (!drop_grounded) lost_support = true;
		}
		t.Check(lost_support && !drop_grounded && drop_pos.y < 1.22f,
			"walking past a drop larger than the snap distance clears grounded state");

		PhysicsWorld seam_world;
		seam_world.AddBox(AABB(Vec3f(-3.0f, 0.0f, -2.0f), Vec3f(0.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
		seam_world.AddBox(AABB(Vec3f(0.0f, 0.0f, -2.0f), Vec3f(3.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
		Vec3f seam_pos(-0.26f, 1.3005f, 0.0f);
		Vec3f seam_vel = walk_velocity;
		bool seam_grounded = true;
		bool seam_stayed = true;
		for (int i = 0; i < 10; i++)
		{
			seam_vel.y -= 20.0f * dt;
			PhysicsMoveResult r = seam_world.MoveActor(seam_pos, seam_vel, half, dt,
				PHYS_LAYER_WORLD, seam_grounded);
			seam_pos = r.position;
			r.velocity.y = seam_vel.y;
			seam_vel = r.velocity;
			seam_grounded = r.grounded;
			if (!seam_grounded) seam_stayed = false;
		}
		t.Check(seam_stayed && seam_grounded && seam_pos.x > 0.2f && seam_pos.y > 1.28f,
			"walking across a shared box seam keeps continuous ground support");
	}
}

void RunEngineSelfTests(bool include_slow)
{
	SelfTestRunner t;
	RunPhysicsCoreSelfTests(t);
	Print("[GE] self-test " + t.passed + "/" + (t.passed + t.failed) + " passed",
		t.failed == 0 ? PrintColor::GRN : PrintColor::RED);
}


// Small deterministic regression checks for engine-owned primitives. They run
// once on server startup and print a single summary line; failures are printed
// individually so a broken physics or protocol change is visible in the log.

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

void RunEngineSelfTests()
{
	SelfTestRunner t;
	PhysicsWorld world;

	AABB wall = AABB(Vec3f(-1.0f, 0.0f, 9.0f), Vec3f(1.0f, 2.0f, 11.0f));
	world.AddBox(wall, PHYS_LAYER_WORLD);
	world.AddBox(AABB(Vec3f(-1.0f, 0.0f, 5.0f), Vec3f(1.0f, 2.0f, 7.0f)),
		PHYS_LAYER_TRIGGER);

	t.Check(world.PointBlocked(Vec3f(0.0f, -0.1f, 0.0f)), "ground blocks point");
	t.Check(!world.PointBlocked(Vec3f(0.0f, 4.0f, 0.0f)), "sky is free");

	PhysicsHit@ wall_hit = world.Raycast(Vec3f(0.0f, 1.0f, 0.0f),
		Vec3f(0.0f, 1.0f, 20.0f), PHYS_LAYER_WORLD);
	t.Check(wall_hit !is null && wall_hit.box_id == 1
		&& wall_hit.t > 0.44f && wall_hit.t < 0.46f, "world ray hits wall");

	PhysicsHit@ trigger_hit = world.Raycast(Vec3f(0.0f, 1.0f, 0.0f),
		Vec3f(0.0f, 1.0f, 20.0f), PHYS_LAYER_TRIGGER);
	t.Check(trigger_hit !is null && trigger_hit.box_id == 2
		&& trigger_hit.t > 0.24f && trigger_hit.t < 0.26f, "trigger layer ray");

	int[] overlap = world.QueryAABB(wall, PHYS_LAYER_WORLD);
	t.Check(overlap.size() == 1 && overlap[0] == 1, "query finds wall");

	int overlap_id = 0;
	t.Check(world.OverlapAABB(AABB(Vec3f(-0.2f, 0.2f, 9.2f),
		Vec3f(0.2f, 1.0f, 9.8f)), overlap_id, PHYS_LAYER_WORLD)
		&& overlap_id == 1, "overlap finds wall");

	PhysicsMoveResult landed = world.MoveActor(Vec3f(0.0f, 0.85f, 0.0f),
		Vec3f(0.0f, -1.0f, 0.0f), Vec3f(0.35f, 0.85f, 0.35f),
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(landed.grounded && landed.position.y > 0.84f
		&& landed.position.y < 0.86f, "actor lands on ground");

	PhysicsMoveResult through = world.MoveActor(Vec3f(0.0f, 0.9f, 0.0f),
		Vec3f(0.0f, 0.0f, 6.0f), Vec3f(0.35f, 0.85f, 0.35f),
		1.0f, PHYS_LAYER_WORLD);
	t.Check(through.position.z > 5.5f, "trigger does not block world actor");

	Vec3f blocked_pos(0.0f, 1.5f, 8.0f);
	Vec3f blocked_vel(0.0f, 0.0f, 6.0f);
	for (int i = 0; i < 30; i++)
	{
		PhysicsMoveResult step = world.MoveActor(blocked_pos, blocked_vel,
			Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, PHYS_LAYER_WORLD);
		blocked_pos = step.position;
		blocked_vel = step.velocity;
	}
	t.Check(blocked_pos.z > 8.6f && blocked_pos.z < 8.7f
		&& blocked_vel.z == 0.0f, "actor stops at wall");

	PhysicsBody@ body = world.AddBody(Vec3f(0.0f, 3.0f, 0.0f),
		Vec3f(0.5f, 0.5f, 0.5f));
	for (int i = 0; i < 120; i++)
		world.Step(1.0f / 30.0f);
	t.Check(body.grounded && body.position.y > 0.45f
		&& body.position.y < 0.55f, "dynamic body settles");

	InputState input;
	input.yaw = 33.5f;
	input.pitch = -12.25f;
	input.Set(InputBit::forward, true);
	input.Set(InputBit::fire1, true);
	CBitStream stream;
	input.Write(stream);
	stream.ResetBitIndex();
	InputState decoded;
	t.Check(decoded.Read(stream)
		&& decoded.yaw > 33.4f && decoded.yaw < 33.6f
		&& decoded.pitch < -12.2f && decoded.pitch > -12.3f
		&& decoded.Has(InputBit::forward)
		&& decoded.Has(InputBit::fire1)
		&& !decoded.Has(InputBit::back), "input state round-trip");

	Print("[GE] self-test " + t.passed + "/" + (t.passed + t.failed)
		+ " passed", t.failed == 0 ? PrintColor::GRN : PrintColor::RED);
}

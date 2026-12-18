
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

	// Convex hull collision and stair stepping.
	PhysicsWorld hull_world;
	Vec3f[] hull_verts = {
		Vec3f(-1, 0, 9), Vec3f(1, 0, 9), Vec3f(-1, 2, 9), Vec3f(1, 2, 9),
		Vec3f(-1, 0, 11), Vec3f(1, 0, 11), Vec3f(-1, 2, 11), Vec3f(1, 2, 11)
	};
	Vec3f[] hull_normals = {
		Vec3f(1, 0, 0), Vec3f(-1, 0, 0), Vec3f(0, 1, 0),
		Vec3f(0, -1, 0), Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] hull_offsets = { 1, 1, 2, 0, 11, -9 };
	int hull_id = hull_world.AddHull(hull_verts, hull_normals, hull_offsets,
		PHYS_LAYER_WORLD);
	t.Check(hull_world.HullCount() == 1, "hull registered");
	t.Check(hull_world.PointBlocked(Vec3f(0, 1, 10)), "hull blocks point");
	PhysicsHit@ hull_hit = hull_world.Raycast(Vec3f(0, 1, 0),
		Vec3f(0, 1, 20), PHYS_LAYER_WORLD);
	t.Check(hull_hit !is null && hull_hit.box_id == hull_id
		&& hull_hit.t > 0.44f && hull_hit.t < 0.46f, "ray hits hull");

	PhysicsMoveResult hull_land = hull_world.MoveActor(Vec3f(0, 2.85f, 10),
		Vec3f(0, -1, 0), Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(hull_land.grounded && hull_land.position.y > 2.84f
		&& hull_land.position.y < 2.86f, "actor lands on hull");

	PhysicsWorld step_world;
	Vec3f[] step_verts = {
		Vec3f(0.5f, -0.5f, -1), Vec3f(2, -0.5f, -1),
		Vec3f(0.5f, 0.2f, -1), Vec3f(2, 0.2f, -1),
		Vec3f(0.5f, -0.5f, 1), Vec3f(2, -0.5f, 1),
		Vec3f(0.5f, 0.2f, 1), Vec3f(2, 0.2f, 1)
	};
	float[] step_offsets = { 2, -0.5f, 0.2f, 0.5f, 1, 1 };
	step_world.AddHull(step_verts, hull_normals, step_offsets,
		PHYS_LAYER_WORLD);
	PhysicsMoveResult stepped = step_world.MoveCharacter(
		Vec3f(0.1f, 0.85f, 0), Vec3f(6, -0.1f, 0),
		Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, 0.45f,
		PHYS_LAYER_WORLD);
	t.Check(stepped.grounded && stepped.position.y > 1.0f
		&& stepped.position.x > 0.25f, "character steps onto low hull");
	PhysicsMoveResult diagonal = step_world.MoveCharacter(
		Vec3f(0.1f, 0.85f, -1.0f), Vec3f(6, -0.1f, 6),
		Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, 0.45f,
		PHYS_LAYER_WORLD);
	t.Check(diagonal.grounded && diagonal.position.y > 1.0f,
		"character steps up while moving diagonally");

	// Crossing from a hull onto an equal-height AABB must not snag on the seam.
	// The hull support keeps the actor a fraction above the surface, so the
	// step-up check must accept a landing that is essentially level.
	step_world.AddBox(AABB(Vec3f(-2.0f, -0.5f, -1.0f),
		Vec3f(0.5f, 0.2f, 1.0f)), PHYS_LAYER_WORLD);
	// A wall touching the actor's side must not count as an overlap while the
	// step probe is raised. The actor hugs this wall for the whole crossing.
	step_world.AddBox(AABB(Vec3f(-2.0f, 0.2f, 0.35f),
		Vec3f(2.0f, 2.5f, 0.65f)), PHYS_LAYER_WORLD);
	Vec3f seam_pos(1.2f, 1.05f, 0.0f);
	Vec3f seam_vel(-6.0f, 0.0f, 0.0f);
	for (int i = 0; i < 12; i++)
	{
		seam_vel.x = -6.0f;
		seam_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = step_world.MoveCharacter(seam_pos, seam_vel,
			Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, 0.45f,
			PHYS_LAYER_WORLD);
		seam_pos = r.position;
		seam_vel = r.velocity;
	}
	t.Check(seam_pos.x < 0.0f, "character crosses hull-to-box seam");

	// The same crossing at a very low speed: the blocked fraction of a tick is
	// only a fraction of a millimetre, so step checks must not use centimetre
	// tolerances or they will skip the step entirely.
	Vec3f slow_pos(0.85f, 1.05f, 0.0f);
	Vec3f slow_vel(-0.2f, 0.0f, 0.0f);
	for (int i = 0; i < 60; i++)
	{
		slow_vel.x = -0.2f;
		slow_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = step_world.MoveCharacter(slow_pos, slow_vel,
			Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, 0.45f,
			PHYS_LAYER_WORLD);
		slow_pos = r.position;
		slow_vel = r.velocity;
	}
	t.Check(slow_pos.x < 0.65f, "character crosses hull-to-box seam at low speed");

	PhysicsWorld ramp_world;
	Vec3f[] ramp_verts = {
		Vec3f(0, 0, -1), Vec3f(0, 0, 1), Vec3f(2, 0, -1),
		Vec3f(2, 0, 1), Vec3f(2, 1, -1), Vec3f(2, 1, 1)
	};
	Vec3f[] ramp_normals = {
		Vec3f(0, -1, 0), Vec3f(-0.4472f, 0.8944f, 0),
		Vec3f(-1, 0, 0), Vec3f(1, 0, 0),
		Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] ramp_offsets = { 0, 0, 0, 2, 1, 1 };
	ramp_world.AddHull(ramp_verts, ramp_normals, ramp_offsets, PHYS_LAYER_WORLD);
	t.Check(ramp_world.PointBlocked(Vec3f(1, 0.3f, 0)),
		"slope hull blocks inside point");
	t.Check(!ramp_world.PointBlocked(Vec3f(1, 0.6f, 0)),
		"slope hull leaves above space free");
	PhysicsHit@ ramp_hit = ramp_world.Raycast(Vec3f(1, 1, 0),
		Vec3f(1, -1, 0), PHYS_LAYER_WORLD);
	t.Check(ramp_hit !is null && ramp_hit.hit
		&& ramp_hit.point.y > 0.49f && ramp_hit.point.y < 0.51f,
		"ray hits slope hull");
	PhysicsMoveResult ramp_land = ramp_world.MoveActor(Vec3f(1.0f, 1.5f, 0.0f),
		Vec3f(0.0f, -5.0f, 0.0f), Vec3f(0.35f, 0.85f, 0.35f), 0.1f,
		PHYS_LAYER_WORLD);
	t.Check(ramp_land.grounded && ramp_land.position.y > 1.0f,
		"actor lands on slope hull");
	Vec3f rest_pos = ramp_land.position;
	Vec3f rest_vel;
	for (int i = 0; i < 30; i++)
	{
		rest_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = ramp_world.MoveActor(rest_pos, rest_vel,
			Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
			PHYS_LAYER_WORLD);
		rest_pos = r.position;
		rest_vel = r.velocity;
	}
	t.Check(Maths::Abs(rest_pos.x - ramp_land.position.x) < 0.02f,
		"walkable slope does not slide");

	PhysicsWorld steep_world;
	Vec3f[] steep_verts = {
		Vec3f(0, 0, -1), Vec3f(0, 0, 1), Vec3f(1, 0, -1),
		Vec3f(1, 0, 1), Vec3f(1, 1, -1), Vec3f(1, 1, 1)
	};
	Vec3f[] steep_normals = {
		Vec3f(0, -1, 0), Vec3f(-0.7071f, 0.7071f, 0),
		Vec3f(-1, 0, 0), Vec3f(1, 0, 0),
		Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] steep_offsets = { 0, 0, 0, 1, 1, 1 };
	steep_world.AddHull(steep_verts, steep_normals, steep_offsets,
		PHYS_LAYER_WORLD);
	Vec3f steep_pos(0.5f, 1.6f, 0.0f);
	Vec3f steep_vel;
	for (int i = 0; i < 20; i++)
	{
		steep_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = steep_world.MoveActor(steep_pos, steep_vel,
			Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
			PHYS_LAYER_WORLD);
		steep_pos = r.position;
		steep_vel = r.velocity;
	}
	t.Check(steep_pos.x < 0.45f, "steep slope still slides");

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

	// Displaced terrain: a thin indexed triangle mesh. Space beneath it is
	// open, so overlap and actor movement must use the surface rather than
	// treating every column as filled solid ground down to Y=0.
	PhysicsWorld terrain_world;
	Vec3f[] flat_verts = {
		Vec3f(-4, 2, -4), Vec3f(4, 2, -4),
		Vec3f(-4, 2, 4), Vec3f(4, 2, 4)
	};
	uint16[] flat_indices = { 0, 2, 1, 1, 2, 3 };
	int terrain_id = terrain_world.AddTerrain(flat_verts, flat_indices,
		PHYS_LAYER_WORLD);
	t.Check(terrain_id > 0 && terrain_world.TerrainCount() == 1,
		"terrain registered");
	float terrain_h = 0.0f;
	Vec3f terrain_n;
	t.Check(terrain_world.GetTerrain(0).TopHeight(1.0f, -2.5f,
		terrain_h, terrain_n) && terrain_h > 1.999f && terrain_h < 2.001f,
		"terrain height query");
	t.Check(!terrain_world.PointBlocked(Vec3f(1, 1.9f, 1)),
		"terrain leaves space under surface free");
	t.Check(terrain_world.PointBlocked(Vec3f(1, 2.0f, 1)),
		"terrain blocks surface point");
	t.Check(!terrain_world.PointBlocked(Vec3f(1, 2.1f, 1)),
		"terrain leaves above space free");
	PhysicsHit@ terrain_ray = terrain_world.Raycast(Vec3f(1, 5, 1),
		Vec3f(1, 0, 1), PHYS_LAYER_WORLD);
	t.Check(terrain_ray !is null && terrain_ray.hit
		&& terrain_ray.box_id == terrain_id
		&& terrain_ray.point.y > 1.999f && terrain_ray.point.y < 2.001f,
		"ray hits terrain");
	PhysicsHit@ underside_ray = terrain_world.Raycast(Vec3f(1, 1, 1),
		Vec3f(1, 3, 1), PHYS_LAYER_WORLD);
	t.Check(underside_ray !is null && underside_ray.hit
		&& underside_ray.box_id == terrain_id
		&& underside_ray.normal.y < -0.999f
		&& underside_ray.point.y > 1.999f && underside_ray.point.y < 2.001f,
		"ray hits terrain underside");
	int[] terrain_overlap = terrain_world.QueryAABB(
		AABB(Vec3f(0, 1.5f, 0), Vec3f(1, 2.5f, 1)), PHYS_LAYER_WORLD);
	bool terrain_found = false;
	for (uint i = 0; i < terrain_overlap.size(); i++)
		if (terrain_overlap[i] == terrain_id) terrain_found = true;
	t.Check(terrain_found, "query finds terrain");
	int terrain_overlap_id = 0;
	t.Check(terrain_world.OverlapAABB(
		AABB(Vec3f(0, 1.5f, 0), Vec3f(1, 2.5f, 1)), terrain_overlap_id,
		PHYS_LAYER_WORLD) && terrain_overlap_id == terrain_id,
		"overlap finds terrain");
	t.Check(!terrain_world.OverlapAABB(
		AABB(Vec3f(0, 2.1f, 0), Vec3f(1, 3, 1)), terrain_overlap_id,
		PHYS_LAYER_WORLD), "terrain leaves air free");
	t.Check(!terrain_world.OverlapAABB(
		AABB(Vec3f(0, 1.5f, 0), Vec3f(1, 2.5f, 1)), terrain_overlap_id,
		PHYS_LAYER_TRIGGER), "terrain respects layer mask");
	Vec3f actor_half(0.35f, 0.85f, 0.35f);
	t.Check(!terrain_world.OverlapsWorld(Vec3f(1, 1.05f, 1), actor_half,
		PHYS_LAYER_WORLD), "terrain leaves tunnel volume free");
	t.Check(!terrain_world.OverlapsWorld(Vec3f(1, 1.15f, 1), actor_half,
		PHYS_LAYER_WORLD), "terrain contact is not volume overlap");
	t.Check(terrain_world.OverlapsWorld(Vec3f(1, 1.2f, 1), actor_half,
		PHYS_LAYER_WORLD), "terrain triangle intersects crossing volume");
	PhysicsMoveResult terrain_under_fall = terrain_world.MoveActor(
		Vec3f(1, 1.05f, 1), Vec3f(0, -1, 0), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(!terrain_under_fall.grounded
		&& terrain_under_fall.position.y < 1.05f
		&& terrain_under_fall.position.y > 1.0f,
		"actor falls freely below terrain without teleporting");
	PhysicsMoveResult terrain_under_walk = terrain_world.MoveActor(
		Vec3f(1, 1.05f, 1), Vec3f(2, 0, 0), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(!terrain_under_walk.grounded
		&& terrain_under_walk.position.x > 1.06f
		&& terrain_under_walk.position.y < 1.06f,
		"actor moves horizontally through tunnel below terrain");
	PhysicsMoveResult terrain_under_jump = terrain_world.MoveActor(
		Vec3f(1, 1.05f, 1), Vec3f(0, 10, 0), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(!terrain_under_jump.grounded
		&& terrain_under_jump.position.y > 1.1f
		&& terrain_under_jump.position.y < 1.16f
		&& terrain_under_jump.velocity.y == 0.0f,
		"jumping below terrain stops at its underside");
	PhysicsMoveResult terrain_land = terrain_world.MoveActor(
		Vec3f(1, 3.0f, 1), Vec3f(0, -1, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(terrain_land.grounded && terrain_land.position.y > 2.84f
		&& terrain_land.position.y < 2.86f, "actor lands on terrain");
	PhysicsMoveResult terrain_snapped = terrain_world.MoveActor(
		Vec3f(1, 2.95f, 1), Vec3f(0, -0.1f, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(terrain_snapped.grounded
		&& terrain_snapped.position.y > 2.84f
		&& terrain_snapped.position.y < 2.86f, "actor snaps down terrain");
	PhysicsMoveResult terrain_air = terrain_world.MoveActor(
		Vec3f(1, 4.0f, 1), Vec3f(0, -1, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!terrain_air.grounded && terrain_air.position.y > 3.9f,
		"actor falls toward terrain");
	PhysicsMoveResult terrain_trigger = terrain_world.MoveActor(
		Vec3f(1, 3.0f, 1), Vec3f(0, -1, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_TRIGGER);
	t.Check(!terrain_trigger.grounded || terrain_trigger.position.y < 2.0f,
		"terrain respects mover layer");
	PhysicsHit@ terrain_trigger_ray = terrain_world.Raycast(Vec3f(1, 1.0f, 1),
		Vec3f(1, 3.0f, 1), PHYS_LAYER_TRIGGER);
	t.Check(terrain_trigger_ray !is null && !terrain_trigger_ray.hit,
		"terrain ray respects layer");

	PhysicsWorld terrain_ramp_world;
	Vec3f[] ramp_terrain_verts = {
		Vec3f(0, 0, -2), Vec3f(4, 2, -2),
		Vec3f(0, 0, 2), Vec3f(4, 2, 2)
	};
	terrain_ramp_world.AddTerrain(ramp_terrain_verts, flat_indices,
		PHYS_LAYER_WORLD);
	t.Check(terrain_ramp_world.GetTerrain(0).TopHeight(1.0f, 0.0f,
		terrain_h, terrain_n) && Maths::Abs(terrain_h - 0.5f) < 0.001f
		&& terrain_n.y > 0.89f && terrain_n.y < 0.9f,
		"terrain slope height and normal");
	Vec3f ramp_slope_pos(1.0f, 1.35f, 0.0f);
	Vec3f ramp_slope_vel;
	for (int i = 0; i < 30; i++)
	{
		ramp_slope_vel.x = 2.0f;
		ramp_slope_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = terrain_ramp_world.MoveActor(ramp_slope_pos,
			ramp_slope_vel, Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
			PHYS_LAYER_WORLD);
		ramp_slope_pos = r.position;
		ramp_slope_vel = r.velocity;
	}
	t.Check(ramp_slope_pos.x > 2.7f && ramp_slope_pos.x < 3.1f,
		"actor climbs walkable terrain slope");
	t.Check(Maths::Abs(ramp_slope_pos.y - 0.85f
		- ramp_slope_pos.x * 0.5f) < 0.05f,
		"actor follows terrain slope height");

	Print("[GE] self-test " + t.passed + "/" + (t.passed + t.failed)
		+ " passed", t.failed == 0 ? PrintColor::GRN : PrintColor::RED);
}

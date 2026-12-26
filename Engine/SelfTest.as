
// Small deterministic regression checks for engine-owned primitives. They run
// once on server startup and print a single summary line; failures are printed
// individually so a broken physics or protocol change is visible in the log.
// The terrain fuzz and rigid-body groups are much slower than the other tests;
// Engine.as gates those two behind Engine/SelfTest.cfg's include_slow flag.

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
	Vec3f delta = a - b;
	return delta.Length() <= tolerance;
}

// Linear reference for terrain raycasts. The production collider walks its
// XZ buckets, while this deliberately tests every triangle in original index
// order so boundary rays and equal-distance ties can be compared exactly.
bool SelfTestTerrainRayBrute(PhysicsTerrain@ terrain, Vec3f start, Vec3f end,
	float&out hit_t, Vec3f&out hit_normal)
{
	Vec3f delta = end - start;
	float best = 1.0f;
	bool found = false;
	float dminx = Maths::Min(start.x, end.x);
	float dmaxx = Maths::Max(start.x, end.x);
	float dminy = Maths::Min(start.y, end.y);
	float dmaxy = Maths::Max(start.y, end.y);
	float dminz = Maths::Min(start.z, end.z);
	float dmaxz = Maths::Max(start.z, end.z);
	uint tri_count = terrain.triangles.size() / 3;
	for (uint i = 0; i < tri_count; i++)
	{
		Vec3f a = terrain.vertices[int(terrain.triangles[i * 3])];
		Vec3f b = terrain.vertices[int(terrain.triangles[i * 3 + 1])];
		Vec3f c = terrain.vertices[int(terrain.triangles[i * 3 + 2])];
		if (Maths::Max(a.x, Maths::Max(b.x, c.x)) < dminx
			|| Maths::Min(a.x, Maths::Min(b.x, c.x)) > dmaxx
			|| Maths::Max(a.y, Maths::Max(b.y, c.y)) < dminy
			|| Maths::Min(a.y, Maths::Min(b.y, c.y)) > dmaxy
			|| Maths::Max(a.z, Maths::Max(b.z, c.z)) < dminz
			|| Maths::Min(a.z, Maths::Min(b.z, c.z)) > dmaxz)
			continue;
		Vec3f edge1 = b - a;
		Vec3f edge2 = c - a;
		Vec3f pvec = PhysCross(delta, edge2);
		float det = PhysDot(edge1, pvec);
		if (Maths::Abs(det) < 0.0000001f) continue;
		float inv = 1.0f / det;
		Vec3f tvec = start - a;
		float u = PhysDot(tvec, pvec) * inv;
		if (u < -0.0001f || u > 1.0001f) continue;
		Vec3f qvec = PhysCross(tvec, edge1);
		float v = PhysDot(delta, qvec) * inv;
		if (v < -0.0001f || u + v > 1.0001f) continue;
		float tt = PhysDot(edge2, qvec) * inv;
		if (tt < -0.0001f || tt > best) continue;
		if (tt < 0.0f) tt = 0.0f;
		Vec3f n = PhysCross(edge1, edge2);
		if (n.Length() < 0.000001f) continue;
		n.Normalize();
		if (PhysDot(n, delta) > 0.0f) n = n * -1.0f;
		best = tt;
		hit_normal = n;
		found = true;
	}
	if (!found) return false;
	hit_t = best;
	return true;
}

void RunEngineSelfTests(bool include_slow)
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

	// Moving under a box top during the horizontal phase must still land on
	// it. Otherwise the next tick sees a tiny vertical overlap and resolves
	// the top as a side collision, ejecting the character sideways.
	PhysicsWorld landing_world;
	landing_world.AddBox(AABB(Vec3f(0.0f, 0.0f, -1.0f),
		Vec3f(3.0f, 1.0f, 1.0f)), PHYS_LAYER_WORLD);
	PhysicsMoveResult edge_landing = landing_world.MoveActor(
		Vec3f(-0.5f, 1.95f, 0.0f), Vec3f(12.0f, -10.0f, 0.0f),
		Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(edge_landing.grounded
		&& Maths::Abs(edge_landing.position.y - 1.85f) < 0.001f
		&& Maths::Abs(edge_landing.position.x + 0.1f) < 0.001f,
		"descending actor lands on box when crossing its edge");
	PhysicsMoveResult edge_rest = landing_world.MoveActor(
		edge_landing.position, Vec3f(0.0f, -0.5f, 0.0f),
		Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f, PHYS_LAYER_WORLD, true);
	t.Check(edge_rest.grounded
		&& Maths::Abs(edge_rest.position.x + 0.1f) < 0.001f
		&& Maths::Abs(edge_rest.position.y - 1.85f) < 0.001f,
		"actor stays on box top on the tick after an edge landing");

	// The top of a lower box in a flush stack is an internal seam, not a
	// surface. Moving into that seam must remain a side collision instead of
	// lifting the actor and leaving it supported halfway up the wall.
	PhysicsWorld seam_wall;
	seam_wall.AddBox(AABB(Vec3f(-2.0f, 0.0f, -1.0f),
		Vec3f(2.0f, 2.0f, 1.0f)), PHYS_LAYER_WORLD);
	seam_wall.AddBox(AABB(Vec3f(-2.0f, 2.0f, -1.0f),
		Vec3f(2.0f, 4.0f, 1.0f)), PHYS_LAYER_WORLD);
	Vec3f character_half(0.35f, 0.85f, 0.35f);
	PhysicsMoveResult seam_hit = seam_wall.MoveActor(
		Vec3f(-2.6f, 2.85f, 0.0f), Vec3f(8.0f, -1.0f, 0.0f),
		character_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!seam_hit.grounded && seam_hit.position.y < 2.84f
		&& seam_hit.position.y > 2.8f
		&& !seam_wall.OverlapsWorld(seam_hit.position, character_half,
			PHYS_LAYER_WORLD),
		"actor cannot land on a flush box-stack seam");
	Vec3f box_seam_pos = seam_hit.position;
	Vec3f box_seam_vel = seam_hit.velocity;
	bool box_seam_stays_free = true;
	for (int i = 0; i < 4; i++)
	{
		box_seam_vel.x = 8.0f;
		box_seam_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = seam_wall.MoveActor(box_seam_pos, box_seam_vel,
			character_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
		box_seam_pos = r.position;
		box_seam_vel = r.velocity;
		if (r.grounded || box_seam_pos.y >= 2.84f
			|| seam_wall.OverlapsWorld(box_seam_pos, character_half,
				PHYS_LAYER_WORLD))
			box_seam_stays_free = false;
	}
	t.Check(box_seam_stays_free,
		"hugging a flush box-stack seam does not keep the actor supported");

	// A stack of convex hulls has the same internal support face: the lower
	// hull's top normal is walkable, but its surface is covered by the upper
	// hull. It must not lift an actor that ran into the side at that height.
	PhysicsWorld hull_seam_world;
	Vec3f[] lower_hull_verts = {
		Vec3f(-2, 0, -1), Vec3f(2, 0, -1),
		Vec3f(-2, 2, -1), Vec3f(2, 2, -1),
		Vec3f(-2, 0, 1), Vec3f(2, 0, 1),
		Vec3f(-2, 2, 1), Vec3f(2, 2, 1)
	};
	Vec3f[] upper_hull_verts = {
		Vec3f(-2, 2, -1), Vec3f(2, 2, -1),
		Vec3f(-2, 4, -1), Vec3f(2, 4, -1),
		Vec3f(-2, 2, 1), Vec3f(2, 2, 1),
		Vec3f(-2, 4, 1), Vec3f(2, 4, 1)
	};
	Vec3f[] seam_hull_normals = {
		Vec3f(1, 0, 0), Vec3f(-1, 0, 0), Vec3f(0, 1, 0),
		Vec3f(0, -1, 0), Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] lower_hull_offsets = { 2, 2, 2, 0, 1, 1 };
	float[] upper_hull_offsets = { 2, 2, 4, -2, 1, 1 };
	hull_seam_world.AddHull(lower_hull_verts, seam_hull_normals,
		lower_hull_offsets, PHYS_LAYER_WORLD);
	hull_seam_world.AddHull(upper_hull_verts, seam_hull_normals,
		upper_hull_offsets, PHYS_LAYER_WORLD);
	PhysicsMoveResult hull_seam_hit = hull_seam_world.MoveActor(
		Vec3f(-2.6f, 2.85f, 0.0f), Vec3f(12.0f, -1.0f, 0.0f),
		character_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!hull_seam_hit.grounded && hull_seam_hit.position.y < 2.84f
		&& hull_seam_hit.position.y > 2.8f
		&& !hull_seam_world.OverlapsWorld(hull_seam_hit.position,
			character_half, PHYS_LAYER_WORLD),
		"actor cannot land on a flush hull-stack seam");
	Vec3f hull_seam_pos = hull_seam_hit.position;
	Vec3f hull_seam_vel = hull_seam_hit.velocity;
	bool hull_seam_stays_free = true;
	for (int i = 0; i < 4; i++)
	{
		hull_seam_vel.x = 12.0f;
		hull_seam_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = hull_seam_world.MoveActor(hull_seam_pos,
			hull_seam_vel, character_half, 1.0f / 30.0f,
			PHYS_LAYER_WORLD);
		hull_seam_pos = r.position;
		hull_seam_vel = r.velocity;
		if (r.grounded || hull_seam_pos.y >= 2.84f
			|| hull_seam_world.OverlapsWorld(hull_seam_pos,
				character_half, PHYS_LAYER_WORLD))
			hull_seam_stays_free = false;
	}
	t.Check(hull_seam_stays_free,
		"hugging a flush hull-stack seam does not keep the actor supported");

	// A box top covered by a hull is an internal seam for the same reason.
	PhysicsWorld mixed_seam_world;
	mixed_seam_world.AddBox(AABB(Vec3f(-2.0f, 0.0f, -1.0f),
		Vec3f(2.0f, 2.0f, 1.0f)), PHYS_LAYER_WORLD);
	mixed_seam_world.AddHull(upper_hull_verts, seam_hull_normals,
		upper_hull_offsets, PHYS_LAYER_WORLD);
	PhysicsMoveResult mixed_seam_hit = mixed_seam_world.MoveActor(
		Vec3f(-2.6f, 2.85f, 0.0f), Vec3f(8.0f, -1.0f, 0.0f),
		character_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!mixed_seam_hit.grounded && mixed_seam_hit.position.y < 2.84f
		&& mixed_seam_hit.position.y > 2.8f
		&& !mixed_seam_world.OverlapsWorld(mixed_seam_hit.position,
			character_half, PHYS_LAYER_WORLD),
		"actor cannot land on a seam covered by a hull");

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
	body.sliding_drag = 4.0f;
	body.velocity = Vec3f(12.0f, 0.0f, 0.0f);
	for (int i = 0; i < 30; i++)
		world.Step(1.0f / 30.0f);
	t.Check(body.velocity.x > 0.0f && body.velocity.x < 1.0f
		&& body.position.x > 2.0f && body.position.x < 4.0f,
		"sliding drag slows a grounded dynamic body");

	body.position = Vec3f(0.0f, 100.0f, 0.0f);
	body.velocity = Vec3f(10.0f, 0.0f, 0.0f);
	body.grounded = false;
	body.air_drag = 2.0f;
	body.sliding_drag = 0.0f;
	world.Step(1.0f / 30.0f);
	float expected_air_speed = 10.0f / (1.0f + 2.0f / 30.0f);
	t.Check(Maths::Abs(body.velocity.x - expected_air_speed) < 0.01f
		&& body.velocity.y < 0.0f, "air drag slows an airborne dynamic body");

	PhysicsWorld stack_world;
	PhysicsBody@[] stack_bodies;
	for (int i = 0; i < 8; i++)
	{
		PhysicsBody@ stacked = stack_world.AddBody(
			Vec3f(0.0f, 3.5f + float(i), 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		stack_bodies.insertLast(stacked);
	}
	for (int i = 0; i < 180; i++)
		stack_world.Step(1.0f / 30.0f);
	bool stack_ok = true;
	for (uint i = 0; i < stack_bodies.size(); i++)
	{
		PhysicsBody@ stacked = stack_bodies[i];
		float expected_y = 0.5005f + float(i);
		if (!stacked.grounded
			|| Maths::Abs(stacked.position.y - expected_y) > 0.01f
			|| Maths::Abs(stacked.position.x) > 0.001f
			|| Maths::Abs(stacked.position.z) > 0.001f)
			stack_ok = false;
	}
	t.Check(stack_ok, "eight dynamic bodies settle in a vertical stack");

	// A moving body must transfer motion to the body in front of it regardless
	// of which side it approaches from. The positive-side-first projection is
	// fine for a vertical stack, but horizontally it must not push the mover
	// back just because the mover happens to be on the +X/+Z side.
	Vec3f[] push_dirs = {
		Vec3f(1.0f, 0.0f, 0.0f), Vec3f(-1.0f, 0.0f, 0.0f),
		Vec3f(0.0f, 0.0f, 1.0f), Vec3f(0.0f, 0.0f, -1.0f)
	};
	bool push_ok = true;
	for (uint side = 0; side < push_dirs.size(); side++)
	{
		PhysicsWorld push_world;
		push_world.AddBox(AABB(Vec3f(-20.0f, -1.0f, -20.0f),
			Vec3f(20.0f, 0.0f, 20.0f)), PHYS_LAYER_WORLD);
		Vec3f dir = push_dirs[side];
		Vec3f victim_start(0.0f, 0.55f, 0.0f);
		PhysicsBody@ pusher = push_world.AddBody(victim_start - dir,
			Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_ACTOR,
			PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		PhysicsBody@ victim = push_world.AddBody(victim_start,
			Vec3f(0.5f, 0.5f, 0.5f), PHYS_LAYER_ACTOR,
			PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		pusher.velocity = dir * 6.0f;
		for (int tick = 0; tick < 20; tick++)
			push_world.Step(1.0f / 30.0f);
		Vec3f delta = victim.position - victim_start;
		float moved = delta.x * dir.x + delta.z * dir.z;
		if (moved < 0.5f
			|| Maths::Abs(victim.position.y - 0.5f) > 0.05f)
			push_ok = false;
	}
	t.Check(push_ok, "dynamic body pushes another body from every side");

	InputState input;
	input.yaw = 33.5f;
	input.pitch = -12.25f;
	input.Set(InputBit::forward, true);
	input.Set(InputBit::fire1, true);
	input.Set(InputBit::interact, true);
	input.Set(InputBit::noclip, true);
	input.Set(InputBit::descend, true);
	CBitStream stream;
	input.Write(stream);
	stream.ResetBitIndex();
	InputState decoded;
	t.Check(decoded.Read(stream)
		&& decoded.yaw > 33.4f && decoded.yaw < 33.6f
		&& decoded.pitch < -12.2f && decoded.pitch > -12.3f
		&& decoded.Has(InputBit::forward)
		&& decoded.Has(InputBit::fire1)
		&& decoded.Has(InputBit::interact)
		&& decoded.Has(InputBit::noclip)
		&& decoded.Has(InputBit::descend)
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
		Vec3f(1, 3.0f, 1), Vec3f(0, -5, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(terrain_land.grounded && terrain_land.position.y > 2.84f
		&& terrain_land.position.y < 2.86f, "actor lands on terrain");
	PhysicsMoveResult terrain_snapped = terrain_world.MoveActor(
		Vec3f(1, 2.95f, 1), Vec3f(0, -0.1f, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD, true);
	t.Check(terrain_snapped.grounded
		&& terrain_snapped.position.y > 2.84f
		&& terrain_snapped.position.y < 2.86f, "actor snaps down terrain");
	PhysicsMoveResult terrain_air = terrain_world.MoveActor(
		Vec3f(1, 4.0f, 1), Vec3f(0, -1, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!terrain_air.grounded && terrain_air.position.y > 3.9f,
		"actor falls toward terrain");
	// The snap-down tolerance is for an actor already following a surface.
	// Falling through it from a short height should not teleport to it.
	PhysicsMoveResult terrain_short_fall = terrain_world.MoveActor(
		Vec3f(1, 3.15f, 1), Vec3f(0, -0.5f, 0), actor_half,
		1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(!terrain_short_fall.grounded
		&& terrain_short_fall.position.y > 3.1f
		&& terrain_short_fall.position.y < 3.15f,
		"falling actor is not snapped up from a short distance above terrain");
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
	t.Check(Maths::Abs(ramp_slope_pos.z) < 0.001f,
		"walking a terrain slope does not drift along a mesh seam");
	// Near the high end of a slope the smallest-penetration SAT axis can be
	// the box's vertical axis rather than the sloped triangle face. That must
	// not turn into a repeating zero-time support contact which stalls the
	// actor in place while lifting it.
	Vec3f ramp_high_pos = ramp_slope_pos;
	Vec3f ramp_high_vel = ramp_slope_vel;
	for (int i = 0; i < 20 && ramp_high_pos.x < 3.80f; i++)
	{
		ramp_high_vel.x = 2.0f;
		ramp_high_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = terrain_ramp_world.MoveActor(ramp_high_pos,
			ramp_high_vel, Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
			PHYS_LAYER_WORLD);
		ramp_high_pos = r.position;
		ramp_high_vel = r.velocity;
	}
	t.Check(ramp_high_pos.x >= 3.80f && ramp_high_pos.y > 2.65f
		&& ramp_high_pos.y < 2.9f,
		"actor keeps climbing near the top of a terrain slope");

	// Steep surfaces are walls from their low side. Walking into one must
	// not convert horizontal input into an upward lift (or an artificial
	// stair step) that carries the actor's head through the surface.
	PhysicsWorld ceiling_world;
	Vec3f[] ceiling_verts = {
		Vec3f(0, 2, -1), Vec3f(4, 0, -1), Vec3f(0, 4, -1),
		Vec3f(0, 2, 1), Vec3f(4, 0, 1), Vec3f(0, 4, 1)
	};
	Vec3f[] ceiling_normals = {
		Vec3f(-0.4472f, -0.8944f, 0), Vec3f(0.7071f, 0.7071f, 0),
		Vec3f(-1, 0, 0), Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] ceiling_offsets = { -1.78885f, 2.82843f, 0, 1, 1 };
	ceiling_world.AddHull(ceiling_verts, ceiling_normals, ceiling_offsets,
		PHYS_LAYER_WORLD);
	Vec3f ceiling_pos(4.5f, 0.85f, 0.0f);
	Vec3f ceiling_vel;
	float ceiling_peak_y = ceiling_pos.y;
	for (int i = 0; i < 12; i++)
	{
		ceiling_vel.x = -6.0f;
		ceiling_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = ceiling_world.MoveCharacter(ceiling_pos,
			ceiling_vel, actor_half, 1.0f / 30.0f, 0.45f,
			PHYS_LAYER_WORLD);
		ceiling_pos = r.position;
		ceiling_vel = r.velocity;
		if (ceiling_pos.y > ceiling_peak_y) ceiling_peak_y = ceiling_pos.y;
	}
	t.Check(ceiling_peak_y < 0.9f && ceiling_pos.x > 4.0f
		&& !ceiling_world.OverlapsWorld(ceiling_pos, actor_half,
			PHYS_LAYER_WORLD),
		"steep sloped ceiling blocks instead of carrying actor upward");

	PhysicsWorld steep_terrain_world;
	Vec3f[] steep_terrain_verts = {
		Vec3f(0, 0, -2), Vec3f(1, 2, -2),
		Vec3f(0, 0, 2), Vec3f(1, 2, 2)
	};
	steep_terrain_world.AddTerrain(steep_terrain_verts, flat_indices,
		PHYS_LAYER_WORLD);
	Vec3f steep_terrain_pos(0.1f, 0.85f, 0.0f);
	Vec3f steep_terrain_vel;
	float steep_terrain_peak_y = steep_terrain_pos.y;
	for (int i = 0; i < 30; i++)
	{
		steep_terrain_vel.x = 2.0f;
		steep_terrain_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = steep_terrain_world.MoveCharacter(
			steep_terrain_pos, steep_terrain_vel, actor_half,
			1.0f / 30.0f, 0.45f, PHYS_LAYER_WORLD);
		steep_terrain_pos = r.position;
		steep_terrain_vel = r.velocity;
		if (steep_terrain_pos.y > steep_terrain_peak_y)
			steep_terrain_peak_y = steep_terrain_pos.y;
	}
	t.Check(steep_terrain_peak_y < 0.9f && steep_terrain_pos.x < 0.1f
		&& steep_terrain_pos.y < 0.9f,
		"steep terrain slope blocks instead of carrying actor upward");

	// A fast fall can put the actor's box fully inside a hull's horizontal
	// projection on the contact tick. SAT must use the distance to an exit,
	// not the intersection length, or it will push the actor sideways out of
	// a thin hull and let it fall through the ground.
	PhysicsWorld hull_fall_world;
	Vec3f[] hull_fall_ground = {
		Vec3f(-4, 0, -4), Vec3f(4, 0, -4), Vec3f(-4, 1, -4), Vec3f(4, 1, -4),
		Vec3f(-4, 0, 4), Vec3f(4, 0, 4), Vec3f(-4, 1, 4), Vec3f(4, 1, 4)
	};
	Vec3f[] hull_fall_normals = {
		Vec3f(1, 0, 0), Vec3f(-1, 0, 0), Vec3f(0, 1, 0),
		Vec3f(0, -1, 0), Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] hull_fall_ground_offsets = { 4, 4, 1, 0, 4, 4 };
	hull_fall_world.AddHull(hull_fall_ground, hull_fall_normals,
		hull_fall_ground_offsets, PHYS_LAYER_WORLD);
	Vec3f[] hull_fall_wall = {
		Vec3f(2, 1, -4), Vec3f(2.5f, 1, -4), Vec3f(2, 30, -4),
		Vec3f(2.5f, 30, -4), Vec3f(2, 1, 4), Vec3f(2.5f, 1, 4),
		Vec3f(2, 30, 4), Vec3f(2.5f, 30, 4)
	};
	float[] hull_fall_wall_offsets = { 2.5f, 2, 30, -1, 4, 4 };
	hull_fall_world.AddHull(hull_fall_wall, hull_fall_normals,
		hull_fall_wall_offsets, PHYS_LAYER_WORLD);
	Vec3f hull_fall_pos(1.65f, 14.85f, 0.0f);
	Vec3f hull_fall_vel(0.0f, 0.0f, 0.0f);
	bool hull_fall_grounded = false;
	for (int i = 0; i < 90; i++)
	{
		hull_fall_vel.x = 0.0f;
		hull_fall_vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = hull_fall_world.MoveActor(hull_fall_pos,
			hull_fall_vel, actor_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
		hull_fall_pos = r.position;
		hull_fall_vel = r.velocity;
		hull_fall_grounded = r.grounded;
	}
	t.Check(hull_fall_grounded && Maths::Abs(hull_fall_pos.y - 1.8505f) < 0.005f
		&& Maths::Abs(hull_fall_pos.z) < 0.01f
		&& !hull_fall_world.OverlapsWorld(hull_fall_pos, actor_half,
			PHYS_LAYER_WORLD),
		"fast hull landing while hugging a wall resolves vertically");

	RunBoxGridSelfTests(t);
	RunTerrainRaySelfTests(t);
	RunSweepTouchSelfTests(t);
	if (include_slow)
		RunTerrainWalkFuzzSelfTests(t);
	RunTerrainSeamOverlapSelfTest(t);
	RunViewMathSelfTests(t);
	RunPlayerHitboxSelfTests(t);
	RunGroundFollowSelfTests(t);
	if (include_slow)
		RunRigidBodySelfTests(t);

	Print("[GE] self-test " + t.passed + "/" + (t.passed + t.failed)
		+ " passed" + (include_slow ? "" : " (fast suite; slow groups skipped)"),
		t.failed == 0 ? PrintColor::GRN : PrintColor::RED);
}

void RunViewMathSelfTests(SelfTestRunner@ t)
{
	t.Check(SelfTestVecClose(ViewDirection(0.0f, 0.0f), Vec3f(0, 0, 1)),
		"view direction starts along +Z");
	t.Check(SelfTestVecClose(ViewDirection(90.0f, 0.0f), Vec3f(1, 0, 0)),
		"positive yaw turns view right");
	Vec3f down = ViewDirection(0.0f, 30.0f);
	Vec3f up = ViewDirection(0.0f, -30.0f);
	t.Check(down.y < -0.49f && down.z > 0.86f && up.y > 0.49f
		&& up.z > 0.86f, "positive pitch looks down and negative pitch looks up");

	Quaternion straight = ViewOrientation(0.0f, 0.0f, 0.0f);
	t.Check(SelfTestVecClose(ViewForward(straight), Vec3f(0, 0, 1)),
		"orientation forward matches +Z");
	t.Check(SelfTestVecClose(ViewRight(straight), Vec3f(1, 0, 0)),
		"orientation right matches +X");

	float[] headings = { 0.0f, 90.0f, 180.0f, -90.0f };
	for (uint i = 0; i < headings.size(); i++)
	{
		float heading = headings[i];
		Quaternion base = ViewOrientation(heading, 25.0f, 0.0f);
		Quaternion rolled = ViewOrientation(heading, 25.0f, 12.0f);
		Vec3f base_forward = ViewForward(base);
		Vec3f rolled_forward = ViewForward(rolled);
		Vec3f rolled_right = ViewRight(rolled);
		t.Check(SelfTestVecClose(base_forward,
			ViewDirection(heading, 25.0f)),
			"view orientation follows shared aim direction");
		t.Check(SelfTestVecClose(base_forward, rolled_forward),
			"camera-local roll preserves forward direction");
		t.Check(Maths::Abs(base_forward.Dot(rolled_right)) < 0.0001f,
			"camera-local roll keeps the lateral axis perpendicular");
	}

	Quaternion turned = ViewOrientation(90.0f, 0.0f, 0.0f);
	Vec3f turned_right = ViewRight(turned);
	t.Check(SelfTestVecClose(turned_right, Vec3f(0, 0, -1)),
		"right axis turns with a 90 degree heading");
	Quaternion tilted = ViewOrientation(90.0f, 0.0f, 12.0f);
	Vec3f tilted_right = ViewRight(tilted);
	t.Check(tilted_right.y > 0.1f && Maths::Abs(tilted_right.z) > 0.8f,
		"rolled view keeps its lateral axis lateral at 90 degrees");

	Vec3f fly_forward = ViewRelativeMoveDirection(30.0f, 40.0f, 1.0f, 0.0f, 0.0f);
	t.Check(SelfTestVecClose(fly_forward, ViewDirection(30.0f, 40.0f)),
		"free-fly forward follows the complete view direction");
	t.Check(SelfTestVecClose(ViewRelativeMoveDirection(30.0f, 40.0f,
		0.0f, 0.0f, 1.0f), Vec3f(0.0f, 1.0f, 0.0f)),
		"free-fly vertical input is world up");
	Vec3f fly_diagonal = ViewRelativeMoveDirection(90.0f, 20.0f,
		1.0f, 1.0f, 1.0f);
	t.Check(Maths::Abs(fly_diagonal.Length() - 1.0f) < 0.001f,
		"free-fly movement normalizes combined input");

	t.Check(SelfTestVecClose(
		ViewThirdPersonCameraPosition(Vec3f(1.0f, 2.0f, 3.0f),
			Vec3f(0.0f, 0.0f, 1.0f), Vec3f(1.0f, 0.0f, 0.0f), 3.0f, 0.5f),
		Vec3f(1.5f, 2.0f, 0.0f)),
		"third-person boom ends behind the pivot with a shoulder offset");
	t.Check(SelfTestVecClose(
		ViewThirdPersonCameraPosition(Vec3f(0.0f, 0.0f, 0.0f),
			Vec3f(0.0f, -1.0f, 0.0f), Vec3f(1.0f, 0.0f, 0.0f), 3.0f, 0.0f),
		Vec3f(0.0f, 3.0f, 0.0f)),
		"third-person boom rises above the pivot when looking down");
}

void RunPlayerHitboxSelfTests(SelfTestRunner@ t)
{
	PhysicsWorld world;
	// Clear of the old body-only top (1.7) but inside the full model height.
	world.AddBox(AABB(Vec3f(-3.0f, 1.9f, 1.0f), Vec3f(3.0f, 2.2f, 4.0f)),
		PHYS_LAYER_WORLD);

	InputState input;
	input.Set(InputBit::forward, true);
	Vec3f position(0.0f, 0.85f, 0.0f);
	Vec3f velocity;
	bool grounded = true;
	for (int i = 0; i < 90; i++)
	{
		PhysicsMoveResult result = SimulatePlayerMoveInWorld(world, position,
			velocity, input, grounded, false, 1.0f / 30.0f);
		position = result.position;
		velocity = result.velocity;
		grounded = result.grounded;
	}
	t.Check(grounded
		&& position.z > 0.55f && position.z < 0.75f
		&& Maths::Abs(position.y - 0.85f) < 0.01f,
		"player hitbox includes the head while feet remain on the ground");
}

void RunGroundFollowSelfTests(SelfTestRunner@ t)
{
	InputState walk;
	walk.yaw = -90.0f;
	walk.Set(InputBit::forward, true);

	// Descending a staircase used to lose support at every tread: the player
	// went airborne for several ticks and could not jump during that gap.
	PhysicsWorld stair_world;
	for (int s = 0; s < 5; s++)
	{
		float top = float(s + 1) * 0.3f;
		stair_world.AddBox(AABB(Vec3f(float(s) * 0.5f, -1.0f, -2.0f),
			Vec3f(float(s + 1) * 0.5f, top, 2.0f)), PHYS_LAYER_WORLD);
	}
	Vec3f stair_pos(2.25f, 1.5f + 0.85f, 0.0f);
	Vec3f stair_vel;
	bool stair_grounded = true;
	bool stair_stayed_grounded = true;
	bool stair_reached_bottom = false;
	for (int i = 0; i < 60; i++)
	{
		PhysicsMoveResult r = SimulatePlayerMoveInWorld(stair_world,
			stair_pos, stair_vel, walk, stair_grounded, false, 1.0f / 30.0f);
		stair_pos = r.position;
		stair_vel = r.velocity;
		stair_grounded = r.grounded;
		if (!stair_grounded) stair_stayed_grounded = false;
		if (stair_pos.x < 0.30f)
		{
			stair_reached_bottom = true;
			break;
		}
	}
	t.Check(stair_stayed_grounded && stair_reached_bottom
		&& stair_grounded && stair_pos.y < 1.60f,
		"player stays grounded while walking down box stairs");

	// The same descent must leave jump input usable. Check it mid-stair rather
	// than only at the flat top or after settling at the bottom.
	stair_pos = Vec3f(2.25f, 1.5f + 0.85f, 0.0f);
	stair_vel = Vec3f();
	stair_grounded = true;
	for (int i = 0; i < 30 && stair_pos.x >= 1.50f; i++)
	{
		PhysicsMoveResult r = SimulatePlayerMoveInWorld(stair_world,
			stair_pos, stair_vel, walk, stair_grounded, false, 1.0f / 30.0f);
		stair_pos = r.position;
		stair_vel = r.velocity;
		stair_grounded = r.grounded;
	}
	walk.Set(InputBit::jump, true);
	PhysicsMoveResult stair_jump = SimulatePlayerMoveInWorld(stair_world,
		stair_pos, stair_vel, walk, stair_grounded, false, 1.0f / 30.0f);
	t.Check(stair_grounded && stair_jump.velocity.y > 0.0f
		&& !stair_jump.grounded,
		"player can jump while walking down stairs");
	walk.Set(InputBit::jump, false);

	// A 40 cm drop exceeds the old terrain-only 35 cm snap. Downward steps up
	// to the character's 45 cm step height should follow the same contact
	// path as the climbing phase, without a tick of air in between.
	PhysicsWorld ledge_world;
	ledge_world.AddBox(AABB(Vec3f(0.0f, -1.0f, -2.0f),
		Vec3f(2.0f, 1.4f, 2.0f)), PHYS_LAYER_WORLD);
	ledge_world.AddBox(AABB(Vec3f(-2.0f, -1.0f, -2.0f),
		Vec3f(0.0f, 1.0f, 2.0f)), PHYS_LAYER_WORLD);
	Vec3f ledge_pos(1.2f, 1.4f + 0.85f, 0.0f);
	Vec3f ledge_vel;
	bool ledge_grounded = true;
	bool ledge_stayed_grounded = true;
	bool ledge_dropped = false;
	for (int i = 0; i < 60; i++)
	{
		PhysicsMoveResult r = SimulatePlayerMoveInWorld(ledge_world,
			ledge_pos, ledge_vel, walk, ledge_grounded, false, 1.0f / 30.0f);
		ledge_pos = r.position;
		ledge_vel = r.velocity;
		ledge_grounded = r.grounded;
		if (!ledge_grounded) ledge_stayed_grounded = false;
		if (ledge_pos.x < -0.45f)
		{
			ledge_dropped = true;
			break;
		}
	}
	t.Check(ledge_stayed_grounded && ledge_dropped && ledge_grounded
		&& Maths::Abs(ledge_pos.y - 1.85f) < 0.03f,
		"walking down a step within step height keeps ground contact");

	// Sloped hull ground must follow the same contract, including an accurate
	// floor normal. A snap used to leave the default vertical normal in place.
	{
		PhysicsWorld slope_world;
		Vec3f[] slope_verts = {
			Vec3f(0, 0, -2), Vec3f(0, 0, 2), Vec3f(4, 2, -2),
			Vec3f(4, 2, 2), Vec3f(0, 0, -2), Vec3f(4, 2, -2),
			Vec3f(0, 0, 2), Vec3f(4, 2, 2)
		};
		Vec3f[] slope_normals = {
			Vec3f(0, -1, 0), Vec3f(-0.4472f, 0.8944f, 0),
			Vec3f(-1, 0, 0), Vec3f(1, 0, 0),
			Vec3f(0, 0, 1), Vec3f(0, 0, -1)
		};
		float[] slope_offsets = { 0, 0, 0, 4, 2, 2 };
		slope_world.AddHull(slope_verts, slope_normals, slope_offsets,
			PHYS_LAYER_WORLD);
		Vec3f slope_pos(3.0f, 5.0f, 0.0f);
		Vec3f slope_vel;
		bool slope_grounded = false;
		for (int i = 0; i < 60; i++)
		{
			slope_vel.x = 0.0f;
			slope_vel.y -= 25.0f / 30.0f;
			PhysicsMoveResult r = slope_world.MoveActor(slope_pos, slope_vel,
				Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
				PHYS_LAYER_WORLD, slope_grounded);
			slope_pos = r.position;
			slope_vel = r.velocity;
			slope_grounded = r.grounded;
		}
		bool slope_stayed_grounded = slope_grounded;
		Vec3f slope_normal;
		for (int i = 0; i < 16; i++)
		{
			slope_vel.x = -2.0f;
			slope_vel.y -= 25.0f / 30.0f;
			PhysicsMoveResult r = slope_world.MoveActor(slope_pos, slope_vel,
				Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
				PHYS_LAYER_WORLD, slope_grounded);
			slope_pos = r.position;
			slope_vel = r.velocity;
			slope_grounded = r.grounded;
			slope_normal = r.ground_normal;
			if (!slope_grounded) slope_stayed_grounded = false;
		}
		t.Check(slope_stayed_grounded && slope_pos.x < 2.4f
			&& slope_normal.y > 0.85f && slope_normal.y < 0.95f,
			"walking down a hull slope keeps contact and its floor normal");
	}
	// Validating ground support by probing upward would hit a very low ceiling
	// and clear a real floor contact. That skipped adhesion for a freshly
	// landed actor whose previous tick was not grounded.
	PhysicsWorld tight_world;
	tight_world.AddBox(AABB(Vec3f(-2.0f, -1.0f, -2.0f),
		Vec3f(2.0f, 0.0f, 2.0f)), PHYS_LAYER_WORLD);
	tight_world.AddBox(AABB(Vec3f(-2.0f, 1.7012f, -2.0f),
		Vec3f(2.0f, 2.0f, 2.0f)), PHYS_LAYER_WORLD);
	PhysicsMoveResult tight = tight_world.MoveActor(
		Vec3f(0.0f, 0.851f, 0.0f), Vec3f(0.0f, -0.1f, 0.0f),
		Vec3f(0.35f, 0.85f, 0.35f), 1.0f / 30.0f,
		PHYS_LAYER_WORLD, false);
	t.Check(tight.grounded && tight.position.y < 0.86f,
		"ground support validation is not confused by a tight ceiling");
}

void RunTerrainWalkFuzzSelfTests(SelfTestRunner@ t)
{
	// A deterministic walk over a varied heightfield. This used to lose ground
	// contact when a footprint crossed a shared edge between two terrain
	// triangles with slightly different normals. The walk starts 2 mm above
	// each sampled surface and checks that the centre never ends up more than
	// 30 cm below it.
	const int side = 14;
	const float spacing = 2.0f;
	Vec3f[] verts;
	uint16[] indices;
	uint state = 77;
	for (int iz = 0; iz < side; iz++)
	{
		for (int ix = 0; ix < side; ix++)
		{
			state = state * 1664525 + 1013904223;
			float h = float(int((state >> 16) & 4095)) / 4095.0f;
			verts.insertLast(Vec3f(float(ix) * spacing,
				10.0f + h * 0.6f, float(iz) * spacing));
		}
	}
	for (int iz = 0; iz < side - 1; iz++)
	{
		for (int ix = 0; ix < side - 1; ix++)
		{
			int a = iz * side + ix;
			int b = a + 1;
			int c = a + side;
			int d = c + 1;
			if ((ix + iz) % 2 == 0)
			{
				indices.insertLast(uint16(a)); indices.insertLast(uint16(c));
				indices.insertLast(uint16(b)); indices.insertLast(uint16(b));
				indices.insertLast(uint16(c)); indices.insertLast(uint16(d));
			}
			else
			{
				indices.insertLast(uint16(a)); indices.insertLast(uint16(c));
				indices.insertLast(uint16(d)); indices.insertLast(uint16(a));
				indices.insertLast(uint16(d)); indices.insertLast(uint16(b));
			}
		}
	}
	PhysicsWorld fuzz_world;
	fuzz_world.AddTerrain(verts, indices, PHYS_LAYER_WORLD);
	PhysicsTerrain@ terrain = fuzz_world.GetTerrain(0);
	Vec3f half(0.35f, 0.85f, 0.35f);
	int failed = 0;
	for (int path = 0; path < 36; path++)
	{
		state = state * 1664525 + 1013904223;
		int cell_x = 2 + int((state >> 16) & 1023) % (side - 4);
		state = state * 1664525 + 1013904223;
		int cell_z = 2 + int((state >> 16) & 1023) % (side - 4);
		float x = (float(cell_x) + 0.5f) * spacing;
		float z = (float(cell_z) + 0.5f) * spacing;
		float height;
		Vec3f normal;
		if (!terrain.TopHeight(x, z, height, normal)) continue;
		float angle = float(path) * 2.399963f;
		Vec3f dir(Maths::Cos(angle), 0.0f, Maths::Sin(angle));
		Vec3f pos(x, height + half.y + 0.002f, z);
		Vec3f vel;
		bool grounded = true;
		for (int i = 0; i < 100; i++)
		{
			vel.x = dir.x * 6.0f;
			vel.z = dir.z * 6.0f;
			vel.y -= 25.0f / 30.0f;
			PhysicsMoveResult r = fuzz_world.MoveCharacter(pos, vel, half,
				1.0f / 30.0f, 0.45f, PHYS_LAYER_WORLD, grounded);
			pos = r.position;
			vel = r.velocity;
			grounded = r.grounded;
			if (pos.x < 0.0f || pos.x > float(side - 1) * spacing
				|| pos.z < 0.0f || pos.z > float(side - 1) * spacing)
				break;
			if (terrain.TopHeight(pos.x, pos.z, height, normal)
				&& pos.y - half.y < height - 0.3f)
			{
				failed++;
				Print("[GE] fuzz fail path=" + path + " tick=" + i
					+ " pos=" + formatFloat(pos.x, "", 3, 1) + ","
					+ formatFloat(pos.y, "", 3, 1) + ","
					+ formatFloat(pos.z, "", 3, 1)
					+ " h=" + formatFloat(height, "", 3, 1)
					+ " vel=" + formatFloat(vel.x, "", 3, 1) + ","
					+ formatFloat(vel.y, "", 3, 1) + ","
					+ formatFloat(vel.z, "", 3, 1)
					+ " grounded=" + (grounded ? "1" : "0"));
				break;
			}
		}
	}
	t.Check(failed == 0, "terrain walk fuzz: actor never falls through");
}

void RunTerrainSeamOverlapSelfTest(SelfTestRunner@ t)
{
	// A downhill walk can remove both horizontal velocity components on two
	// consecutive slope contacts. The next downward sweep then starts a
	// little inside the surface, whose smallest-penetration recovery axis
	// lies on a shared mesh edge. That recovery must use the triangle's real
	// normal; discarding it as a sweeping seam artifact drops the actor
	// through the terrain.
	const int side = 14;
	const float spacing = 2.0f;
	Vec3f[] verts;
	uint16[] indices;
	uint state = 424242;
	for (int iz = 0; iz < side; iz++)
	{
		for (int ix = 0; ix < side; ix++)
		{
			state = state * 1664525 + 1013904223;
			float h = float(int((state >> 16) & 4095)) / 4095.0f;
			verts.insertLast(Vec3f(float(ix) * spacing,
				10.0f + h * 2.4f, float(iz) * spacing));
		}
	}
	for (int iz = 0; iz < side - 1; iz++)
	{
		for (int ix = 0; ix < side - 1; ix++)
		{
			int a = iz * side + ix;
			int b = a + 1;
			int c = a + side;
			int d = c + 1;
			if ((ix + iz) % 2 == 0)
			{
				indices.insertLast(uint16(a)); indices.insertLast(uint16(c));
				indices.insertLast(uint16(b)); indices.insertLast(uint16(b));
				indices.insertLast(uint16(c)); indices.insertLast(uint16(d));
			}
			else
			{
				indices.insertLast(uint16(a)); indices.insertLast(uint16(c));
				indices.insertLast(uint16(d)); indices.insertLast(uint16(a));
				indices.insertLast(uint16(d)); indices.insertLast(uint16(b));
			}
		}
	}
	PhysicsWorld world;
	world.AddTerrain(verts, indices, PHYS_LAYER_WORLD);
	PhysicsTerrain@ terrain = world.GetTerrain(0);
	float x = 0.0f;
	float z = 0.0f;
	for (int p = 0; p <= 80; p++)
	{
		state = state * 1664525 + 1013904223;
		int cell_x = 2 + int((state >> 16) & 1023) % (side - 4);
		state = state * 1664525 + 1013904223;
		int cell_z = 2 + int((state >> 16) & 1023) % (side - 4);
		if (p == 80)
		{
			x = (float(cell_x) + 0.5f) * spacing;
			z = (float(cell_z) + 0.5f) * spacing;
		}
	}
	float height;
	Vec3f normal;
	t.Check(terrain.TopHeight(x, z, height, normal),
		"terrain seam recovery case starts on the mesh");
	Vec3f half(0.35f, 0.85f, 0.35f);
	float angle = 80.0f * 2.399963f;
	Vec3f dir(Maths::Cos(angle), 0.0f, Maths::Sin(angle));
	Vec3f pos(x, height + half.y + 0.002f, z);
	Vec3f vel;
	bool grounded = true;
	bool fell = false;
	for (int i = 0; i < 100; i++)
	{
		vel.x = dir.x * 9.0f;
		vel.z = dir.z * 9.0f;
		vel.y -= 25.0f / 30.0f;
		PhysicsMoveResult r = world.MoveCharacter(pos, vel, half,
			1.0f / 30.0f, 0.45f, PHYS_LAYER_WORLD, grounded);
		pos = r.position;
		vel = r.velocity;
		grounded = r.grounded;
		if (pos.x < 0.0f || pos.x > float(side - 1) * spacing
			|| pos.z < 0.0f || pos.z > float(side - 1) * spacing)
			break;
		if (terrain.TopHeight(pos.x, pos.z, height, normal)
			&& pos.y - half.y < height - 0.3f)
		{
			fell = true;
			break;
		}
	}
	t.Check(!fell, "terrain seam overlap recovery keeps a walker above ground");
}

void RunSweepTouchSelfTests(SelfTestRunner@ t)
{
	Vec3f actor_half(0.35f, 0.85f, 0.35f);
	PhysicsWorld box_overlap_world;
	box_overlap_world.AddBox(AABB(Vec3f(0, 0, -1), Vec3f(2, 1, 1)),
		PHYS_LAYER_WORLD);
	PhysicsMoveResult box_overlap = box_overlap_world.MoveActor(
		Vec3f(0.75f, 1.0f + actor_half.y - 0.0005f, 0.0f),
		Vec3f(2.0f, 0.0f, 0.0f), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(box_overlap.grounded && box_overlap.position.x > 0.75f
		&& !box_overlap_world.OverlapsWorld(box_overlap.position, actor_half,
			PHYS_LAYER_WORLD),
		"a box starting slightly inside a top depenetrates while sliding");

	PhysicsWorld hull_overlap_world;
	Vec3f[] hull_overlap_verts = {
		Vec3f(-2, 0, -1), Vec3f(2, 0, -1),
		Vec3f(-2, 2, -1), Vec3f(2, 2, -1),
		Vec3f(-2, 0, 1), Vec3f(2, 0, 1),
		Vec3f(-2, 2, 1), Vec3f(2, 2, 1)
	};
	Vec3f[] hull_overlap_normals = {
		Vec3f(1, 0, 0), Vec3f(-1, 0, 0), Vec3f(0, 1, 0),
		Vec3f(0, -1, 0), Vec3f(0, 0, 1), Vec3f(0, 0, -1)
	};
	float[] hull_overlap_offsets = { 2, 2, 2, 0, 1, 1 };
	hull_overlap_world.AddHull(hull_overlap_verts, hull_overlap_normals,
		hull_overlap_offsets, PHYS_LAYER_WORLD);
	PhysicsMoveResult hull_overlap = hull_overlap_world.MoveActor(
		Vec3f(0.0f, 2.0f + actor_half.y - 0.0005f, 0.0f),
		Vec3f(2.0f, 0.0f, 0.0f), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(hull_overlap.grounded && hull_overlap.position.x > 0.0f
		&& !hull_overlap_world.OverlapsWorld(hull_overlap.position,
			actor_half, PHYS_LAYER_WORLD),
		"a hull starting slightly inside a top depenetrates while sliding");

	// Shared coplanar diagonals are internal seams, but a shared edge between
	// non-coplanar triangles is a real ridge and must stay collidable.
	PhysicsWorld ridge_world;
	Vec3f[] ridge_verts = {
		Vec3f(0, 2, -1), Vec3f(0, 2, 1),
		Vec3f(-1, 0, 0), Vec3f(1, 0, 0)
	};
	uint16[] ridge_indices = { 0, 1, 2, 0, 1, 3 };
	ridge_world.AddTerrain(ridge_verts, ridge_indices, PHYS_LAYER_WORLD);
	t.Check(!ridge_world.GetTerrain(0).shared_edges[0]
		&& !ridge_world.GetTerrain(0).shared_edges[3],
		"a non-coplanar terrain ridge is not an internal seam");
	Vec3f[] flat_ridge_verts = {
		Vec3f(-4, 2, -4), Vec3f(4, 2, -4),
		Vec3f(-4, 2, 4), Vec3f(4, 2, 4)
	};
	uint16[] flat_ridge_indices = { 0, 2, 1, 1, 2, 3 };
	PhysicsWorld flat_ridge_world;
	flat_ridge_world.AddTerrain(flat_ridge_verts, flat_ridge_indices,
		PHYS_LAYER_WORLD);
	t.Check(flat_ridge_world.GetTerrain(0).shared_edges[1]
		&& flat_ridge_world.GetTerrain(0).shared_edges[3],
		"a coplanar terrain diagonal remains an internal seam");
	PhysicsMoveResult flat_overlap = flat_ridge_world.MoveActor(
		Vec3f(0.0f, 2.0f + actor_half.y - 0.0005f, 0.0f),
		Vec3f(2.0f, 0.0f, 0.0f), actor_half, 1.0f / 30.0f,
		PHYS_LAYER_WORLD);
	t.Check(flat_overlap.grounded && flat_overlap.position.x > 0.0f
		&& !flat_ridge_world.OverlapsWorld(flat_overlap.position, actor_half,
			PHYS_LAYER_WORLD),
		"flat terrain depenetrates a starting box while allowing tangential motion");
	PhysicsMoveResult ridge = ridge_world.MoveActor(Vec3f(0, 3, 0),
		Vec3f(0, -2, 0), Vec3f(0.2f, 0.2f, 0.2f), 1.0f,
		PHYS_LAYER_WORLD);
	t.Check(ridge.position.y > 2.0f
		&& !ridge_world.OverlapsWorld(ridge.position,
			Vec3f(0.2f, 0.2f, 0.2f), PHYS_LAYER_WORLD),
		"a falling box cannot pass through a non-coplanar terrain ridge");
	PhysicsMoveResult box_rest = box_overlap_world.MoveActor(
		Vec3f(0.75f, 1.0f + actor_half.y, 0.0f), Vec3f(0.0f, 0.0f, 0.0f),
		actor_half, 1.0f / 30.0f, PHYS_LAYER_WORLD);
	t.Check(box_rest.grounded
		&& Maths::Abs(box_rest.position.y - 1.0f - actor_half.y) < 0.0001f,
		"a resting actor with zero velocity is still grounded");

	float corner_t;
	Vec3f corner_normal;
	bool corner_overlap = false;
	bool corner_hit = PhysicsSweepBox(Vec3f(-0.5f, 1.95f, 1.5f),
		Vec3f(0.1666667f, -0.1111111f, 0.0f), actor_half,
		AABB(Vec3f(0, 0, 0), Vec3f(3, 1, 3)), corner_t, corner_normal,
		corner_overlap);
	t.Check(corner_hit && Maths::Abs(corner_t - 0.9f) < 0.0001f
		&& corner_normal.y > 0.5f, "a box corner prefers the top contact");
}

void RunBoxGridSelfTests(SelfTestRunner@ t)
{
	// The box grid must return the same colliders in the same (sorted) order
	// as the old scans. Include touching boundaries, mixed layers, a long box
	// reaching across many cells, and an empty query outside the union.
	PhysicsWorld grid_world;
	AABB[] grid_boxes = {
		AABB(Vec3f(-30, -2, -2), Vec3f(-26, 2, 2)),
		AABB(Vec3f(-24, 0, -1), Vec3f(24, 1, 1)),
		AABB(Vec3f(-5, -1, -5), Vec3f(5, 1, 5)),
		AABB(Vec3f(0.25f, 0.5f, 0.25f), Vec3f(0.75f, 3, 0.75f)),
		AABB(Vec3f(10, 2, 10), Vec3f(11, 3, 11)),
		AABB(Vec3f(-1, 0, 20), Vec3f(1, 1.5f, 22)),
		AABB(Vec3f(29, -5, -1), Vec3f(31, 5, 1)),
		AABB(Vec3f(3.99f, -0.5f, 3.99f), Vec3f(4.01f, 0.5f, 4.01f))
	};
	u16[] grid_layers = {
		PHYS_LAYER_WORLD, PHYS_LAYER_WORLD, PHYS_LAYER_WORLD,
		PHYS_LAYER_TRIGGER, PHYS_LAYER_WORLD, PHYS_LAYER_WORLD,
		PHYS_LAYER_WORLD, PHYS_LAYER_WORLD
	};
	int[] grid_added_ids;
	for (uint i = 0; i < grid_boxes.size(); i++)
		grid_added_ids.insertLast(grid_world.AddBox(grid_boxes[i],
			grid_layers[i]));
	AABB[] grid_queries = {
		AABB(Vec3f(-6, -2, -6), Vec3f(6, 2, 6)),
		AABB(Vec3f(-40, -10, -30), Vec3f(40, 10, 30)),
		AABB(Vec3f(23, 0.5f, -2), Vec3f(25, 0.5f, 2)),
		AABB(Vec3f(3.99f, 0.0001f, 3.99f), Vec3f(4.01f, 0.0001f, 4.01f)),
		AABB(Vec3f(99, 99, 99), Vec3f(100, 100, 100)),
		AABB(Vec3f(-5, -1, -5), Vec3f(5, 1, 5)),
		AABB(Vec3f(24, 1, 1), Vec3f(24, 1, 1))
	};
	u16[] grid_masks = {
		PHYS_LAYER_ALL, PHYS_LAYER_ALL, PHYS_LAYER_ALL, PHYS_LAYER_WORLD,
		PHYS_LAYER_ALL, PHYS_LAYER_TRIGGER, PHYS_LAYER_WORLD
	};
	bool grid_matches = true;
	bool grid_overlap_matches = true;
	int grid_result_count = 0;
	for (uint q = 0; q < grid_queries.size(); q++)
	{
		int[] got = grid_world.QueryAABB(grid_queries[q], grid_masks[q]);
		int[] expected;
		int expected_overlap = -1;
		for (uint i = 0; i < grid_world.BoxCount(); i++)
		{
			PhysicsBox@ box = grid_world.GetBox(i);
			if ((box.layer & grid_masks[q]) == 0) continue;
			AABB query = grid_queries[q];
			if (box.box.max.x >= query.min.x && box.box.min.x <= query.max.x
				&& box.box.max.y >= query.min.y && box.box.min.y <= query.max.y
				&& box.box.max.z >= query.min.z && box.box.min.z <= query.max.z)
			{
				expected.insertLast(box.id);
				if (expected_overlap < 0) expected_overlap = box.id;
			}
		}
		if (got.size() != expected.size()) grid_matches = false;
		else
		{
			for (uint i = 0; i < got.size(); i++)
				if (got[i] != expected[i]) grid_matches = false;
		}
		grid_result_count += expected.size();
		int overlap_id = 0;
		bool overlap_hit = grid_world.OverlapAABB(grid_queries[q],
			overlap_id, grid_masks[q]);
		if (overlap_hit != (expected_overlap >= 0)
			|| (overlap_hit && overlap_id != expected_overlap))
			grid_overlap_matches = false;
	}
	t.Check(grid_matches && grid_result_count > 0,
		"box grid queries match sorted scans");
	t.Check(grid_overlap_matches,
		"box grid overlap matches sorted scans");

	// Invalidating geometry must rebuild the grid: remove the long box, add a
	// new box that sorts before the survivors, and compare the whole extent.
	grid_world.RemoveBox(grid_added_ids[1]);
	grid_world.AddBox(AABB(Vec3f(-28, -4, -3), Vec3f(-20, 5, 3)),
		PHYS_LAYER_WORLD);
	int[] rebuilt = grid_world.QueryAABB(grid_queries[1], PHYS_LAYER_ALL);
	int[] rebuilt_expected;
	for (uint i = 0; i < grid_world.BoxCount(); i++)
	{
		PhysicsBox@ box = grid_world.GetBox(i);
		AABB query = grid_queries[1];
		if (box.box.max.x >= query.min.x && box.box.min.x <= query.max.x
			&& box.box.max.y >= query.min.y && box.box.min.y <= query.max.y
			&& box.box.max.z >= query.min.z && box.box.min.z <= query.max.z)
			rebuilt_expected.insertLast(box.id);
	}
	bool rebuilt_matches = rebuilt.size() == rebuilt_expected.size();
	if (rebuilt_matches)
	{
		for (uint i = 0; i < rebuilt.size(); i++)
			if (rebuilt[i] != rebuilt_expected[i]) rebuilt_matches = false;
	}
	t.Check(rebuilt_matches, "box grid rebuilds after add and remove");

	// A single remote box can make the world-wide uniform grid much wider.
	// The cell budget must shrink its resolution rather than iterate forever.
	PhysicsWorld wide_grid_world;
	int wide_near_id = wide_grid_world.AddBox(
		AABB(Vec3f(-1, -1, -1), Vec3f(1, 1, 1)), PHYS_LAYER_WORLD);
	wide_grid_world.AddBox(
		AABB(Vec3f(4000, 4000, 4000), Vec3f(4001, 4001, 4001)),
		PHYS_LAYER_WORLD);
	int[] wide_hits = wide_grid_world.QueryAABB(
		AABB(Vec3f(-2, -2, -2), Vec3f(2, 2, 2)), PHYS_LAYER_WORLD);
	t.Check(wide_hits.size() == 1 && wide_hits[0] == wide_near_id,
		"box grid stays bounded when one box is far from the others");
}

void RunTerrainRaySelfTests(SelfTestRunner@ t)
{
	// Terrain raycasts use a projected XZ walk but must match the old
	// all-triangle scan exactly, including cell-boundary and corner rays.
	PhysicsWorld terrain_grid_world;
	Vec3f[] terrain_grid_vertices;
	const int terrain_grid_side = 8;
	for (int iz = 0; iz < terrain_grid_side; iz++)
	{
		for (int ix = 0; ix < terrain_grid_side; ix++)
		{
			float x = float(ix - 3) * 4.0f;
			float z = float(iz - 3) * 4.0f;
			float y = 1.25f + float(ix) * 0.18f
				+ float((ix * 3 + iz * 5) % 7) * 0.21f
				- float((ix + iz * 2) % 3) * 0.09f;
			terrain_grid_vertices.insertLast(Vec3f(x, y, z));
		}
	}
	uint16[] terrain_grid_indices;
	for (int iz = 0; iz < terrain_grid_side - 1; iz++)
	{
		for (int ix = 0; ix < terrain_grid_side - 1; ix++)
		{
			int a = iz * terrain_grid_side + ix;
			int b = a + 1;
			int c = a + terrain_grid_side;
			int d = c + 1;
			if ((ix + iz) % 2 == 0)
			{
				terrain_grid_indices.insertLast(uint16(a));
				terrain_grid_indices.insertLast(uint16(c));
				terrain_grid_indices.insertLast(uint16(b));
				terrain_grid_indices.insertLast(uint16(b));
				terrain_grid_indices.insertLast(uint16(c));
				terrain_grid_indices.insertLast(uint16(d));
			}
			else
			{
				terrain_grid_indices.insertLast(uint16(a));
				terrain_grid_indices.insertLast(uint16(c));
				terrain_grid_indices.insertLast(uint16(d));
				terrain_grid_indices.insertLast(uint16(a));
				terrain_grid_indices.insertLast(uint16(d));
				terrain_grid_indices.insertLast(uint16(b));
			}
		}
	}
	int terrain_grid_id = terrain_grid_world.AddTerrain(
		terrain_grid_vertices, terrain_grid_indices, PHYS_LAYER_WORLD);
	PhysicsTerrain@ terrain_grid = terrain_grid_world.GetTerrain(0);
	Vec3f[] ray_starts = {
		Vec3f(0, 10, 0), Vec3f(0.01f, -10, 0.01f),
		Vec3f(0, 8, -20), Vec3f(-20, 8, 0),
		Vec3f(-20, 10, -20), Vec3f(30, 8, 30),
		Vec3f(0, 4, 0), Vec3f(-20, 6, 4), Vec3f(4, 6, -20)
	};
	Vec3f[] ray_ends = {
		Vec3f(0, -10, 0), Vec3f(0.01f, 20, 0.01f),
		Vec3f(0, 0, 20), Vec3f(20, 0, 0),
		Vec3f(20, -5, 20), Vec3f(40, 8, 40),
		Vec3f(0, 4, 0), Vec3f(20, 0, 4), Vec3f(4, 0, 20)
	};
	uint ray_state = 1;
	for (int r = 0; r < 180; r++)
	{
		ray_state = ray_state * 1664525 + 1013904223;
		float sx = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 44.0f - 22.0f;
		ray_state = ray_state * 1664525 + 1013904223;
		float sy = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 22.0f - 4.0f;
		ray_state = ray_state * 1664525 + 1013904223;
		float sz = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 44.0f - 22.0f;
		ray_state = ray_state * 1664525 + 1013904223;
		float ex = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 44.0f - 22.0f;
		ray_state = ray_state * 1664525 + 1013904223;
		float ey = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 22.0f - 4.0f;
		ray_state = ray_state * 1664525 + 1013904223;
		float ez = float(int((ray_state >> 20) & 4095)) / 4095.0f
			* 44.0f - 22.0f;
		ray_starts.insertLast(Vec3f(sx, sy, sz));
		ray_ends.insertLast(Vec3f(ex, ey, ez));
	}
	int ray_matches = 0;
	int ray_hits = 0;
	for (uint r = 0; r < ray_starts.size(); r++)
	{
		float fast_t = 0.0f, brute_t = 0.0f;
		Vec3f fast_normal, brute_normal;
		bool fast_hit = terrain_grid.Raycast(ray_starts[r], ray_ends[r],
			fast_t, fast_normal);
		bool brute_hit = SelfTestTerrainRayBrute(terrain_grid, ray_starts[r],
			ray_ends[r], brute_t, brute_normal);
		bool same = fast_hit == brute_hit;
		if (same && fast_hit)
		{
			ray_hits++;
			same = Maths::Abs(fast_t - brute_t) < 0.00001f
				&& PhysDot(fast_normal, brute_normal) > 0.9999f;
		}
		if (same) ray_matches++;
	}
	t.Check(terrain_grid_id > 0 && ray_matches == int(ray_starts.size()),
		"terrain ray buckets match brute force");
	t.Check(ray_hits > 10, "terrain ray bucket test exercises hits");
}

void RunRigidBodySelfTests(SelfTestRunner@ t)
{
	// The cube renderer feeds this row-vector matrix straight to KAG. Check
	// its layout against the quaternion's own vector transform so a later
	// transposition cannot silently draw every rigid body upside-down.
	Quaternion matrix_turn = QuatFromAngleAxis(1.234f,
		Vec3f(0.6f, -0.8f, 0.0f));
	float[] matrix_values;
	matrix_values.resize(16);
	matrix_turn.getMatrix(matrix_values);
	Vec3f matrix_point(0.37f, -0.52f, 0.76f);
	Vec3f matrix_rotated(
		matrix_point.x * matrix_values[0] + matrix_point.y * matrix_values[4]
			+ matrix_point.z * matrix_values[8],
		matrix_point.x * matrix_values[1] + matrix_point.y * matrix_values[5]
			+ matrix_point.z * matrix_values[9],
		matrix_point.x * matrix_values[2] + matrix_point.y * matrix_values[6]
			+ matrix_point.z * matrix_values[10]);
	t.Check((matrix_rotated - matrix_turn.opMul(matrix_point)).Length()
			< 0.0001f,
		"quaternion matrix layout rotates vectors in the cube renderer's space");

	PhysicsWorld flat_world;
	flat_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ resting = flat_world.AddRigidBody(
		Vec3f(0.0f, 2.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
	for (int i = 0; i < 120; i++) flat_world.Step(1.0f / 30.0f);
	t.Check(resting.grounded
		&& Maths::Abs(resting.position.y - 1.5f) < 0.03f
		&& resting.velocity.Length() < 0.12f
		&& resting.angular_velocity.Length() < 0.2f,
		"rigid box falls and settles flat on a static box");

	// A box dropped at an angle has to make contact through a corner and
	// acquire angular velocity from that off-centre impulse.
	PhysicsWorld tipped_world;
	tipped_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	Quaternion tilted = QuatFromAngleAxis(0.35f, Vec3f(0.0f, 0.0f, 1.0f));
	PhysicsRigidBody@ tipped = tipped_world.AddRigidBody(
		Vec3f(0.0f, 2.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f), tilted, 1.0f);
	float peak_spin = 0.0f;
	for (int i = 0; i < 150; i++)
	{
		tipped_world.Step(1.0f / 30.0f);
		peak_spin = Maths::Max(peak_spin, tipped.angular_velocity.Length());
	}
	Vec3f up_axis = tipped.orientation.opMul(Vec3f(0.0f, 1.0f, 0.0f));
	t.Check(peak_spin > 0.2f
		&& Maths::Abs(up_axis.y) > 0.995f
		&& tipped.position.y > 1.35f && tipped.position.y < 1.6f,
		"an off-centre landing produces rotation and settles on a face");

	// A corner impulse must couple through the inverse inertia tensor, not
	// merely add to a free angular velocity independently of the hit point.
	PhysicsWorld inertia_world;
	inertia_world.gravity = Vec3f(0.0f, 0.0f, 0.0f);
	PhysicsRigidBody@ inertia_body = inertia_world.AddRigidBody(
		Vec3f(0.0f, 0.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 2.0f);
	RigidApplyImpulse(inertia_body, Vec3f(0.0f, 0.0f, 1.0f),
		Vec3f(0.5f, 0.0f, 0.0f));
	t.Check(inertia_body.velocity.z > 0.0f
		&& inertia_body.velocity.z < 1.0f
		&& inertia_body.angular_velocity.y < -0.1f
		&& Maths::Abs(inertia_body.angular_velocity.x) < 0.001f
		&& Maths::Abs(inertia_body.angular_velocity.z) < 0.001f,
		"rigid-body corner impulse uses mass and inverse inertia");

	// A horizontal impact turns into torque at floor level; friction should
	// slow the slide and can tip the box, but no corner may pass through the
	// wall or floor.
	PhysicsWorld wall_world;
	wall_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	wall_world.AddBox(AABB(Vec3f(3.0f, 1.0f, -4.0f),
		Vec3f(4.0f, 5.0f, 4.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ slider = wall_world.AddRigidBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
	slider.velocity.x = 8.0f;
	bool stayed_clear = true;
	for (int i = 0; i < 120; i++)
	{
		wall_world.Step(1.0f / 30.0f);
		if (slider.position.x > 2.55f || slider.position.y < 1.35f)
			stayed_clear = false;
	}
	t.Check(stayed_clear && slider.velocity.x < 0.5f,
		"a rigid box collides with a wall without tunnelling");

	// Terrain takes a separate contact path from boxes; a tumbling box must
	// still find the actual triangle surface and come to rest above it.
	PhysicsWorld terrain_world;
	Vec3f[] terrain_verts = {
		Vec3f(-8.0f, 1.0f, -8.0f), Vec3f(8.0f, 1.0f, -8.0f),
		Vec3f(-8.0f, 1.0f, 8.0f), Vec3f(8.0f, 1.0f, 8.0f)
	};
	uint16[] terrain_indices = { 0, 2, 1, 1, 2, 3 };
	terrain_world.AddTerrain(terrain_verts, terrain_indices,
		PHYS_LAYER_WORLD);
	PhysicsRigidBody@ terrain_body = terrain_world.AddRigidBody(
		Vec3f(0.0f, 2.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
	for (int i = 0; i < 120; i++) terrain_world.Step(1.0f / 30.0f);
	t.Check(terrain_body.position.y > 1.35f
		&& terrain_body.position.y < 1.65f
		&& terrain_body.velocity.Length() < 0.15f,
		"rigid box lands on triangle terrain");

	PhysicsWorld pair_world;
	PhysicsRigidBody@ pair_a = pair_world.AddRigidBody(
		Vec3f(-0.45f, 5.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	PhysicsRigidBody@ pair_b = pair_world.AddRigidBody(
		Vec3f(0.45f, 5.0f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	for (int i = 0; i < 45; i++) pair_world.Step(1.0f / 30.0f);
	t.Check(pair_b.position.x - pair_a.position.x > 0.96f
		&& pair_a.position.x < -0.47f
		&& pair_b.position.x > 0.47f
		&& pair_a.velocity.Length() < 100.0f
		&& pair_b.velocity.Length() < 100.0f,
		"overlapping rigid boxes separate under OBB-OBB contact");

	PhysicsWorld mixed_world;
	mixed_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsBody@ test_cube = mixed_world.AddBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	PhysicsRigidBody@ pusher = mixed_world.AddRigidBody(
		Vec3f(-1.2f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	pusher.velocity.x = 6.0f;
	for (int i = 0; i < 30; i++) mixed_world.Step(1.0f / 30.0f);
	t.Check(test_cube.position.x > 0.05f
		&& test_cube.position.x < 4.0f
		&& pusher.position.x < test_cube.position.x - 0.9f,
		"a rigid cube pushes an AABB test cube and stays behind it");

	// Regression: a symmetric stack must not rock on sequentially solved face
	// corners, and the bottom pair reaction must not push its base through
	// the floor. Eight layers also cover support propagation up the stack.
	PhysicsWorld stack_world;
	stack_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	u16 rigid_layers = PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR;
	PhysicsRigidBody@[] stack_boxes;
	// Insert upper boxes first so support must propagate independently of
	// body creation order rather than relying on bottom-up iteration.
	for (int i = 7; i >= 0; i--)
	{
		PhysicsRigidBody@ stacked = stack_world.AddRigidBody(
			Vec3f(0.0f, 1.5f + float(i), 0.0f),
			Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
			PHYS_LAYER_ACTOR, rigid_layers);
		stack_boxes.insertLast(stacked);
	}
	for (int i = 0; i < 120; i++)
		stack_world.Step(1.0f / 30.0f);
	bool stack_ok = true;
	Vec3f stack_up(0.0f, 1.0f, 0.0f);
	for (uint i = 0; i < stack_boxes.size(); i++)
	{
		PhysicsRigidBody@ box = stack_boxes[i];
		if (Maths::Abs(box.position.y - (1.5f + float(7 - int(i)))) >= 0.06f
			|| Maths::Abs(box.position.x) >= 0.1f
			|| box.velocity.Length() >= 0.15f
			|| Maths::Abs(box.orientation.opMul(stack_up).y) < 0.999f)
			stack_ok = false;
	}
	t.Check(stack_ok,
		"an eight-box rigid stack stays upright on a static floor");

	// The supporting contact must extend to the table's edge. Contained cube
	// corners alone all sit on the near side for this placement and produce a
	// false tipping torque even though three quarters of the base is supported.
	bool edge_support_ok = true;
	float[] edge_centres = { 0.25f, 0.45f, -0.25f, -0.45f };
	for (uint i = 0; i < edge_centres.size(); i++)
	{
		float start_x = edge_centres[i];
		PhysicsWorld edge_support_world;
		edge_support_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
			Vec3f(0.5f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
		PhysicsRigidBody@ supported = edge_support_world.AddRigidBody(
			Vec3f(start_x, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
			Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
		for (int step = 0; step < 120; step++)
			edge_support_world.Step(1.0f / 30.0f);
		Vec3f supported_up = supported.orientation.opMul(
			Vec3f(0.0f, 1.0f, 0.0f));
		if (Maths::Abs(supported.position.x - start_x) >= 0.02f
			|| Maths::Abs(supported.position.y - 1.5f) >= 0.02f
			|| supported_up.y < 0.999f
			|| supported.velocity.Length() >= 0.1f
			|| supported.angular_velocity.Length() >= 0.1f)
			edge_support_ok = false;
	}
	t.Check(edge_support_ok,
		"a rigid cube centred inside a table edge uses the edge as support");

	// A support reaction must not glue an unsupported centre of mass in place.
	// Only a quarter of this cube's base overlaps the table, so gravity about
	// the table edge has to tip it over instead of holding it upright.
	PhysicsWorld overhang_world;
	overhang_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(0.5f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ overhang = overhang_world.AddRigidBody(
		Vec3f(0.75f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f);
	float overhang_spin = 0.0f;
	for (int i = 0; i < 120; i++)
	{
		overhang_world.Step(1.0f / 30.0f);
		overhang_spin = Maths::Max(overhang_spin,
			overhang.angular_velocity.Length());
	}
	Vec3f overhang_up = overhang.orientation.opMul(
		Vec3f(0.0f, 1.0f, 0.0f));
	t.Check(overhang_spin > 0.5f && overhang_up.y < 0.9f
		&& overhang.position.y < 1.35f,
		"a cube with most of its mass over a table edge tips and falls");

	// The same torque must come from a rigid neighbour, not just static
	// geometry. The upper cube's centre is past the lower cube's edge, so it
	// cannot be held flat by an upright-stack shortcut.
	PhysicsWorld rigged_overhang_world;
	rigged_overhang_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ base_cube = rigged_overhang_world.AddRigidBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 20; i++)
		rigged_overhang_world.Step(1.0f / 30.0f);
	PhysicsRigidBody@ hanging_cube = rigged_overhang_world.AddRigidBody(
		Vec3f(0.75f, 2.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	float hanging_spin = 0.0f;
	for (int i = 0; i < 120; i++)
	{
		rigged_overhang_world.Step(1.0f / 30.0f);
		hanging_spin = Maths::Max(hanging_spin,
			hanging_cube.angular_velocity.Length());
	}
	Vec3f hanging_up = hanging_cube.orientation.opMul(
		Vec3f(0.0f, 1.0f, 0.0f));
	t.Check(hanging_spin > 0.5f && hanging_up.y < 0.9f
		&& hanging_cube.position.y < 2.35f,
		"an overhanging rigid cube tips off another rigid cube");

	// Regression: slightly turned and offset boxes must settle on one another,
	// not rock on corner impulses until they walk off the lower cube.
	PhysicsWorld resting_pair_world;
	resting_pair_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ resting_base = resting_pair_world.AddRigidBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 30; i++)
		resting_pair_world.Step(1.0f / 30.0f);
	Quaternion resting_turn = QuatFromAngleAxis(0.22f,
		Vec3f(0.0f, 1.0f, 0.0f))
		* QuatFromAngleAxis(0.10f, Vec3f(1.0f, 0.0f, 0.0f));
	PhysicsRigidBody@ resting_top = resting_pair_world.AddRigidBody(
		Vec3f(0.22f, 2.7f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		resting_turn, 1.0f, PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 180; i++)
		resting_pair_world.Step(1.0f / 30.0f);
	t.Check(Maths::Abs(resting_base.position.y - 1.5f) < 0.05f
		&& resting_base.velocity.Length() < 0.15f
		&& resting_top.position.y > 2.41f
		&& resting_top.position.y < 2.59f
		&& resting_top.velocity.Length() < 0.15f
		&& resting_top.angular_velocity.Length() < 0.2f,
		"a slightly turned rigid cube settles on the rigid cube below");

	// Regression: a supported dynamic AABB body must not be pushed into the
	// floor a fraction of a depth on every rigid substep.
	PhysicsWorld supported_aabb_world;
	supported_aabb_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsBody@ supporting_aabb = supported_aabb_world.AddBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 30; i++)
		supported_aabb_world.Step(1.0f / 30.0f);
	PhysicsRigidBody@ above_aabb = supported_aabb_world.AddRigidBody(
		Vec3f(0.10f, 2.7f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	float lowest_aabb_y = supporting_aabb.position.y;
	for (int i = 0; i < 180; i++)
	{
		supported_aabb_world.Step(1.0f / 30.0f);
		lowest_aabb_y = Maths::Min(lowest_aabb_y,
			supporting_aabb.position.y);
	}
	t.Check(lowest_aabb_y > 1.48f
		&& Maths::Abs(supporting_aabb.position.y - 1.5f) < 0.03f
		&& supporting_aabb.velocity.Length() < 0.15f
		&& Maths::Abs(above_aabb.position.y - 2.5f) < 0.05f
		&& above_aabb.velocity.Length() < 0.15f,
		"a rigid cube rests on a dynamic AABB without sinking it into the floor");

	// The rigids must not acquire a tipping torque from the single point that
	// used to represent a whole face against a dynamic AABB.
	PhysicsWorld aabb_support_world;
	aabb_support_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsBody@ offset_support = aabb_support_world.AddBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 30; i++)
		aabb_support_world.Step(1.0f / 30.0f);
	PhysicsRigidBody@ offset_top = aabb_support_world.AddRigidBody(
		Vec3f(0.14f, 2.7f, 0.10f), Vec3f(0.5f, 0.5f, 0.5f),
		QuatFromAngleAxis(0.18f, Vec3f(0.0f, 1.0f, 0.0f))
			* QuatFromAngleAxis(0.08f, Vec3f(1.0f, 0.0f, 0.0f))
			* QuatFromAngleAxis(0.05f, Vec3f(0.0f, 0.0f, 1.0f)), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 300; i++)
		aabb_support_world.Step(1.0f / 30.0f);
	Vec3f offset_top_up = offset_top.orientation.opMul(
		Vec3f(0.0f, 1.0f, 0.0f));
	t.Check(Maths::Abs(offset_top.position.x - 0.14f) < 0.08f
		&& Maths::Abs(offset_top.position.z - 0.10f) < 0.08f
		&& offset_top.position.y > 2.41f
		&& offset_top_up.y > 0.985f
		&& offset_top.angular_velocity.Length() < 0.08f
		&& offset_top.velocity.Length() < 0.15f
		&& Maths::Abs(offset_support.position.y - 1.5f) < 0.03f,
		"an offset rigid cube stays upright on a dynamic AABB");

	// The AABB does not rotate, so it must be held by the full support face
	// instead of sliding away from the single contact below its centre.
	PhysicsWorld rigid_support_world;
	rigid_support_world.AddBox(AABB(Vec3f(-8.0f, 0.0f, -8.0f),
		Vec3f(8.0f, 1.0f, 8.0f)), PHYS_LAYER_WORLD);
	PhysicsRigidBody@ floor_rigid = rigid_support_world.AddRigidBody(
		Vec3f(0.0f, 1.5f, 0.0f), Vec3f(0.5f, 0.5f, 0.5f),
		Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f,
		PHYS_LAYER_ACTOR, rigid_layers);
	for (int i = 0; i < 30; i++)
		rigid_support_world.Step(1.0f / 30.0f);
	floor_rigid.orientation = QuatFromAngleAxis(0.08f,
		Vec3f(1.0f, 0.0f, 0.0f));
	PhysicsBody@ supported_offset = rigid_support_world.AddBody(
		Vec3f(0.12f, 2.535f, 0.08f), Vec3f(0.5f, 0.5f, 0.5f),
		PHYS_LAYER_ACTOR, rigid_layers);
	supported_offset.velocity = Vec3f(0.15f, 0.0f, 0.08f);
	for (int i = 0; i < 300; i++)
		rigid_support_world.Step(1.0f / 30.0f);
	Vec3f floor_rigid_up = floor_rigid.orientation.opMul(
		Vec3f(0.0f, 1.0f, 0.0f));
	t.Check(Maths::Abs(supported_offset.position.x - 0.12f) < 0.08f
		&& Maths::Abs(supported_offset.position.z - 0.08f) < 0.08f
		&& Maths::Abs(supported_offset.position.y - 2.5f) < 0.06f
		&& supported_offset.velocity.Length() < 0.15f
		&& floor_rigid_up.y > 0.985f
		&& floor_rigid.angular_velocity.Length() < 0.08f
		&& Maths::Abs(floor_rigid.position.y - 1.5f) < 0.03f,
		"an offset dynamic AABB stays supported by a rigid cube");

}

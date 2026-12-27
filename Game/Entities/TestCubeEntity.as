
// Dynamic test object. The server owns a PhysicsBody and advances it with
// PhysicsWorld::Step before copying its position into the replicated transform.
// Clients receive and interpolate that transform like any other entity.

const float TEST_CUBE_HALF_EXTENT = 0.5f;
const float TEST_CUBE_AIR_DRAG = 0.25f;
const float TEST_CUBE_SLIDING_DRAG = 4.0f;
const int TEST_CUBE_SPAWN_COUNT = 8;

class TestCubeEntity : Entity, Pickupable, Pushable
{
	PhysicsBody@ body;

	void Begin(Vec3f position)
	{
		BeginInWorld(GetPhysics(), position);
	}

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position)
	{
		if (physics is null) return;
		SetPosition(position);
		@body = physics.AddBody(position,
			Vec3f(TEST_CUBE_HALF_EXTENT, TEST_CUBE_HALF_EXTENT,
				TEST_CUBE_HALF_EXTENT),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		if (body is null) return;
		body.air_drag = TEST_CUBE_AIR_DRAG;
		body.sliding_drag = TEST_CUBE_SLIDING_DRAG;
		// These cubes can be released at the 24 m/s carry cap. Use the
		// engine's substepped dynamic path rather than a single 30 Hz move.
		body.SetBullet(true);
	}

	void TickServer()
	{
		if (body is null) return;
		SetPosition(body.position);
	}

	PhysicsBody@ GetPickupBody()
	{
		return body;
	}

	PhysicsBody@ GetPushBody()
	{
		return body;
	}

	void Render(float render_tick)
	{
		DrawCube(GetRenderPosition(render_tick),
			Vec3f(TEST_CUBE_HALF_EXTENT * 2.0f,
				TEST_CUBE_HALF_EXTENT * 2.0f,
				TEST_CUBE_HALF_EXTENT * 2.0f),
			GetRenderRotation(render_tick).y, SColor(0xff35d7ff));
	}
}

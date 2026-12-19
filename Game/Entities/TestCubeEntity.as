
// Dynamic test object. The server owns a PhysicsBody and advances it with
// PhysicsWorld::Step before copying its position into the replicated transform.
// Clients receive and interpolate that transform like any other entity.

const float TEST_CUBE_HALF_EXTENT = 0.5f;

class TestCubeEntity : Entity
{
	PhysicsBody@ body;

	TestCubeEntity() {}

	void Begin(Vec3f position)
	{
		SetPosition(position);
		@body = GetPhysics().AddBody(position,
			Vec3f(TEST_CUBE_HALF_EXTENT, TEST_CUBE_HALF_EXTENT,
				TEST_CUBE_HALF_EXTENT),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	}

	void TickServer()
	{
		if (body is null) return;
		SetPosition(body.position);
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

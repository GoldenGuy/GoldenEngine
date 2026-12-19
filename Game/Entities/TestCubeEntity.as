
// Dynamic test object. The server owns a PhysicsBody and advances it with
// PhysicsWorld::Step before copying its position into the replicated transform.
// Clients receive and interpolate that transform like any other entity.

const float TEST_CUBE_HALF_EXTENT = 0.5f;
const float TEST_CUBE_PICKUP_RANGE = 3.5f;
const float TEST_CUBE_CARRY_DISTANCE = 1.65f;
const float TEST_CUBE_MIN_CARRY_DISTANCE = 0.55f;
const float TEST_CUBE_AIR_DRAG = 0.25f;
const float TEST_CUBE_SLIDING_DRAG = 4.0f;
const float TEST_CUBE_MAX_CARRY_SPEED = 24.0f;
const float TEST_CUBE_BULLET_PUSH = 4.0f;
const int TEST_CUBE_SPAWN_COUNT = 8;

class TestCubeEntity : Entity
{
	PhysicsBody@ body;
	NetU16@ carried_by;

	TestCubeEntity()
	{
		@carried_by = NetU16("carried_by");
		AddField(carried_by);
		carried_by.Set(GE_NULL_ID);
	}

	void Begin(Vec3f position)
	{
		SetPosition(position);
		@body = GetPhysics().AddBody(position,
			Vec3f(TEST_CUBE_HALF_EXTENT, TEST_CUBE_HALF_EXTENT,
				TEST_CUBE_HALF_EXTENT),
			PHYS_LAYER_ACTOR, PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		body.air_drag = TEST_CUBE_AIR_DRAG;
		body.sliding_drag = TEST_CUBE_SLIDING_DRAG;
	}

	void TickServer()
	{
		if (body is null) return;
		SetPosition(body.position);
	}

	Vec3f CarryPosition(PlayerEntity@ player)
	{
		Vec3f forward = PlayerAimDirection(player.GetRotation());
		Vec3f origin = PlayerEyePosition(player.GetPosition());
		float distance = TEST_CUBE_CARRY_DISTANCE;

		PhysicsHit@ wall = GetPhysics().Raycast(origin,
			origin + forward * distance, PHYS_LAYER_WORLD);
		if (wall !is null && wall.hit)
			distance = Maths::Max(TEST_CUBE_MIN_CARRY_DISTANCE,
				wall.distance - TEST_CUBE_HALF_EXTENT - 0.05f);

		Vec3f position = origin + forward * distance;
		Vec3f half(TEST_CUBE_HALF_EXTENT, TEST_CUBE_HALF_EXTENT,
			TEST_CUBE_HALF_EXTENT);
		if (GetPhysics().OverlapsWorld(position, half, PHYS_LAYER_WORLD))
		{
			// Looking at the floor can put the nominal carry point inside it.
			// Retreat along the view ray to the nearest clear point instead
			// of snapping the cube back to the player's centre.
			float clear = Maths::Min(distance, TEST_CUBE_MIN_CARRY_DISTANCE);
			if (!GetPhysics().OverlapsWorld(origin + forward * clear, half,
				PHYS_LAYER_WORLD))
			{
				float blocked = distance;
				for (int i = 0; i < 10; i++)
				{
					float middle = (clear + blocked) * 0.5f;
					if (GetPhysics().OverlapsWorld(origin + forward * middle,
						half, PHYS_LAYER_WORLD))
						blocked = middle;
					else
						clear = middle;
				}
				position = origin + forward * clear;
			}
			else
			{
				position = player.GetPosition();
			}
		}
		return position;
	}

	void PickUp(PlayerEntity@ player)
	{
		if (body is null || player is null) return;
		carried_by.Set(player.owner_netid);
		body.active = false;
		body.grounded = false;
		Follow(player, false);
	}

	void Follow(PlayerEntity@ player, bool track_velocity = true)
	{
		if (body is null || player is null) return;
		Vec3f next = CarryPosition(player);
		if (track_velocity)
		{
			body.velocity = (next - body.position)
				* float(getTicksASecond());
			float speed = body.velocity.Length();
			if (speed > TEST_CUBE_MAX_CARRY_SPEED)
				body.velocity *= TEST_CUBE_MAX_CARRY_SPEED / speed;
		}
		else
		{
			body.velocity = Vec3f(0.0f, 0.0f, 0.0f);
		}
		body.position = next;
		body.grounded = false;
		SetPosition(body.position);
	}

	void Drop()
	{
		carried_by.Set(GE_NULL_ID);
		if (body is null) return;
		body.position = GetPosition();
		// Keep the velocity recorded by the latest carry motion. Release()
		// refreshes it for the tick that is actually being released.
		body.grounded = false;
		body.active = true;
	}

	void Release(PlayerEntity@ player)
	{
		if (body is null) return;
		if (player !is null)
		{
			Vec3f next = CarryPosition(player);
			Vec3f tracked = (next - body.position)
				* float(getTicksASecond());
			// If the player was already still this tick, keep the previous
			// tick's momentum instead of erasing it with a zero delta.
			if (tracked.Length() > 0.001f)
			{
				body.velocity = tracked;
				float speed = body.velocity.Length();
				if (speed > TEST_CUBE_MAX_CARRY_SPEED)
					body.velocity *= TEST_CUBE_MAX_CARRY_SPEED / speed;
			}
			body.position = next;
			body.grounded = false;
			SetPosition(body.position);
		}
		Drop();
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

void PushTestCube(TestCubeEntity@ cube, Vec3f direction)
{
	if (cube is null || cube.body is null) return;
	float length = direction.Length();
	if (length <= 0.000001f) return;
	direction *= 1.0f / length;
	cube.body.grounded = false;
	cube.body.velocity += direction * TEST_CUBE_BULLET_PUSH;
}

TestCubeEntity@ FindTestCubeByAim(EntityManager@ entities, PlayerEntity@ player)
{
	if (entities is null || player is null) return null;
	Vec3f origin = PlayerEyePosition(player.GetPosition());
	Vec3f direction = PlayerAimDirection(player.GetRotation());
	Vec3f end = origin + direction * TEST_CUBE_PICKUP_RANGE;

	TestCubeEntity@ best;
	float best_t = 2.0f;
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		TestCubeEntity@ cube = cast<TestCubeEntity>(all[i]);
		if (cube is null || cube.body is null || !cube.body.active
			|| cube.carried_by.Get() != GE_NULL_ID)
			continue;
		float t = 0.0f;
		Vec3f normal;
		if (!RayAABB(origin, end, cube.body.GetBounds(), t, normal))
			continue;
		if (t < best_t)
		{
			best_t = t;
			@best = cube;
		}
	}
	if (best is null) return null;

	// A wall or terrain edge in front of the cube blocks the pickup ray.
	PhysicsHit@ wall = GetPhysics().Raycast(origin, end, PHYS_LAYER_WORLD);
	if (wall !is null && wall.hit && wall.t <= best_t + 0.00001f)
		return null;
	return best;
}

void TickTestCubes(EntityManager@ entities)
{
	if (entities is null) return;
	Entity@[]@ all = entities.GetAll();

	// Carriers move or drop first. Consuming the edge here also prevents a
	// drop press from immediately picking the same cube straight back up.
	for (uint i = 0; i < all.size(); i++)
	{
		TestCubeEntity@ cube = cast<TestCubeEntity>(all[i]);
		if (cube is null || cube.body is null) continue;
		u16 carrier_id = cube.carried_by.Get();
		if (carrier_id == GE_NULL_ID) continue;

		PlayerEntity@ carrier = cast<PlayerEntity>(
			entities.GetPlayerEntity(carrier_id));
		if (carrier is null || !carrier.alive.Get())
		{
			cube.Drop();
			continue;
		}
		if (carrier.interact_pressed)
		{
			carrier.interact_pressed = false;
			cube.Release(carrier);
			continue;
		}
		cube.Follow(carrier);
	}

	for (uint i = 0; i < all.size(); i++)
	{
		PlayerEntity@ player = cast<PlayerEntity>(all[i]);
		if (player is null || !player.alive.Get()
			|| !player.interact_pressed)
			continue;
		player.interact_pressed = false;

		bool already_carrying = false;
		for (uint j = 0; j < all.size(); j++)
		{
			TestCubeEntity@ cube = cast<TestCubeEntity>(all[j]);
			if (cube !is null
				&& cube.carried_by.Get() == player.owner_netid)
			{
				already_carrying = true;
				break;
			}
		}
		if (already_carrying) continue;

		TestCubeEntity@ cube = FindTestCubeByAim(entities, player);
		if (cube !is null) cube.PickUp(player);
	}
}

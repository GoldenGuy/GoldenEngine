
// A test cube backed by a quaternion rigid body. The server simulates both
// translation and rotation; orientation is replicated through the existing
// rotation field (x/y/z of a normalized quaternion whose w is kept >= 0).

const float RIGID_CUBE_HALF_EXTENT = 0.5f;
const float RIGID_CUBE_PICKUP_RANGE = 3.5f;
const float RIGID_CUBE_CARRY_DISTANCE = 1.65f;
const float RIGID_CUBE_MIN_CARRY_DISTANCE = 0.55f;
const float RIGID_CUBE_MAX_CARRY_SPEED = 24.0f;
const int RIGID_CUBE_SPAWN_COUNT = 6;

class RigidCubeEntity : Entity
{
	PhysicsRigidBody@ body;
	NetU16@ carried_by;

	RigidCubeEntity()
	{
		@carried_by = NetU16("carried_by");
		AddField(carried_by);
		carried_by.Set(GE_NULL_ID);
	}

	void Begin(Vec3f position, Quaternion orientation)
	{
		SetPosition(position);
		orientation = RigidNormalizeQuat(orientation);
		Vec3f net_rotation(orientation.x, orientation.y, orientation.z);
		SetRotation(net_rotation);
		@body = GetPhysics().AddRigidBody(position,
			Vec3f(RIGID_CUBE_HALF_EXTENT, RIGID_CUBE_HALF_EXTENT,
				RIGID_CUBE_HALF_EXTENT), orientation,
			1.0f, PHYS_LAYER_ACTOR,
			PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
	}

	void TickServer()
	{
		if (body is null) return;
		SetPosition(body.position);
		SetRotation(Vec3f(body.orientation.x, body.orientation.y,
			body.orientation.z));
	}

	Vec3f CarryPosition(PlayerEntity@ player)
	{
		Vec3f forward = PlayerAimDirection(player.GetRotation());
		Vec3f origin = PlayerEyePosition(player.GetPosition());
		float distance = RIGID_CUBE_CARRY_DISTANCE;
		PhysicsHit@ wall = GetPhysics().Raycast(origin,
			origin + forward * distance, PHYS_LAYER_WORLD);
		if (wall !is null && wall.hit)
			distance = Maths::Max(RIGID_CUBE_MIN_CARRY_DISTANCE,
				wall.distance - RIGID_CUBE_HALF_EXTENT - 0.05f);

		Vec3f position = origin + forward * distance;
		Vec3f half(RIGID_CUBE_HALF_EXTENT, RIGID_CUBE_HALF_EXTENT,
			RIGID_CUBE_HALF_EXTENT);
		if (GetPhysics().OverlapsWorld(position, half, PHYS_LAYER_WORLD))
		{
			float clear = Maths::Min(distance, RIGID_CUBE_MIN_CARRY_DISTANCE);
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
		if (body is null || player is null || carried_by.Get() != GE_NULL_ID)
			return;
		carried_by.Set(player.owner_netid);
		body.active = false;
		body.grounded = false;
		body.velocity = Vec3f(0.0f, 0.0f, 0.0f);
		body.angular_velocity = Vec3f(0.0f, 0.0f, 0.0f);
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
			if (speed > RIGID_CUBE_MAX_CARRY_SPEED)
				body.velocity *= RIGID_CUBE_MAX_CARRY_SPEED / speed;
		}
		else
		{
			body.velocity = Vec3f(0.0f, 0.0f, 0.0f);
		}
		body.position = next;
		body.angular_velocity = Vec3f(0.0f, 0.0f, 0.0f);
		body.grounded = false;
		SetPosition(body.position);
		SetRotation(Vec3f(body.orientation.x, body.orientation.y,
			body.orientation.z));
	}

	void Drop()
	{
		carried_by.Set(GE_NULL_ID);
		if (body is null) return;
		body.position = GetPosition();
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
			if (tracked.Length() > 0.001f)
			{
				body.velocity = tracked;
				float speed = body.velocity.Length();
				if (speed > RIGID_CUBE_MAX_CARRY_SPEED)
					body.velocity *= RIGID_CUBE_MAX_CARRY_SPEED / speed;
			}
			body.position = next;
			body.grounded = false;
			SetPosition(body.position);
		}
		Drop();
	}

	Quaternion GetRenderOrientation(float render_tick)
	{
		InterpSnapshot@ a;
		InterpSnapshot@ b;
		if (FindInterpPair(render_tick, a, b))
		{
			float t = InterpAlpha(render_tick, a, b);
			return RigidQuatLerp(RigidQuatFromNet(a.rotation),
				RigidQuatFromNet(b.rotation), t);
		}
		if (has_interp && curr_tick > prev_tick)
		{
			float alpha = Clamp01((render_tick - float(prev_tick))
				/ float(curr_tick - prev_tick));
			return RigidQuatLerp(
				RigidQuatFromNet(interp_from_rotation),
				RigidQuatFromNet(rotation.Get()), alpha);
		}
		return RigidQuatFromNet(rotation.Get());
	}

	void Render(float render_tick)
	{
		DrawOrientedCube(GetRenderPosition(render_tick),
			Vec3f(RIGID_CUBE_HALF_EXTENT * 2.0f,
				RIGID_CUBE_HALF_EXTENT * 2.0f,
				RIGID_CUBE_HALF_EXTENT * 2.0f),
			GetRenderOrientation(render_tick), SColor(0xffff9a3c));
	}
}

void SpawnRigidCubes(Game@ game, LevelData@ level)
{
	Vec3f base_position(4.0f, 4.0f, 0.0f);
	if (level !is null && level.spawns.size() > 0)
		base_position = level.spawns[0] + Vec3f(3.0f, 2.5f, 3.0f);
	for (int i = 0; i < RIGID_CUBE_SPAWN_COUNT; i++)
	{
		// Keep the bodies apart: rigid cubes currently collide with static
		// world geometry, not with each other, so a vertical stack would
		// simply pass through itself.
		int column = i % 3;
		int row = i / 3;
		Vec3f offset((float(column) - 1.0f) * 1.35f, 0.0f,
			float(row) * 1.35f);
		RigidCubeEntity@ cube = RigidCubeEntity();
		cube.type = 7;
		cube.Begin(base_position + offset,
			QuatFromAngleAxis(0.18f + float(i) * 0.11f,
				Vec3f(0.0f, 0.0f, 1.0f)));
		cube.SetName("rigid_cube");
		game.entities.Add(cube);
	}
}

AABB RigidCubeBounds(PhysicsRigidBody@ body)
{
	Vec3f[] corners = RigidBodyCorners(body);
	Vec3f lo = corners[0];
	Vec3f hi = corners[0];
	for (uint i = 1; i < corners.size(); i++)
	{
		lo.x = Maths::Min(lo.x, corners[i].x);
		lo.y = Maths::Min(lo.y, corners[i].y);
		lo.z = Maths::Min(lo.z, corners[i].z);
		hi.x = Maths::Max(hi.x, corners[i].x);
		hi.y = Maths::Max(hi.y, corners[i].y);
		hi.z = Maths::Max(hi.z, corners[i].z);
	}
	return AABB(lo, hi);
}

RigidCubeEntity@ FindRigidCubeByAim(EntityManager@ entities,
	PlayerEntity@ player)
{
	if (entities is null || player is null) return null;
	Vec3f origin = PlayerEyePosition(player.GetPosition());
	Vec3f direction = PlayerAimDirection(player.GetRotation());
	Vec3f end = origin + direction * RIGID_CUBE_PICKUP_RANGE;
	RigidCubeEntity@ best;
	float best_t = 2.0f;
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		RigidCubeEntity@ cube = cast<RigidCubeEntity>(all[i]);
		if (cube is null || cube.body is null || !cube.body.active
			|| cube.carried_by.Get() != GE_NULL_ID)
			continue;
		float t = 0.0f;
		Vec3f normal;
		if (!RayAABB(origin, end, RigidCubeBounds(cube.body), t, normal))
			continue;
		if (t < best_t)
		{
			best_t = t;
			@best = cube;
		}
	}
	if (best is null) return null;
	PhysicsHit@ wall = GetPhysics().Raycast(origin, end, PHYS_LAYER_WORLD);
	if (wall !is null && wall.hit && wall.t <= best_t + 0.00001f)
		return null;
	return best;
}

void TickRigidCubes(EntityManager@ entities)
{
	if (entities is null) return;
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		RigidCubeEntity@ cube = cast<RigidCubeEntity>(all[i]);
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
		bool already_carrying = false;
		for (uint j = 0; j < all.size(); j++)
		{
			TestCubeEntity@ test_cube = cast<TestCubeEntity>(all[j]);
			if (test_cube !is null
				&& test_cube.carried_by.Get() == player.owner_netid)
				already_carrying = true;
			RigidCubeEntity@ held_rigid = cast<RigidCubeEntity>(all[j]);
			if (held_rigid !is null
				&& held_rigid.carried_by.Get() == player.owner_netid)
				already_carrying = true;
			if (already_carrying) break;
		}
		if (already_carrying) continue;
		RigidCubeEntity@ cube = FindRigidCubeByAim(entities, player);
		if (cube is null) continue;
		player.interact_pressed = false;
		cube.PickUp(player);
	}
}


// A test cube backed by a quaternion rigid body. The server simulates both
// translation and rotation; orientation is replicated through the existing
// rotation field (x/y/z of a normalized quaternion whose w is kept >= 0).

const float RIGID_CUBE_HALF_EXTENT = 0.5f;
const int RIGID_CUBE_SPAWN_COUNT = 6;

class RigidCubeEntity : Entity, Pickupable, Pushable
{
	PhysicsRigidBody@ body;

	void Begin(Vec3f position, Quaternion orientation)
	{
		BeginInWorld(GetPhysics(), position, orientation);
	}

	void BeginInWorld(PhysicsWorld@ physics, Vec3f position,
		Quaternion orientation)
	{
		if (physics is null) return;
		SetPosition(position);
		orientation = RigidNormalizeQuat(orientation);
		Vec3f net_rotation(orientation.x, orientation.y, orientation.z);
		SetRotation(net_rotation);
		@body = physics.AddRigidBody(position,
			Vec3f(RIGID_CUBE_HALF_EXTENT, RIGID_CUBE_HALF_EXTENT,
				RIGID_CUBE_HALF_EXTENT), orientation,
			1.0f, PHYS_LAYER_ACTOR,
			PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR);
		if (body is null) return;
		// Preserve the old multi-substep behaviour for fast carry releases.
		body.SetBullet(true);
	}

	void TickServer()
	{
		if (body is null) return;
		SetPosition(body.position);
		SetRotation(Vec3f(body.orientation.x, body.orientation.y,
			body.orientation.z));
	}

	PhysicsBody@ GetPickupBody()
	{
		return body;
	}

	PhysicsBody@ GetPushBody()
	{
		return body;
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
		// Spread the tilted starting bodies so they do not begin overlapping;
		// rigid-rigid contacts handle anything that converges afterwards.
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

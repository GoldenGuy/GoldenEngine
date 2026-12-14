
// A minimal first-person movement entity, used by the test game.

const u16 PLAYER_MAX_HEALTH = 100;
const float PLAYER_RESPAWN_TIME = 2.5f;

Vec3f PlayerSpawnPosition(u16 netid)
{
	// Small deterministic spread so simultaneous respawns do not stack.
	float x = float(int(netid % 5) - 2) * 2.0f;
	return Vec3f(x, 2.0f, 0.0f);
}

// Shared by the authoritative server and the predicting client, so both
// sides apply exactly the same movement/physics rules.
PhysicsMoveResult SimulatePlayerMove(Vec3f position, float vel_y, InputState input, float dt)
{
	float speed = input.Has(InputBit::sprint) ? 9.0f : 6.0f;
	float yaw = input.yaw * Maths::Pi / 180.0f;
	Vec3f forward(Maths::Sin(yaw), 0.0f, Maths::Cos(yaw));
	Vec3f right(Maths::Cos(yaw), 0.0f, -Maths::Sin(yaw));

	Vec3f move;
	if (input.Has(InputBit::forward)) move += forward;
	if (input.Has(InputBit::back))    move -= forward;
	if (input.Has(InputBit::right))   move += right;
	if (input.Has(InputBit::left))    move -= right;
	if (move.Length() > 0.0f) move.Normalize();

	Vec3f velocity(move.x * speed, vel_y, move.z * speed);
	velocity.y -= 25.0f * dt;

	Vec3f half_extents(0.35f, 0.85f, 0.35f);
	PhysicsMoveResult result = GetPhysics().MoveActor(position, velocity,
		half_extents, dt, PHYS_LAYER_WORLD);

	if (input.Has(InputBit::jump) && result.grounded)
	{
		result.velocity.y = 15.0f;
		result.grounded = false;
	}
	return result;
}

class PlayerEntity : Entity
{
	NetF32@ vel_y;
	NetBool@ grounded;
	NetU16@ health;
	NetBool@ alive;
	NetU16@ kills;
	NetU16@ deaths;
	u32 last_input_seq = 0; // server: last input consumed by TickServer
	InputState last_input;  // server: last input ticked (not replicated)
	bool prev_fire1 = false;
	bool fire_pressed = false; // one-tick edge, consumed by DemoGame
	float respawn_timer = 0.0f; // server only

	PlayerEntity()
	{
		@vel_y = NetF32("vel_y");
		AddField(vel_y);
		@grounded = NetBool("grounded");
		AddField(grounded);
		@health = NetU16("health");
		AddField(health);
		health.Set(PLAYER_MAX_HEALTH);
		@alive = NetBool("alive");
		AddField(alive);
		alive.Set(true);
		@kills = NetU16("kills");
		AddField(kills);
		@deaths = NetU16("deaths");
		AddField(deaths);
		local_owner_predicted = true;
	}

	// Shared by server simulation and client prediction: identical movement,
	// collision and rotation for the same input on both sides.
	void ApplyInput(InputState input)
	{
		float dt = 1.0f / float(getTicksASecond());
		PhysicsMoveResult result = SimulatePlayerMove(GetPosition(), vel_y.Get(), input, dt);

		SetPosition(result.position);
		vel_y.Set(result.velocity.y);
		grounded.Set(result.grounded);
		SetRotation(Vec3f(0.0f, input.yaw, 0.0f));
	}

	void ApplyPrediction(InputState input)
	{
		if (!alive.Get()) return;
		predicted = true;
		has_interp = false;
		ApplyInput(input);
	}

	void TickServer()
	{
		if (owner_netid == GE_NULL_ID) return;

		float dt = 1.0f / float(getTicksASecond());
		InputState input;
		bool has_input = GetNetwork().GetInput(owner_netid, input);
		if (has_input)
		{
			last_input_seq = input.seq;
			last_input = input;

			bool firing = input.Has(InputBit::fire1);
			fire_pressed = firing && !prev_fire1;
			prev_fire1 = firing;
		}

		// While dead, keep consuming inputs so prediction acks stay current,
		// but ignore movement/fire until the respawn timer expires.
		if (!alive.Get())
		{
			fire_pressed = false;
			respawn_timer -= dt;
			if (respawn_timer <= 0.0f) Respawn();
			return;
		}

		if (!has_input) return;
		ApplyInput(input);
	}

	void TakeDamage(u16 amount)
	{
		if (!alive.Get()) return;

		u16 hp = health.Get();
		if (amount >= hp) hp = 0;
		else hp -= amount;
		health.Set(hp);
		if (hp > 0) return;

		alive.Set(false);
		fire_pressed = false;
		respawn_timer = PLAYER_RESPAWN_TIME;
		deaths.Set(deaths.Get() + 1);
	}

	void Respawn()
	{
		health.Set(PLAYER_MAX_HEALTH);
		alive.Set(true);
		grounded.Set(false);
		vel_y.Set(0.0f);
		prev_fire1 = false;
		fire_pressed = false;
		respawn_timer = 0.0f;
		SetPosition(PlayerSpawnPosition(owner_netid));
	}

	void Render(float render_tick)
	{
		if (!alive.Get()) return;

		// Never draw the local avatar in first person: the camera sits inside it.
		CPlayer@ local = getLocalPlayer();
		if (local !is null && owner_netid == local.getNetworkID()) return;
		if (isServer() && owner_netid == GE_NULL_ID) return;

		Vec3f position = GetRenderPosition(render_tick);
		float yaw = GetRenderRotation(render_tick).y;

		DrawCube(position, Vec3f(0.7f, 1.7f, 0.7f), yaw,
			SColor(0xffffd24a));
		DrawCube(position + Vec3f(0.0f, 1.05f, 0.0f),
			Vec3f(0.45f, 0.45f, 0.45f), yaw, SColor(0xffffd24a));
	}
}

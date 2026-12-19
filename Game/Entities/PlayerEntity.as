
// A minimal first-person movement entity, used by the test game.

const u16 PLAYER_MAX_HEALTH = 100;
const float PLAYER_RESPAWN_TIME = 2.5f;
const float PLAYER_WALK_SPEED = 6.0f;
const float PLAYER_SPRINT_SPEED = 9.0f;
const float PLAYER_GROUND_ACCEL = 42.0f;
const float PLAYER_GROUND_DECEL = 50.0f;
const float PLAYER_AIR_ACCEL = 12.0f;
const float PLAYER_AIR_DECEL = 4.0f;
const float PLAYER_GRAVITY = 25.0f;
const float PLAYER_JUMP_HOLD_GRAVITY = 16.0f;
const float PLAYER_JUMP_SPEED = 15.0f;
const float PLAYER_JUMP_CUT = 0.5f;
const float PLAYER_STEP_HEIGHT = 0.45f;
const float PLAYER_BODY_HEIGHT = 1.7f;
const float PLAYER_HEAD_SIZE = 0.45f;
const float PLAYER_HEAD_CENTER_HEIGHT = 1.05f;
// First-person camera and carried objects follow the rendered head position.
const float PLAYER_EYE_HEIGHT = PLAYER_HEAD_CENTER_HEIGHT;

Vec3f PlayerSpawnPosition(u16 netid)
{
	// Small deterministic spread so simultaneous respawns do not stack.
	float x = float(int(netid % 5) - 2) * 2.0f;
	return Vec3f(x, 2.0f, 0.0f);
}

// Shared by the authoritative server and the predicting client, so both
// sides apply exactly the same movement/physics rules.
PhysicsMoveResult SimulatePlayerMove(Vec3f position, Vec3f velocity,
	InputState input, bool grounded, bool jump_was_held, float dt)
{
	float speed = input.Has(InputBit::sprint)
		? PLAYER_SPRINT_SPEED : PLAYER_WALK_SPEED;
	float yaw = input.yaw * Maths::Pi / 180.0f;
	Vec3f forward(Maths::Sin(yaw), 0.0f, Maths::Cos(yaw));
	Vec3f right(Maths::Cos(yaw), 0.0f, -Maths::Sin(yaw));

	Vec3f move;
	if (input.Has(InputBit::forward)) move += forward;
	if (input.Has(InputBit::back))    move -= forward;
	if (input.Has(InputBit::right))   move += right;
	if (input.Has(InputBit::left))    move -= right;
	if (move.Length() > 0.0f) move.Normalize();

	Vec3f wish = move * speed;
	bool moving = wish.Length() > 0.01f;
	float accel = grounded
		? (moving ? PLAYER_GROUND_ACCEL : PLAYER_GROUND_DECEL)
		: (moving ? PLAYER_AIR_ACCEL : PLAYER_AIR_DECEL);

	Vec3f horizontal(velocity.x, 0.0f, velocity.z);
	Vec3f delta = wish - horizontal;
	float max_delta = accel * dt;
	if (delta.Length() > max_delta)
	{
		delta.Normalize();
		delta *= max_delta;
	}
	horizontal += delta;

	bool jump_held = input.Has(InputBit::jump);
	if (jump_was_held && !jump_held && velocity.y > 0.0f)
		velocity.y *= PLAYER_JUMP_CUT;

	float gravity = (jump_held && velocity.y > 0.0f)
		? PLAYER_JUMP_HOLD_GRAVITY : PLAYER_GRAVITY;
	velocity.y -= gravity * dt;
	velocity.x = horizontal.x;
	velocity.z = horizontal.z;

	Vec3f half_extents(0.35f, 0.85f, 0.35f);
	PhysicsMoveResult result = GetPhysics().MoveCharacter(position, velocity,
		half_extents, dt, PLAYER_STEP_HEIGHT, PHYS_LAYER_WORLD, grounded);

	if (jump_held && !jump_was_held && result.grounded)
	{
		result.velocity.y = PLAYER_JUMP_SPEED;
		result.grounded = false;
	}
	return result;
}

class PlayerEntity : Entity
{
	NetF32@ vel_y;
	NetF32@ vel_x;
	NetF32@ vel_z;
	NetBool@ grounded;
	NetU16@ health;
	NetBool@ alive;
	NetU16@ kills;
	NetU16@ deaths;
	u32 last_input_seq = 0; // server: last input consumed by TickServer
	InputState last_input;  // server: last input ticked (not replicated)
	bool prev_fire1 = false;
	bool prev_interact = false;
	bool jump_was_held = false;
	bool fire_pressed = false; // one-tick edge, consumed by DemoGame
	bool interact_pressed = false; // one-tick edge, consumed by test-cube pickup
	float respawn_timer = 0.0f; // server only

	PlayerEntity()
	{
		@vel_y = NetF32("vel_y");
		AddField(vel_y);
		@vel_x = NetF32("vel_x");
		AddField(vel_x);
		@vel_z = NetF32("vel_z");
		AddField(vel_z);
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
		Vec3f velocity(vel_x.Get(), vel_y.Get(), vel_z.Get());
		PhysicsMoveResult result = SimulatePlayerMove(GetPosition(), velocity,
			input, grounded.Get(), jump_was_held, dt);

		SetPosition(result.position);
		vel_x.Set(result.velocity.x);
		vel_y.Set(result.velocity.y);
		vel_z.Set(result.velocity.z);
		grounded.Set(result.grounded);
		jump_was_held = input.Has(InputBit::jump);
		// Rotation also carries the authoritative view pitch; the test cube
		// uses it when placing the held cube. Player rendering only uses yaw.
		SetRotation(Vec3f(input.pitch, input.yaw, 0.0f));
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
		interact_pressed = false;
		if (has_input)
		{
			last_input_seq = input.seq;
			last_input = input;

			bool firing = input.Has(InputBit::fire1);
			fire_pressed = firing && !prev_fire1;
			prev_fire1 = firing;

			bool interacting = input.Has(InputBit::interact);
			interact_pressed = interacting && !prev_interact;
			prev_interact = interacting;
		}

		// While dead, keep consuming inputs so prediction acks stay current,
		// but ignore movement/fire until the respawn timer expires.
		if (!alive.Get())
		{
			fire_pressed = false;
			interact_pressed = false;
			prev_interact = false;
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
		interact_pressed = false;
		respawn_timer = PLAYER_RESPAWN_TIME;
		deaths.Set(deaths.Get() + 1);
	}

	void Respawn()
	{
		health.Set(PLAYER_MAX_HEALTH);
		alive.Set(true);
		grounded.Set(false);
		vel_x.Set(0.0f);
		vel_y.Set(0.0f);
		vel_z.Set(0.0f);
		jump_was_held = false;
		prev_fire1 = false;
		prev_interact = false;
		fire_pressed = false;
		interact_pressed = false;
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

		DrawCube(position, Vec3f(0.7f, PLAYER_BODY_HEIGHT, 0.7f), yaw,
			SColor(0xffffd24a));
		DrawCube(position + Vec3f(0.0f, PLAYER_HEAD_CENTER_HEIGHT, 0.0f),
			Vec3f(PLAYER_HEAD_SIZE, PLAYER_HEAD_SIZE, PLAYER_HEAD_SIZE),
			yaw, SColor(0xffffd24a));
	}
}

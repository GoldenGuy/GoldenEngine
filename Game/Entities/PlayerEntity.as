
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
const float PLAYER_NOCLIP_SPEED = 12.0f;
const float PLAYER_NOCLIP_SPRINT_SPEED = 24.0f;
const float PLAYER_BODY_HEIGHT = 1.7f;
const float PLAYER_HEAD_SIZE = 0.45f;
const float PLAYER_HEAD_CENTER_HEIGHT = 1.05f;
// The movement hitbox spans the full rendered model: from the bottom of the
// body through the top of the head. Player position remains the body centre.
const float PLAYER_HITBOX_HALF_WIDTH = 0.35f;
const float PLAYER_HITBOX_BOTTOM = -PLAYER_BODY_HEIGHT * 0.5f;
const float PLAYER_HITBOX_TOP = PLAYER_HEAD_CENTER_HEIGHT + PLAYER_HEAD_SIZE * 0.5f;
const float PLAYER_HITBOX_CENTER_OFFSET = (PLAYER_HITBOX_TOP + PLAYER_HITBOX_BOTTOM) * 0.5f;
const float PLAYER_HITBOX_HALF_HEIGHT = (PLAYER_HITBOX_TOP - PLAYER_HITBOX_BOTTOM) * 0.5f;
// First-person camera and carried objects follow the rendered head position.
const float PLAYER_EYE_HEIGHT = PLAYER_HEAD_CENTER_HEIGHT;
// Pickup is owned by the player and works with any Pickupable entity's body.
const float PLAYER_PICKUP_RANGE = 3.5f;
const float PLAYER_PICKUP_CARRY_DISTANCE = 1.65f;
const float PLAYER_PICKUP_MIN_CARRY_DISTANCE = 0.55f;
const float PLAYER_PICKUP_CLEARANCE_MARGIN = 0.05f;
const float PLAYER_PICKUP_MAX_SPEED = 24.0f;
const int PLAYER_PICKUP_CLEARANCE_STEPS = 10;

Vec3f PlayerEyePosition(Vec3f position)
{
	return position + Vec3f(0.0f, PLAYER_EYE_HEIGHT, 0.0f);
}

Vec3f PlayerAimDirection(Vec3f rotation)
{
	return ViewDirection(rotation.y, rotation.x);
}

Vec3f PlayerSpawnPosition(u16 netid)
{
	// Small deterministic spread so simultaneous respawns do not stack.
	float x = float(int(netid % 5) - 2) * 2.0f;
	return Vec3f(x, 2.0f, 0.0f);
}

// Shared by the authoritative server and the predicting client, so both
// sides apply exactly the same movement/physics rules.
PhysicsMoveResult SimulatePlayerMoveInWorld(PhysicsWorld@ physics,
	Vec3f position, Vec3f velocity,
	InputState input, bool grounded, bool jump_was_held, float dt)
{
	if (input.Has(InputBit::noclip))
	{
		float forward_axis = (input.Has(InputBit::forward) ? 1.0f : 0.0f)
			- (input.Has(InputBit::back) ? 1.0f : 0.0f);
		float right_axis = (input.Has(InputBit::right) ? 1.0f : 0.0f)
			- (input.Has(InputBit::left) ? 1.0f : 0.0f);
		float up_axis = (input.Has(InputBit::jump) ? 1.0f : 0.0f)
			- (input.Has(InputBit::descend) ? 1.0f : 0.0f);
		Vec3f direction = ViewRelativeMoveDirection(input.yaw, input.pitch,
			forward_axis, right_axis, up_axis);
		float noclip_speed = input.Has(InputBit::sprint)
			? PLAYER_NOCLIP_SPRINT_SPEED : PLAYER_NOCLIP_SPEED;

		PhysicsMoveResult result;
		result.position = position + direction * (noclip_speed * dt);
		result.velocity = Vec3f(0.0f, 0.0f, 0.0f);
		result.grounded = false;
		result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
		return result;
	}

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

	Vec3f hitbox_offset(0.0f, PLAYER_HITBOX_CENTER_OFFSET, 0.0f);
	Vec3f half_extents(PLAYER_HITBOX_HALF_WIDTH, PLAYER_HITBOX_HALF_HEIGHT,
		PLAYER_HITBOX_HALF_WIDTH);
	PhysicsMoveResult result = physics.MoveCharacter(position + hitbox_offset,
		velocity,
		half_extents, dt, PLAYER_STEP_HEIGHT, PHYS_LAYER_WORLD, grounded);
	result.position -= hitbox_offset;

	if (jump_held && !jump_was_held && result.grounded)
	{
		result.velocity.y = PLAYER_JUMP_SPEED;
		result.grounded = false;
	}
	return result;
}

PhysicsMoveResult SimulatePlayerMove(Vec3f position, Vec3f velocity,
	InputState input, bool grounded, bool jump_was_held, float dt)
{
	return SimulatePlayerMoveInWorld(GetPhysics(), position, velocity, input,
		grounded, jump_was_held, dt);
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
	bool interact_pressed = false; // one-tick edge, consumed by player pickup
	float respawn_timer = 0.0f; // server only
	float view_bob_phase = 0.0f;
	float view_bob_step = 0.0f;
	float view_bob_blend = 0.0f;
	float strafe_roll = 0.0f;
	bool local_third_person = false;
	// Server-authoritative carry state. Pickupable is only a tag: the player
	// finds the target, owns it, follows the aim ray and releases it.
	Entity@ carried_entity;
	Pickupable@ carried_pickup;
	Vec3f carried_half_extents;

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

	void ResetViewEffects()
	{
		view_bob_phase = 0.0f;
		view_bob_step = 0.0f;
		view_bob_blend = 0.0f;
		strafe_roll = 0.0f;
	}

	// Client-only presentation state. Movement is still predicted on the same
	// local player entity, so the view follows the predicted ground contact.
	void UpdateViewEffects(InputState input, float dt)
	{
		float hspeed = Maths::Sqrt(vel_x.Get() * vel_x.Get()
			+ vel_z.Get() * vel_z.Get());
		bool moving = alive.Get() && grounded.Get() && hspeed > 0.25f;
		float bob_target = moving
			? Maths::Min(1.0f, hspeed / PLAYER_WALK_SPEED) : 0.0f;
		view_bob_blend += (bob_target - view_bob_blend) * 0.18f;

		float bob_rate = input.Has(InputBit::sprint) ? 15.0f : 11.0f;
		float speed_factor = Maths::Min(1.0f, hspeed / PLAYER_WALK_SPEED);
		view_bob_step = moving
			? bob_rate * (0.35f + 0.65f * speed_factor) * dt : 0.0f;
		view_bob_phase += view_bob_step;

		float strafe = (input.Has(InputBit::right) ? 1.0f : 0.0f)
			- (input.Has(InputBit::left) ? 1.0f : 0.0f);
		strafe_roll += (-strafe * 2.4f - strafe_roll) * 0.18f;
	}

	float GetStrafeRoll() const { return strafe_roll; }

	Vec3f GetViewBobOffset(float alpha) const
	{
		float phase = view_bob_phase - view_bob_step + alpha * view_bob_step;
		float bob = view_bob_blend * 0.045f;
		return Vec3f(Maths::Cos(phase) * bob * 0.7f,
			Maths::Sin(phase * 2.0f) * bob, 0.0f);
	}

	bool IsCarryingEntity(Entity@ entity) const
	{
		return entity !is null && carried_entity is entity;
	}

	bool IsCarryingPickup(Pickupable@ pickup) const
	{
		return pickup !is null && carried_pickup is pickup;
	}

	bool IsPickupHeldByAnyPlayer(EntityManager@ entities, Entity@ candidate) const
	{
		if (entities is null || candidate is null) return false;
		Entity@[]@ all = entities.GetAll();
		for (uint i = 0; i < all.size(); i++)
		{
			PlayerEntity@ player = cast<PlayerEntity>(all[i]);
			if (player !is null && player.IsCarryingEntity(candidate))
				return true;
		}
		return false;
	}

	Entity@ FindPickupCandidate(EntityManager@ entities, PhysicsWorld@ physics)
	{
		if (entities is null || physics is null) return null;
		Vec3f origin = PlayerEyePosition(GetPosition());
		Vec3f direction = PlayerAimDirection(GetRotation());
		Vec3f end = origin + direction * PLAYER_PICKUP_RANGE;

		Entity@ best;
		float best_t = 2.0f;
		Entity@[]@ all = entities.GetAll();
		for (uint i = 0; i < all.size(); i++)
		{
			Entity@ entity = all[i];
			if (entity is null || entity.dead) continue;
			Pickupable@ pickup = cast<Pickupable>(entity);
			if (pickup is null) continue;
			PhysicsBody@ body = pickup.GetPickupBody();
			if (body is null || !body.IsValid() || !body.IsEnabled()
				|| !body.IsDynamic())
				continue;
			if (IsPickupHeldByAnyPlayer(entities, entity)) continue;
			float t = 0.0f;
			Vec3f normal;
			if (!RayAABB(origin, end, body.GetBounds(), t, normal)) continue;
			if (t < best_t)
			{
				best_t = t;
				@best = entity;
			}
		}
		if (best is null) return null;

		// World geometry blocks the aim ray, including terrain between the
		// player and the nearest pickupable body.
		PhysicsHit@ wall = physics.Raycast(origin, end, PHYS_LAYER_WORLD);
		if (wall !is null && wall.hit
			&& wall.t <= best_t + 0.00001f)
			return null;
		return best;
	}

	bool FindPickupCarryPosition(PhysicsWorld@ physics, Vec3f half_extents,
		Vec3f&out position)
	{
		if (physics is null) return false;
		Vec3f forward = PlayerAimDirection(GetRotation());
		Vec3f origin = PlayerEyePosition(GetPosition());
		float distance = PLAYER_PICKUP_CARRY_DISTANCE;
		float body_extent = Maths::Max(half_extents.x,
			Maths::Max(half_extents.y, half_extents.z));
		PhysicsHit@ wall = physics.Raycast(origin,
			origin + forward * distance, PHYS_LAYER_WORLD);
		if (wall !is null && wall.hit)
			distance = Maths::Max(PLAYER_PICKUP_MIN_CARRY_DISTANCE,
				wall.distance - body_extent
					- PLAYER_PICKUP_CLEARANCE_MARGIN);

		position = origin + forward * distance;
		if (!physics.OverlapsWorld(position, half_extents, PHYS_LAYER_WORLD))
			return true;

		// Looking at the floor can put the nominal carry point inside it.
		// Retreat along the view ray to the nearest clear point rather than
		// snapping the object back to the player's center.
		float clear = Maths::Min(distance, PLAYER_PICKUP_MIN_CARRY_DISTANCE);
		if (!physics.OverlapsWorld(origin + forward * clear,
			half_extents, PHYS_LAYER_WORLD))
		{
			float blocked = distance;
			for (int i = 0; i < PLAYER_PICKUP_CLEARANCE_STEPS; i++)
			{
				float middle = (clear + blocked) * 0.5f;
				if (physics.OverlapsWorld(origin + forward * middle,
					half_extents, PHYS_LAYER_WORLD))
					blocked = middle;
				else
					clear = middle;
			}
			position = origin + forward * clear;
			return true;
		}
		// Staying at the player's feet would embed the object in the floor.
		// Callers drop it at its previous valid position instead.
		position = Vec3f(0.0f, 0.0f, 0.0f);
		return false;
	}

	bool MoveCarriedBody(PhysicsWorld@ physics, bool track_velocity)
	{
		if (physics is null || carried_pickup is null) return false;
		PhysicsBody@ body = carried_pickup.GetPickupBody();
		if (body is null || !body.IsValid()) return false;
		Vec3f next;
		if (!FindPickupCarryPosition(physics, carried_half_extents, next))
			return false;
		if (track_velocity)
		{
			Vec3f tracked = (next - body.position)
				* float(getTicksASecond());
			float speed = tracked.Length();
			if (speed > PLAYER_PICKUP_MAX_SPEED)
				tracked *= PLAYER_PICKUP_MAX_SPEED / speed;
			body.SetLinearVelocity(tracked);
		}
		else
		{
			body.SetLinearVelocity(Vec3f(0.0f, 0.0f, 0.0f));
		}
		body.SetAngularVelocity(Vec3f(0.0f, 0.0f, 0.0f));
		body.SetGrounded(false);
		body.SetPosition(next);
		if (carried_entity !is null) carried_entity.SetPosition(next);
		return true;
	}

	void ClearCarriedReference()
	{
		@carried_entity = null;
		@carried_pickup = null;
		carried_half_extents = Vec3f(0.0f, 0.0f, 0.0f);
	}

	void AbandonPickup(PhysicsWorld@ physics)
	{
		PhysicsBody@ body = carried_pickup !is null
			? carried_pickup.GetPickupBody() : null;
		if (physics !is null && body !is null && body.IsValid())
			physics.DestroyBody(body);
		ClearCarriedReference();
	}

	bool TryPickUp(EntityManager@ entities, PhysicsWorld@ physics)
	{
		if (carried_entity !is null || carried_pickup !is null
			|| !alive.Get() || entities is null || physics is null)
			return false;
		Entity@ target = FindPickupCandidate(entities, physics);
		if (target is null) return false;
		Pickupable@ pickup = cast<Pickupable>(target);
		if (pickup is null) return false;
		PhysicsBody@ body = pickup.GetPickupBody();
		if (body is null || !body.IsValid()) return false;

		AABB bounds = body.GetBounds();
		Vec3f half_extents = (bounds.max - bounds.min) * 0.5f;
		if (half_extents.SquaredLength() < 0.000001f)
			half_extents = body.half_extents;
		Vec3f carry_position;
		if (!FindPickupCarryPosition(physics, half_extents, carry_position))
			return false;

		@carried_entity = target;
		@carried_pickup = pickup;
		carried_half_extents = half_extents;
		body.SetSimulationEnabled(false);
		body.SetGrounded(false);
		if (!MoveCarriedBody(physics, false))
		{
			ClearCarriedReference();
			body.SetSimulationEnabled(true);
			return false;
		}
		return true;
	}

	bool ReleasePickup(PhysicsWorld@ physics, bool refresh_velocity = true)
	{
		if (carried_pickup is null && carried_entity is null) return false;
		PhysicsBody@ body = carried_pickup !is null
			? carried_pickup.GetPickupBody() : null;
		if (body !is null && body.IsValid())
		{
			if (refresh_velocity && physics !is null)
			{
				Vec3f next;
				if (FindPickupCarryPosition(physics, carried_half_extents, next))
				{
					Vec3f tracked = (next - body.position)
						* float(getTicksASecond());
					// If the player was already still this tick, keep the
					// previous tick's momentum instead of erasing it with a
					// zero delta.
					if (tracked.Length() > 0.001f)
					{
						float speed = tracked.Length();
						if (speed > PLAYER_PICKUP_MAX_SPEED)
							tracked *= PLAYER_PICKUP_MAX_SPEED / speed;
						body.SetLinearVelocity(tracked);
					}
					body.SetPosition(next);
					body.SetGrounded(false);
					if (carried_entity !is null)
						carried_entity.SetPosition(next);
				}
				else
				{
					// Keep the last clear pose, but do not throw from a spot
					// that has become blocked around the player.
					body.SetLinearVelocity(Vec3f(0.0f, 0.0f, 0.0f));
				}
			}
			body.SetAngularVelocity(Vec3f(0.0f, 0.0f, 0.0f));
			body.SetSimulationEnabled(true);
		}
		ClearCarriedReference();
		return true;
	}

	void TickPickup(EntityManager@ entities, PhysicsWorld@ physics)
	{
		if (physics is null) return;
		if (carried_pickup !is null || carried_entity !is null)
		{
			PhysicsBody@ body = carried_pickup !is null
				? carried_pickup.GetPickupBody() : null;
			if (carried_entity is null || carried_entity.dead)
			{
				// EntityManager.Remove marks the entity dead without touching
				// its physics body. Never wake an unmanaged body as an orphan.
				interact_pressed = false;
				AbandonPickup(physics);
				return;
			}
			if (body is null || !body.IsValid())
			{
				interact_pressed = false;
				ClearCarriedReference();
				return;
			}
			if (!alive.Get())
			{
				interact_pressed = false;
				ReleasePickup(physics, false);
				return;
			}
			if (interact_pressed)
			{
				interact_pressed = false;
				ReleasePickup(physics, true);
				return;
			}
			if (!MoveCarriedBody(physics, true))
			{
				// The player moved or aimed somewhere with no clear carry pose.
				// Drop at the last valid pose instead of keeping an embedded body.
				ReleasePickup(physics, true);
			}
			return;
		}
		if (!interact_pressed) return;
		interact_pressed = false;
		if (alive.Get() && entities !is null)
			TryPickUp(entities, physics);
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
		// Third-person keeps the same avatar visible in front of the camera.
		CPlayer@ local = getLocalPlayer();
		if (local !is null && owner_netid == local.getNetworkID()
			&& !local_third_person) return;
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

// Server-side pump for player-owned pickup. The player keeps all carry state;
// entities are discovered only by their Pickupable interface.
void TickPlayerPickups(EntityManager@ entities)
{
	if (entities is null) return;
	PhysicsWorld@ physics = GetPhysics();
	Entity@[]@ all = entities.GetAll();
	for (uint i = 0; i < all.size(); i++)
	{
		PlayerEntity@ player = cast<PlayerEntity>(all[i]);
		if (player is null) continue;
		player.TickPickup(entities, physics);
	}
}

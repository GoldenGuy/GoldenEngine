
// Base game class. A concrete game derives from this, registers entity types
// and implements the server/client halves it needs.

class Game : EntityFactory
{
	EntityRegistry registry;
	EntityManager entities;
	Camera camera;

	InputState local_input;
	bool has_local_input = false;
	u32 local_input_seq = 0;
	u32 next_input_seq = 1;
	uint tick_counter = 0;

	Game() {}

	void Init()
	{
		tick_counter = 0;
		registry.Clear();
		GetPhysics().Clear();
		RegisterEntities(registry);
		entities.Attach(this, registry);
		OnInit();
	}

	Entity@ Create(u16 type) { return null; }

	// GPU shader registry. null on dedicated servers (no renderer).
	ShaderLibrary@ GetShaders() { return g_shaders; }

	// Client only: register game-specific shader callbacks before the engine
	// loads the shader manifest. Data-only shaders belong in Game/Assets.cfg.
	void RegisterAssetCallbacks(ShaderLibrary@ shaders) {}

	// ---- overrides -------------------------------------------------------
	void RegisterEntities(EntityRegistry@ registry) {}
	void OnInit() {}

	// Called only on a remote client after local input has been sampled.
	// Games use it to advance their predicted local player immediately.
	void PredictLocalPlayer() {}

	// Server: authoritative kinematic state of one player's entity, used for
	// the per-tick prediction correction packet. Return false if the entity
	// does not exist.
	bool GetPlayerState(u16 netid, u32&out seq, Vec3f&out position,
		Vec3f&out velocity, bool&out grounded)
	{
		return false;
	}

	// Game-specific fields appended to the prediction correction packet.
	// The engine owns transport and kinematics; the game owns its own state.
	void WritePlayerState(u16 netid, CBitStream@ stream) {}
	void ReadPlayerState(CBitStream@ stream) {}

	// Remote client: authoritative correction for the local player.
	void OnLocalState(u32 seq, Vec3f position, Vec3f velocity, bool grounded) {}

	// Remote client: welcome/resync received; discard prediction history.
	void OnClientReset() {}

	// Server: a peer is being re-baselined; forget its previous input ack so
	// an old state packet cannot be mistaken for the new session.
	void ResetPlayerInput(u16 netid) {}

	void UpdateLocalInput()
	{
		has_local_input = true;
		local_input.Clear();
	}

	void TickClient() {}
	void TickServer() { entities.Tick(); }

	void OnPlayerJoinServer(CPlayer@ player) {}
	void OnPlayerLeaveServer(CPlayer@ player) {}

	void Render(float render_tick)
	{
		entities.Render(render_tick);
	}

	// ---- fixed tick ------------------------------------------------------
	void Tick()
	{
		tick_counter++;

		if (isClient())
		{
			has_local_input = false;
			UpdateLocalInput();

			// Remote clients predict the local player; localhost already has
			// the authoritative simulation in this same context.
			if (!isServer())
			{
				local_input.seq = next_input_seq++;
				local_input_seq = local_input.seq;
				PredictLocalPlayer();
			}
		}

		if (isServer())
		{
			entities.BeginServerTick();
			TickServer();
		}

		if (isClient())
			TickClient();
	}

	// Localhost render clock is simply the authoritative tick plus KAG's
	// sub-tick interpolation factor. Remote clients override this in Network.
	float GetLocalRenderTick()
	{
		if (tick_counter == 0) return 0.0f;
		return float(tick_counter - 1) + InterpFactor();
	}

	EntityManager@ GetEntities() { return entities; }
	EntityRegistry@ GetRegistry() { return registry; }
	Camera@ GetCamera() { return camera; }
};

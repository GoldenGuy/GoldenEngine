
// The concrete demo game. Engine.as only talks to the Game base class; this
// file decides which entities exist and what the player sees.

#include "Entities/PlayerEntity.as"
#include "Entities/PropEntity.as"
#include "Entities/SpinnerEntity.as"
#include "Entities/ProjectileEntity.as"
#include "Entities/SkyboxEntity.as"

Game@ StartGame()
{
	return @DemoGame();
}

class InputHistoryEntry
{
	u32 seq = 0;
	InputState input;
};

class DemoGame : Game
{
	float yaw = 0.0f;
	float pitch = 0.0f;
	Vec2f last_mouse;
	bool mouse_centered = false;
	bool mouse_owned = false;
	uint debug_frames = 0;

	InputHistoryEntry@[] input_history;
	u32 last_acked_seq = 0;

	void RegisterEntities(EntityRegistry@ registry)
	{
		PlayerEntity player;
		registry.Register(0, "player", player.SchemaHash());

		PropEntity prop;
		registry.Register(1, "prop", prop.SchemaHash());

		SpinnerEntity spinner;
		registry.Register(2, "spinner", spinner.SchemaHash());

		ProjectileEntity projectile;
		registry.Register(3, "projectile", projectile.SchemaHash());

		SkyboxEntity skybox;
		registry.Register(4, "skybox", skybox.SchemaHash());
	}

	void OnInit()
	{
		AddDemoPhysics();

		if (!isServer()) return;

		SkyboxEntity@ skybox = SkyboxEntity();
		skybox.type = 4;
		skybox.SetName("skybox");
		entities.Add(skybox);

		for (int i = 0; i < 5; i++)
		{
			PropEntity@ prop = PropEntity();
			prop.type = 1;
			Vec3f pos(-6.0f + i * 3.0f, 1.0f, 16.0f);
			prop.SetPosition(pos);
			prop.SetName("prop" + i);
			entities.Add(prop);
		}

		SpinnerEntity@ spinner = SpinnerEntity();
		spinner.type = 2;
		Vec3f spinner_pos(0.0f, 2.0f, 14.0f);
		spinner.SetPosition(spinner_pos);
		spinner.SetName("spinner");
		entities.Add(spinner);

		EnsurePlayerEntities();
	}

	void ResetPlayerInput(u16 netid)
	{
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity !is null) entity.last_input_seq = 0;
	}

	void OnClientReset()
	{
		input_history.clear();
		last_acked_seq = 0;
		local_input_seq = 0;
		next_input_seq = 1;
	}

	// Identical static geometry on both sides; the client needs it to
	// predict local movement against the same boxes the server uses.
	void AddDemoPhysics()
	{
		for (int i = 0; i < 5; i++)
		{
			Vec3f pos(-6.0f + i * 3.0f, 1.0f, 16.0f);
			GetPhysics().AddBox(AABB(pos - Vec3f(1.0f, 1.0f, 1.0f),
				pos + Vec3f(1.0f, 1.0f, 1.0f)));
		}

		Vec3f spinner_pos(0.0f, 2.0f, 14.0f);
		GetPhysics().AddBox(AABB(spinner_pos - Vec3f(0.5f, 0.5f, 0.5f),
			spinner_pos + Vec3f(0.5f, 0.5f, 0.5f)));
	}

	Entity@ Create(u16 type)
	{
		if (type == 0) return @PlayerEntity();
		if (type == 1) return @PropEntity();
		if (type == 2) return @SpinnerEntity();
		if (type == 3) return @ProjectileEntity();
		if (type == 4) return @SkyboxEntity();
		return null;
	}

	void UpdateLocalInput()
	{
		CControls@ controls = getControls();
		if (controls is null) return;

		// KAGCraft's focus hack: only take the mouse while the game window is
		// active and focused, no menu is open, and the chat prompt is closed.
		bool can_capture = isWindowActive()
			&& isWindowFocused()
			&& Menu::getMainMenu() is null
			&& !IsChatPromptActive();

		CHUD@ hud = getHUD();

		if (!can_capture)
		{
			mouse_owned = false;
			mouse_centered = false;
			if (hud !is null) hud.ShowCursor();

			// Stop sending held keys/buttons while a menu or another window has
			// the focus, otherwise the player keeps walking behind the menu.
			local_input.Clear();
			has_local_input = true;
			return;
		}

		Vec2f center(getScreenWidth() * 0.5f, getScreenHeight() * 0.5f);
		Vec2f mouse = controls.getMouseScreenPos();

		bool just_owned = !mouse_owned;
		mouse_owned = true;
		if (hud !is null) hud.HideCursor();

		float dx = 0.0f;
		float dy = 0.0f;
		if (!just_owned && mouse_centered)
		{
			dx = mouse.x - last_mouse.x;
			dy = mouse.y - last_mouse.y;
			if (dx > 80.0f) dx = 80.0f;
			if (dx < -80.0f) dx = -80.0f;
			if (dy > 80.0f) dy = 80.0f;
			if (dy < -80.0f) dy = -80.0f;
		}

		yaw += dx * 0.15f;
		pitch += dy * 0.15f;
		if (pitch > 89.0f) pitch = 89.0f;
		if (pitch < -89.0f) pitch = -89.0f;

		// Re-center every frame. On the frame ownership is regained, skip the
		// delta so the cursor jump to the center does not snap the view.
		last_mouse = center;
		mouse_centered = true;
		controls.setMousePosition(center);

		local_input.Clear();
		local_input.yaw = yaw;
		local_input.pitch = pitch;
		local_input.Set(InputBit::forward, controls.isKeyPressed(KEY_KEY_W));
		local_input.Set(InputBit::back,    controls.isKeyPressed(KEY_KEY_S));
		local_input.Set(InputBit::left,    controls.isKeyPressed(KEY_KEY_A));
		local_input.Set(InputBit::right,   controls.isKeyPressed(KEY_KEY_D));
		local_input.Set(InputBit::jump,    controls.isKeyPressed(KEY_SPACE));
		local_input.Set(InputBit::sprint,  controls.isKeyPressed(KEY_LSHIFT));
		local_input.Set(InputBit::fire1,   controls.mousePressed1);
		local_input.Set(InputBit::fire2,   controls.mousePressed2);
		has_local_input = true;
	}

	// Remote client: run the local player immediately with this tick's input.
	// The server later confirms which input sequence it processed.
	void PredictLocalPlayer()
	{
		if (!GetNetwork().IsReady()) return;
		u16 netid = GetNetwork().GetLocalNetid();
		if (netid == GE_NULL_ID) return;
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null) return;

		entity.predicted = true;
		entity.has_interp = false;

		InputHistoryEntry@ entry = InputHistoryEntry();
		entry.seq = local_input.seq;
		entry.input = local_input;
		input_history.push_back(entry);
		while (input_history.size() > 256)
			input_history.removeAt(0);

		ApplyPrediction(entity, local_input);
	}

	// Rewind to the authoritative state, then replay every input the server
	// had not consumed yet. This is what makes prediction converge instead of
	// accumulating a permanent offset.
	void OnLocalState(u32 seq, Vec3f position, float vel_y, bool grounded)
	{
		if (seq == 0 || seq <= last_acked_seq) return;
		last_acked_seq = seq;

		for (int i = 0; i < int(input_history.size()); )
		{
			if (input_history[i].seq <= seq) input_history.removeAt(i);
			else i++;
		}

		u16 netid = GetNetwork().GetLocalNetid();
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null) return;

		entity.predicted = true;
		entity.has_interp = false;
		entity.SetPosition(position);
		entity.vel_y.Set(vel_y);
		entity.grounded.Set(grounded);

		for (uint i = 0; i < input_history.size(); i++)
			ApplyPrediction(entity, input_history[i].input);
	}

	void ApplyPrediction(PlayerEntity@ entity, InputState input)
	{
		float dt = 1.0f / float(getTicksASecond());
		PhysicsMoveResult result = SimulatePlayerMove(
			entity.GetPosition(), entity.vel_y.Get(), input, dt);
		entity.SetPosition(result.position);
		entity.vel_y.Set(result.velocity.y);
		entity.grounded.Set(result.grounded);
		entity.SetRotation(Vec3f(0.0f, input.yaw, 0.0f));
		entity.has_interp = false;
	}

	bool GetPlayerState(u16 netid, u32&out seq, Vec3f&out position,
		float&out vel_y, bool&out grounded)
	{
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null) return false;
		seq = entity.last_input_seq;
		position = entity.GetPosition();
		vel_y = entity.vel_y.Get();
		grounded = entity.grounded.Get();
		return true;
	}

	void TickServer()
	{
		EnsurePlayerEntities();
		entities.Tick();

		Entity@[]@ all = entities.GetAll();
		for (uint i = 0; i < all.size(); i++)
		{
			PlayerEntity@ player = cast<PlayerEntity>(all[i]);
			if (player is null || !player.fire_pressed) continue;
			player.fire_pressed = false;
			SpawnProjectile(player);
		}
	}

	void SpawnProjectile(PlayerEntity@ player)
	{
		float yaw = player.last_input.yaw * Maths::Pi / 180.0f;
		Vec3f direction(Maths::Sin(yaw), 0.0f, Maths::Cos(yaw));
		Vec3f origin = player.GetPosition()
			+ Vec3f(0.0f, 0.6f, 0.0f) + direction * 0.9f;

		ProjectileEntity@ projectile = ProjectileEntity();
		projectile.type = 3;
		projectile.owner_netid = player.owner_netid;
		projectile.velocity = direction * 35.0f;
		projectile.SetPosition(origin);
		projectile.SetName("projectile");
		entities.Add(projectile);
	}

	void TickClient()
	{
		CPlayer@ local = getLocalPlayer();
		if (local is null) return;

		// Remote clients know their netid before the welcome baseline arrives.
		// Keep the camera still until the baseline has created the local entity;
		// otherwise this looks like a missing-entity bug during every join.
		if (!GetNetwork().IsReady()) return;

		u16 local_netid = GetNetwork().GetLocalNetid();
		if (local_netid == GE_NULL_ID) return;
		Entity@ entity = entities.GetPlayerEntity(local_netid);
		if (entity is null)
		{
			if (debug_frames % 120 == 0)
			{
				Print("[GE] camera: no entity for netid=" + local_netid
					+ " player_netid=" + local.getNetworkID()
					+ " entities=" + entities.GetAll().size(), PrintColor::RED);
				for (uint i = 0; i < entities.GetAll().size(); i++)
					Print("[GE]   id=" + entities.GetAll()[i].id
						+ " type=" + entities.GetAll()[i].type
						+ " owner=" + entities.GetAll()[i].owner_netid);
			}
			return;
		}

		float render_tick = GetNetwork().GetRenderTick();
		camera.position = entity.GetRenderPosition(render_tick) + Vec3f(0.0f, 1.6f, 0.0f);
		// KAG's Quaternion(roll, pitch, yaw) helper rotates around X, Y, Z.
		// Camera yaw is around Y, camera pitch around X, so pass (pitch, yaw, 0).
		camera.angle = Quaternion(
			pitch * Maths::Pi / 180.0f,
			yaw * Maths::Pi / 180.0f,
			0.0f);
	}

	void Render(float render_tick)
	{
		if (getLocalPlayer() is null) return;

		float[] model;
		Matrix::MakeIdentity(model);

		float[] view = camera.getViewMatrix();

		float[] projection;
		Matrix::MakeIdentity(projection);
		Matrix::MakePerspective(projection,
			Maths::Pi / 180.0f * 90.0f,
			float(getScreenWidth()) / float(getScreenHeight()),
			0.01f, 200.0f);

		// Skybox: direction-only view, no depth test/write. Clear depth before
		// the world so the background can never occlude real geometry.
		float[] sky_view = view;
		sky_view[12] = 0.0f;
		sky_view[13] = 0.0f;
		sky_view[14] = 0.0f;
		Render::SetTransform(model, sky_view, projection);
		Render::SetAlphaBlend(false);
		Render::SetZBuffer(false, false);
		entities.RenderBackground(render_tick);

		Render::SetTransform(model, view, projection);
		Render::SetAlphaBlend(false);
		Render::SetZBuffer(true, true);
		Render::ClearZ();
		DrawCube(CUBE_GROUND, Vec3f(0.0f, -0.5f, 0.0f),
			Vec3f(400.0f, 1.0f, 400.0f), 0.0f, SColor(0xff305030));
		entities.Render(render_tick);

		// Do not leak the 3D camera transform into KAG's 2D HUD layers.
		Render::SetTransformScreenspace();

		debug_frames++;

		ImGui::SetNextWindowPos(Vec2f(10, 10), 1);
		if (ImGui::Begin("GoldenEngine"))
		{
			ImGui::Text(RoleName());
			ImGui::Text("server tick " + uint(GetNetwork().GetServerTick()));
			ImGui::Text("entities " + entities.GetAll().size());
			ImGui::Text("player " + getLocalPlayer().getUsername() + " netid " + GetNetwork().GetLocalNetid());
			if (GetNetwork().IsClientOnly())
				ImGui::Text("pred seq " + local_input_seq + " ack " + last_acked_seq
					+ " history " + input_history.size());
			Entity@ local_entity = entities.GetPlayerEntity(GetNetwork().GetLocalNetid());
			if (local_entity !is null)
			{
				Vec3f p = local_entity.GetRenderPosition(GetNetwork().GetRenderTick());
				ImGui::Text("pos " + formatFloat(p.x, "", 0, 1) + ", "
					+ formatFloat(p.y, "", 0, 1) + ", "
					+ formatFloat(p.z, "", 0, 1));
			}
			ImGui::End();
		}
	}

	void OnPlayerJoinServer(CPlayer@ player)
	{
		if (player !is null)
			Print("[GE] player joined: " + player.getUsername() + " netid=" + player.getNetworkID(), PrintColor::WHT);
		EnsurePlayerEntity(player);
	}

	void OnPlayerLeaveServer(CPlayer@ player)
	{
		if (player is null) return;
		Entity@ entity = entities.GetPlayerEntity(player.getNetworkID());
		if (entity !is null)
			entities.Remove(entity.id);
	}

	void EnsurePlayerEntities()
	{
		for (int i = 0; i < int(getPlayersCount()); i++)
			EnsurePlayerEntity(getPlayer(i));
	}

	void EnsurePlayerEntity(CPlayer@ player)
	{
		if (player is null) return;
		u16 netid = player.getNetworkID();
		if (entities.GetPlayerEntity(netid) !is null) return;

		PlayerEntity@ entity = PlayerEntity();
		entity.owner_netid = netid;
		entity.SetPosition(Vec3f(0.0f, 2.0f, 0.0f));
		entity.SetName(player.getUsername());
		entities.Add(entity);
	}
}

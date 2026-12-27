
// Concrete demo game. Engine.as only talks to the Game base class; this class
// wires the demo world, local input, prediction and the debug overlay together.

#include "Pickup.as"
#include "Push.as"
#include "Entities/PlayerEntity.as"
#include "Entities/PropEntity.as"
#include "Entities/SpinnerEntity.as"
#include "Entities/ProjectileEntity.as"
#include "Entities/GroundEntity.as"
#include "Entities/SkyboxEntity.as"
#include "Entities/TestCubeEntity.as"
#include "Entities/RigidCubeEntity.as"
#include "Water.as"

#include "PlayerInput.as"
#include "PredictionHistory.as"
#include "LevelLoader.as"
#include "DemoWorld.as"
#include "Projectiles.as"
#include "Combat.as"
#include "PickupTests.as"
#include "PushTests.as"
#include "DemoHUD.as"

const float THIRD_PERSON_CAMERA_DISTANCE = 3.4f;
const float THIRD_PERSON_CAMERA_SHOULDER = 0.65f;
const float THIRD_PERSON_CAMERA_MARGIN = 0.20f;

class DemoGame : Game
{
	float mouse_sensitivity = 1.0f;
	PlayerInputController input_controller;
	PredictionHistory prediction;
	Vec3f[] spawn_points;
	LevelData@ level_data;
	SMesh@ map_mesh;
	SMesh@ terrain_mesh;
	SMesh@ water_mesh;
	u16 local_health = 100;
	bool local_alive = true;
	u16 local_kills = 0;
	u16 local_deaths = 0;
	bool local_jump_held = false;
	Vec3f cam_from_pos;
	Vec3f cam_to_pos;
	float cam_from_yaw = 0.0f;
	float cam_to_yaw = 0.0f;
	float cam_from_pitch = 0.0f;
	float cam_to_pitch = 0.0f;
	float cam_from_roll = 0.0f;
	float cam_to_roll = 0.0f;
	bool cam_state_ready = false;
	bool cam_was_alive = false;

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

		GroundEntity ground;
		registry.Register(5, "ground", ground.SchemaHash());

		SkyboxEntity skybox;
		registry.Register(4, "skybox", skybox.SchemaHash());

		TestCubeEntity test_cube;
		registry.Register(6, "test_cube", test_cube.SchemaHash());

		RigidCubeEntity rigid_cube;
		registry.Register(7, "rigid_cube", rigid_cube.SchemaHash());
	}

	void OnInit()
	{
		LevelData@ level = LoadDemoLevel();
		@level_data = level;
		if (level is null)
			AddFallbackDemoPhysics();
		else
			ApplyLevelPhysics(level);

		if (!isServer()) return;

		if (level is null)
			SpawnFallbackDemoWorld(this);
		else
		{
			spawn_points = level.spawns;
			SpawnLevelWorld(this, level);
		}
		SpawnTestCube(this, level);
		SpawnRigidCubes(this, level);
		EnsurePlayerEntities();
		RunGamePickupTests();
		RunGamePushTests();
	}

	void ResetPlayerInput(u16 netid)
	{
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity !is null) entity.last_input_seq = 0;
	}

	void OnClientReset()
	{
		prediction.Clear();
		local_input_seq = 0;
		next_input_seq = 1;
		local_health = 100;
		local_alive = true;
		local_kills = 0;
		local_deaths = 0;
		local_jump_held = false;
		cam_state_ready = false;
		cam_was_alive = false;
	}

	Entity@ Create(u16 type)
	{
		if (type == 0) return @PlayerEntity();
		if (type == 1) return @PropEntity();
		if (type == 2) return @SpinnerEntity();
		if (type == 3) return @ProjectileEntity();
		if (type == 4) return @SkyboxEntity();
		if (type == 5) return @GroundEntity();
		if (type == 6) return @TestCubeEntity();
		if (type == 7) return @RigidCubeEntity();
		return null;
	}

	void RegisterAssetCallbacks(ShaderLibrary@ shaders)
	{
		if (shaders is null) return;
		if (shaders.Get("skybox") is null)
			shaders.Compile("skybox", AssetShaderPath("skybox.vert"),
				AssetShaderPath("skybox.frag"), SMaterial::SOLID,
				@SkyboxUniformCallback);
		if (shaders.Get("water") is null)
			shaders.Compile("water", AssetShaderPath("water.vert"),
				AssetShaderPath("water.frag"), SMaterial::SOLID,
				@WaterUniformCallback);
	}

	void UpdateLocalInput()
	{
		CControls@ controls = getControls();
		if (controls !is null && controls.isKeyJustPressed(KEY_F3))
			SetShowCollision(!IsShowingCollision());

		input_controller.sensitivity = mouse_sensitivity;
		bool was_noclip = input_controller.noclip;
		input_controller.Update(local_input);
		if (was_noclip && !input_controller.noclip && LocalPlayerOverlapsWorld())
		{
			// Never switch collision back on while the player is inside geometry.
			input_controller.noclip = true;
			local_input.Set(InputBit::noclip, true);
		}
		has_local_input = true;
	}

	bool LocalPlayerOverlapsWorld()
	{
		if (!isClient()) return false;
		CPlayer@ local = getLocalPlayer();
		if (local is null) return false;
		u16 netid = GetNetwork().GetLocalNetid();
		if (netid == GE_NULL_ID) return false;
		PlayerEntity@ player = cast<PlayerEntity>(
			entities.GetPlayerEntity(netid));
		if (player is null) return false;
		Vec3f center = player.GetPosition()
			+ Vec3f(0.0f, PLAYER_HITBOX_CENTER_OFFSET, 0.0f);
		Vec3f half(PLAYER_HITBOX_HALF_WIDTH, PLAYER_HITBOX_HALF_HEIGHT,
			PLAYER_HITBOX_HALF_WIDTH);
		return GetPhysics().OverlapsWorld(center, half, PHYS_LAYER_WORLD);
	}

	// Remote client: run the local player immediately with this tick's input.
	// The server later confirms which input sequence it processed.
	void PredictLocalPlayer()
	{
		if (!GetNetwork().IsReady()) return;
		u16 netid = GetNetwork().GetLocalNetid();
		if (netid == GE_NULL_ID) return;
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null || !entity.alive.Get()) return;

		prediction.Push(local_input);
		entity.ApplyPrediction(local_input);
	}

	// Rewind to the authoritative state, then replay every input the server
	// had not consumed yet. This is what makes prediction converge.
	void OnLocalState(u32 seq, Vec3f position, Vec3f velocity, bool grounded)
	{
		if (!prediction.Acknowledge(seq)) return;

		u16 netid = GetNetwork().GetLocalNetid();
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null) return;

		entity.predicted = true;
		entity.has_interp = false;
		entity.SetPosition(position);
		entity.vel_x.Set(velocity.x);
		entity.vel_y.Set(velocity.y);
		entity.vel_z.Set(velocity.z);
		entity.grounded.Set(grounded);
		entity.jump_was_held = local_jump_held;
		entity.health.Set(local_health);
		entity.alive.Set(local_alive);
		entity.kills.Set(local_kills);
		entity.deaths.Set(local_deaths);

		for (uint i = 0; i < prediction.Size(); i++)
			entity.ApplyPrediction(prediction.Get(i).input);
	}

	bool GetPlayerState(u16 netid, u32&out seq, Vec3f&out position,
		Vec3f&out velocity, bool&out grounded)
	{
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null) return false;
		seq = entity.last_input_seq;
		position = entity.GetPosition();
		velocity = Vec3f(entity.vel_x.Get(), entity.vel_y.Get(), entity.vel_z.Get());
		grounded = entity.grounded.Get();
		return true;
	}

	// Combat state is game-owned; the engine only carries the packet.
	void WritePlayerState(u16 netid, CBitStream@ stream)
	{
		if (stream is null) return;
		PlayerEntity@ entity = cast<PlayerEntity>(entities.GetPlayerEntity(netid));
		if (entity is null)
		{
			stream.write_u16(0);
			stream.write_bool(false);
			stream.write_u16(0);
			stream.write_u16(0);
			return;
		}
		stream.write_u16(entity.health.Get());
		stream.write_bool(entity.alive.Get());
		stream.write_u16(entity.kills.Get());
		stream.write_u16(entity.deaths.Get());
		stream.write_bool(entity.last_input.Has(InputBit::jump));
	}

	void ReadPlayerState(CBitStream@ stream)
	{
		if (stream is null) return;
		local_health = stream.read_u16();
		local_alive = stream.read_bool();
		local_kills = stream.read_u16();
		local_deaths = stream.read_u16();
		local_jump_held = stream.read_bool();
	}

	void TickServer()
	{
		EnsurePlayerEntities();
		GetPhysics().Step(1.0f / float(getTicksASecond()));
		entities.Tick();
		TickPlayerPickups(entities);
		TickPlayerFiring(entities);
		ResolveProjectileHits(entities);
	}

	void TickClient()
	{
		CPlayer@ local = getLocalPlayer();
		if (local is null) return;

		// Keep the camera still until the welcome baseline has created the
		// local entity; otherwise every join looks like a missing-entity bug.
		if (!GetNetwork().IsReady()) return;

		u16 local_netid = GetNetwork().GetLocalNetid();
		if (local_netid == GE_NULL_ID) return;
		Entity@ entity = entities.GetPlayerEntity(local_netid);
		if (entity is null) return;

		PlayerEntity@ player = cast<PlayerEntity>(entity);
		if (player is null) return;

		player.local_third_person = input_controller.third_person;
		float dt = 1.0f / float(getTicksASecond());
		if (!cam_state_ready)
			player.ResetViewEffects();
		player.UpdateViewEffects(local_input, dt);
		float strafe_roll = player.GetStrafeRoll();

		// Prediction runs at the fixed 30 Hz tick. Keep the previous/current
		// camera state so the view can interpolate at render rate.
		Vec3f current_pos = player.GetPosition();
		bool alive = player.alive.Get();
		bool snapped = !cam_state_ready
			|| alive != cam_was_alive
			|| (current_pos - cam_to_pos).Length() > 4.0f;
		if (snapped)
		{
			cam_from_pos = current_pos;
			cam_to_pos = current_pos;
			cam_from_yaw = input_controller.yaw;
			cam_to_yaw = input_controller.yaw;
			cam_from_pitch = input_controller.pitch;
			cam_to_pitch = input_controller.pitch;
			cam_from_roll = strafe_roll;
			cam_to_roll = strafe_roll;
			cam_state_ready = true;
		}
		else
		{
			cam_from_pos = cam_to_pos;
			cam_to_pos = current_pos;
			cam_from_yaw = cam_to_yaw;
			cam_to_yaw = input_controller.yaw;
			cam_from_pitch = cam_to_pitch;
			cam_to_pitch = input_controller.pitch;
			cam_from_roll = cam_to_roll;
			cam_to_roll = strafe_roll;
		}
		cam_was_alive = alive;
	}

	void UpdateCamera(float render_tick)
	{
		CPlayer@ local = getLocalPlayer();
		if (local is null || !GetNetwork().IsReady()) return;

		u16 local_netid = GetNetwork().GetLocalNetid();
		if (local_netid == GE_NULL_ID) return;
		Entity@ entity = entities.GetPlayerEntity(local_netid);
		if (entity is null || !cam_state_ready) return;
		PlayerEntity@ player = cast<PlayerEntity>(entity);
		if (player is null) return;

		float alpha = InterpFactor();
		float yaw_deg = cam_from_yaw + (cam_to_yaw - cam_from_yaw) * alpha;
		float pitch_deg = cam_from_pitch + (cam_to_pitch - cam_from_pitch) * alpha;
		float roll_deg = cam_from_roll + (cam_to_roll - cam_from_roll) * alpha;
		Vec3f bob = player.GetViewBobOffset(alpha);
		Quaternion orientation = ViewOrientation(yaw_deg, pitch_deg, roll_deg);
		Vec3f right = ViewRight(orientation);

		Vec3f cam_pos = cam_from_pos.Lerp(cam_to_pos, alpha);
		Vec3f pivot = cam_pos
			+ Vec3f(0.0f, PLAYER_EYE_HEIGHT + bob.y, 0.0f) + right * bob.x;
		camera.position = pivot;
		if (input_controller.third_person)
		{
			Vec3f forward = ViewForward(orientation);
			Vec3f desired = ViewThirdPersonCameraPosition(pivot, forward, right,
				THIRD_PERSON_CAMERA_DISTANCE, THIRD_PERSON_CAMERA_SHOULDER);
			camera.position = desired;
			if (!input_controller.noclip)
			{
				PhysicsHit@ hit = GetPhysics().Raycast(pivot, desired,
					PHYS_LAYER_WORLD);
				if (hit.hit)
				{
					float boom_length = (desired - pivot).Length();
					float safe_distance = Maths::Max(0.0f,
						hit.distance - THIRD_PERSON_CAMERA_MARGIN);
					if (boom_length > 0.0001f)
						camera.position = pivot + (desired - pivot)
							* (safe_distance / boom_length);
				}
			}
		}
		camera.angle = orientation;
	}

	void Render(float render_tick)
	{
		if (getLocalPlayer() is null) return;
		UpdateCamera(render_tick);
		g_water_camera_x = camera.position.x;
		g_water_camera_y = camera.position.y;
		g_water_camera_z = camera.position.z;
		g_water_time = float(render_tick) / float(getTicksASecond());

		float[] model;
		Matrix::MakeIdentity(model);

		float[] view = camera.getViewMatrix();

		float[] projection;
		Matrix::MakeIdentity(projection);
		Matrix::MakePerspective(projection,
			Maths::Pi / 180.0f * 90.0f,
			float(getScreenWidth()) / float(getScreenHeight()),
			GE_DEPTH_NEAR, GE_DEPTH_FAR);

		// Background entities set up their own view/depth state. Restore the
		// world transform and clear depth before drawing the actual scene.
		entities.RenderBackground(render_tick);

		Render::SetTransform(model, view, projection);
		Render::SetAlphaBlend(false);
		Render::SetZBuffer(true, true);
		Render::ClearZ();
		RenderMapMesh();
		entities.Render(render_tick);
		if (water_mesh !is null)
		{
			// Draw the translucent surface after opaque world geometry and
			// entities so they remain visible through it. Depth testing keeps
			// walls and terrain in front of the water opaque; no depth writes
			// prevents the water from masking anything behind/below it.
			Render::SetTransform(model, view, projection);
			SetShaderTint(SColor(0xffffffff));
			Render::SetAlphaBlend(true);
			Render::SetZBuffer(true, false);
			water_mesh.RenderMeshWithMaterial();
			Render::SetZBuffer(true, true);
			Render::SetAlphaBlend(false);
		}
		if (IsShowingCollision())
			DrawPhysicsDebug(GetPhysics());

		// Do not leak the 3D camera transform into KAG's 2D HUD layers.
		Render::SetTransformScreenspace();

		DrawDemoHUD(this, local_input_seq, prediction.last_acked,
			prediction.Size(), input_controller.third_person,
			input_controller.noclip);
	}

	void EnsureMapMesh()
	{
		if (map_mesh !is null || terrain_mesh !is null || water_mesh !is null
			|| level_data is null)
			return;
		bool has_static = level_data.mesh_vertices.size() >= 3
			&& level_data.mesh_indices.size() >= 3;
		bool has_terrain = level_data.terrain_mesh_vertices.size() >= 3
			&& level_data.terrain_indices.size() >= 3;
		bool has_water = level_data.water_mesh_vertices.size() >= 3
			&& level_data.water_indices.size() >= 3;
		if (!has_static && !has_terrain && !has_water) return;

		SMaterial material;
		material.DisableAllFlags();
		bool has_lightmap = false;
		if (level_data.lightmap_path.size() > 0
			&& Texture::createFromFile("goldenengine_level_lightmap",
				level_data.lightmap_path))
		{
			material.AddTexture("goldenengine_level_lightmap", 0);
			has_lightmap = true;
		}
		if (!has_lightmap)
			material.AddTexture("pixel.png", 0);
		else
		{
			// Lightmaps are low-resolution baked lighting: linear filtering
			// hides luxel edges instead of showing them as hard pixels. Do not
			// enable mipmaps for the atlas: lower mip levels span across tile
			// gutters and pull in neighboring lightmaps, which shows up as
			// seams on large surfaces.
			material.SetFlag(SMaterial::BILINEAR_FILTER, true);
			material.SetLayerBilinearFilter(0, true);
		}
		material.SetFlag(SMaterial::COLOR_MASK, true);
		material.SetFlag(SMaterial::LIGHTING, false);
		material.SetFlag(SMaterial::ZBUFFER, true);
		material.SetFlag(SMaterial::ZWRITE_ENABLE, true);
		material.SetFlag(SMaterial::BACK_FACE_CULLING, false);
		material.SetFlag(SMaterial::FOG_ENABLE, false);
		material.SetMaterialType(SMaterial::SOLID);
		if (g_shaders !is null)
		{
			ShaderProgram@ unlit = g_shaders.Get("unlit");
			if (unlit !is null)
				material.SetShader(unlit.GetHandle());
		}

		if (has_static)
		{
			@map_mesh = SMesh();
			map_mesh.SetMaterial(material);
			map_mesh.SetVertex(level_data.mesh_vertices);
			map_mesh.SetIndices(level_data.mesh_indices);
			map_mesh.SetDirty(SMesh::VERTEX_INDEX);
			map_mesh.SetHardwareMapping(SMesh::STATIC);
			map_mesh.BuildMesh();
		}
		if (has_terrain)
		{
			@terrain_mesh = SMesh();
			terrain_mesh.SetMaterial(material);
			terrain_mesh.SetVertex(level_data.terrain_mesh_vertices);
			terrain_mesh.SetIndices(level_data.terrain_indices);
			terrain_mesh.SetDirty(SMesh::VERTEX_INDEX);
			terrain_mesh.SetHardwareMapping(SMesh::STATIC);
			terrain_mesh.BuildMesh();
		}
		if (has_water)
		{
			// Water samples the sunset sky cross as a reflection environment.
			// It is a 2D atlas because custom uniforms cannot bind samplers in
			// KAG; the water shader converts a reflected world direction to UVs.
			SMaterial water_material;
			water_material.DisableAllFlags();
			water_material.AddTexture(AssetTexturePath("SkyBox.png"), 0);
			water_material.SetFlag(SMaterial::COLOR_MASK, true);
			water_material.SetFlag(SMaterial::LIGHTING, false);
			water_material.SetFlag(SMaterial::TEXTURE_WRAP, false);
			water_material.SetFlag(SMaterial::BILINEAR_FILTER, true);
			water_material.SetLayerBilinearFilter(0, true);
			water_material.SetFlag(SMaterial::USE_MIP_MAPS, false);
			water_material.SetFlag(SMaterial::ZBUFFER, true);
			water_material.SetFlag(SMaterial::ZWRITE_ENABLE, false);
			water_material.SetFlag(SMaterial::BACK_FACE_CULLING, false);
			water_material.SetFlag(SMaterial::FOG_ENABLE, false);
			water_material.SetFlag(SMaterial::BLEND_OPERATION, true);
			water_material.SetMaterialType(SMaterial::SOLID);
			water_material.SetBlendOperation(SMaterial::ADD);
			if (g_shaders !is null)
			{
				ShaderProgram@ water = g_shaders.Get("water");
				if (water !is null && water.IsValid())
					water_material.SetShader(water.GetHandle());
			}

			@water_mesh = SMesh();
			water_mesh.SetMaterial(water_material);
			water_mesh.SetVertex(level_data.water_mesh_vertices);
			water_mesh.SetIndices(level_data.water_indices);
			water_mesh.SetDirty(SMesh::VERTEX_INDEX);
			water_mesh.SetHardwareMapping(SMesh::STATIC);
			water_mesh.BuildMesh();
		}
	}

	void RenderMapMesh()
	{
		if (level_data is null) return;
		if (level_data.mesh_vertices.size() == 0
			&& level_data.terrain_mesh_vertices.size() == 0
			&& level_data.water_mesh_vertices.size() == 0) return;
		EnsureMapMesh();
		if (map_mesh is null && terrain_mesh is null && water_mesh is null)
			return;

		float[] identity;
		Matrix::MakeIdentity(identity);
		Render::SetModelTransform(identity);
		SetShaderTint(SColor(0xffffffff));
		if (map_mesh !is null) map_mesh.RenderMeshWithMaterial();
		if (terrain_mesh !is null) terrain_mesh.RenderMeshWithMaterial();
	}

	void OnPlayerJoinServer(CPlayer@ player)
	{
		if (player !is null)
			Print("[GE] player joined: " + player.getUsername()
				+ " netid=" + player.getNetworkID(), PrintColor::WHT);
		EnsurePlayerEntity(player);
	}

	void OnPlayerLeaveServer(CPlayer@ player)
	{
		if (player is null) return;
		Entity@ entity = entities.GetPlayerEntity(player.getNetworkID());
		if (entity !is null)
		{
			PlayerEntity@ departing = cast<PlayerEntity>(entity);
			if (departing !is null)
				departing.ReleasePickup(GetPhysics(), false);
			entities.Remove(entity.id);
		}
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
		Vec3f spawn = PlayerSpawnPosition(netid);
		if (spawn_points.size() > 0)
			spawn = spawn_points[0] + Vec3f(float(int(netid) - 1) * 0.8f, 0.0f, 0.0f);
		entity.SetPosition(spawn);
		entity.SetName(player.getUsername());
		entities.Add(entity);
	}
};


// Client side of the protocol. There is no client instance on localhost; a
// localhost player is both the authority and the viewer in one script context.

class NetworkClient
{
	Game@ game;

	bool hello_sent = false;
	bool welcomed = false;
	bool ready = false;
	bool fatal = false;

	u32 server_tick = 0;
	float tick_offset = 0.0f;
	float interpolation_delay = 1.0f;
	bool clock_anchored = false;

	u32 last_snapshot_tick = 0;
	u32 hello_timer = 0;
	u16 my_netid = GE_NULL_ID;

	NetworkClient(Game@ _game)
	{
		@game = _game;
		interpolation_delay = float(SnapshotIntervalTicks());
	}

	void HandleCommand(u8 cmd, CBitStream@ stream)
	{
		if (stream is null) return;
		if (game is null)
		{
			Print("[GE] NetClient::HandleCommand with null game", PrintColor::RED);
			return;
		}

		if (cmd == net_cmds.welcome)
		{
			u32 schema = stream.read_u32();
			u16 protocol = stream.read_u16();
			u32 tick = stream.read_u32();
			u16 netid = stream.read_u16();
			u16 entity_count = stream.read_u16();

			if (protocol != GE_PROTOCOL_VERSION)
			{
				Print("[GE] protocol mismatch, server=" + protocol + " client=" + GE_PROTOCOL_VERSION, PrintColor::RED);
				fatal = true;
				return;
			}
			if (schema != game.registry.GlobalSchemaHash())
			{
				Print("[GE] schema mismatch, server=" + schema + " client=" + game.registry.GlobalSchemaHash(), PrintColor::RED);
				fatal = true;
				return;
			}

			my_netid = netid;
			server_tick = tick;
			interpolation_delay = float(SnapshotIntervalTicks());
			tick_offset = float(tick) - game.GetLocalRenderTick();
			clock_anchored = false;
			welcomed = true;
			ready = false;
			last_snapshot_tick = 0;

			game.OnClientReset();
			game.entities.Reset();
			SendAck();
			Print("[GE] welcomed by server, netid=" + netid + " entities=" + entity_count + " schema=" + schema, PrintColor::GRN);
		}
		else if (cmd == net_cmds.baseline)
		{
			if (!welcomed) return;
			ReadBaseline(stream, server_tick);
		}
		else if (cmd == net_cmds.baseline_done)
		{
			if (!welcomed) return;
			u32 tick = stream.read_u32();
			server_tick = tick;
			ready = true;
			Print("[GE] baseline complete", PrintColor::GRN);
		}
		else if (cmd == net_cmds.snapshot)
		{
			if (!ready || fatal) return;
			u32 tick = stream.read_u32();
			if (tick <= last_snapshot_tick) return;
			last_snapshot_tick = tick;
			server_tick = tick;

			// Keep the free-running render clock close to the snapshot stream.
			// A clock that drifts ahead of the newest snapshot makes players
			// sit still until the next packet (or makes projectiles extrapolate).
			float local_render = game.GetLocalRenderTick();
			float current_render = local_render + tick_offset - interpolation_delay;
			float target_render = float(tick) - interpolation_delay;
			float error = current_render - target_render;
			float abs_error = error < 0.0f ? -error : error;
			if (!clock_anchored || abs_error > 0.5f)
			{
				tick_offset -= error;
				clock_anchored = true;
			}
			else if (abs_error > 0.02f)
			{
				// Track the snapshot timeline in both directions. If the render
				// clock drifts ahead of the newest snapshot, interpolation clamps
				// and moving entities freeze between packets; if it falls behind,
				// remote entities render increasingly old snapshots.
				tick_offset -= error * 0.25f;
			}

			ReadSnapshot(stream, tick);
			SendSnapshotAck(tick);
		}
		else if (cmd == net_cmds.input_state)
		{
			u16 netid = stream.read_u16();
			if (netid != my_netid) return;
			if (!ready || fatal) return;
			u32 seq = stream.read_u32();
			stream.read_u32(); // server tick
			Vec3f position;
			position.x = stream.read_f32();
			position.y = stream.read_f32();
			position.z = stream.read_f32();
			Vec3f velocity;
			velocity.x = stream.read_f32();
			velocity.y = stream.read_f32();
			velocity.z = stream.read_f32();
			bool grounded = stream.read_bool();
			game.ReadPlayerState(stream);
			game.OnLocalState(seq, position, velocity, grounded);
		}
		else if (cmd == net_cmds.reject)
		{
			u32 server_schema = stream.read_u32();
			u16 server_protocol = stream.read_u16();
			u8 reason = stream.read_u8();
			Print("[GE] rejected by server, schema=" + server_schema
				+ " protocol=" + server_protocol + " reason=" + reason,
				PrintColor::RED);
			fatal = true;
		}
	}

	// Baseline/snapshot decoding lives here so entity creation uses the live
	// Game object directly (game.Create), not an interface handle.
	private void ReadBaseline(CBitStream@ stream, u32 tick)
	{
		stream.read_u16(); // start
		u16 count = stream.read_u16();
		for (uint i = 0; i < count; i++)
		{
			u16 id = stream.read_u16();
			u16 type = stream.read_u16();
			u16 owner = stream.read_u16();

			Entity@ entity = game.entities.Get(id);
			if (entity is null)
			{
				@entity = game.Create(type);
				if (entity is null)
				{
					error("Unknown entity type in baseline: " + type);
					continue;
				}
				entity.id = id;
				entity.type = type;
				entity.owner_netid = owner;
				game.entities.Add(entity);
			}
			entity.ReadBaseline(stream, tick);
		}
	}

	private void ReadSnapshot(CBitStream@ stream, u32 tick)
	{
		u16 remove_count = stream.read_u16();
		for (uint i = 0; i < remove_count; i++)
			game.entities.Remove(stream.read_u16());

		u16 count = stream.read_u16();
		for (uint i = 0; i < count; i++)
		{
			u16 id = stream.read_u16();
			u16 type = stream.read_u16();
			u16 owner = stream.read_u16();
			u32 lo = stream.read_u32();
			u32 hi = stream.read_u32();

			Entity@ entity = game.entities.Get(id);
			if (entity is null)
			{
				@entity = game.Create(type);
				if (entity is null)
				{
					error("Unknown entity type in snapshot: " + type);
					return;
				}
				entity.id = id;
				entity.type = type;
				game.entities.Add(entity);
			}
			entity.owner_netid = owner;

			// The local player is simulated by prediction; authoritative
			// corrections arrive in the input_state packet instead.
			if (owner == my_netid && entity.local_owner_predicted)
			{
				entity.ReadSnapshotSkipped(stream, lo, hi);
				continue;
			}
			entity.ReadSnapshot(stream, lo, hi, tick);
		}
	}

	void PostTick()
	{
		if (fatal) return;

		CPlayer@ local = getLocalPlayer();
		if (local is null) return;
		my_netid = local.getNetworkID();

		if (!welcomed)
		{
			hello_timer++;
			if (!hello_sent || hello_timer > 60)
			{
				SendHello();
				hello_timer = 0;
			}
			return;
		}

		if (ready)
			SendInput();
	}

	float GetRenderTick()
	{
		if (!welcomed) return game.GetLocalRenderTick();
		return game.GetLocalRenderTick() + tick_offset - interpolation_delay;
	}

	u32 GetServerTick()
	{
		return server_tick;
	}

	u16 GetMyNetid()
	{
		return my_netid;
	}

	bool IsReady()
	{
		return ready && !fatal;
	}

	private void SendHello()
	{
		CPlayer@ local = getLocalPlayer();
		if (local is null) return;

		CBitStream stream;
		stream.write_u16(GE_PROTOCOL_VERSION);
		stream.write_u32(game.registry.GlobalSchemaHash());
		stream.write_u16(local.getNetworkID());
		getRules().SendCommand(net_cmds.hello, stream);
		hello_sent = true;
	}

	private void SendAck()
	{
		CBitStream stream;
		stream.write_u16(my_netid);
		getRules().SendCommand(net_cmds.ack, stream);
	}

	private void SendSnapshotAck(u32 tick)
	{
		CBitStream stream;
		stream.write_u16(my_netid);
		stream.write_u32(tick);
		getRules().SendCommand(net_cmds.snapshot_ack, stream);
	}

	private void SendInput()
	{
		CBitStream stream;
		stream.write_u16(my_netid);
		stream.write_u32(game.local_input.seq);
		game.local_input.Write(stream);
		getRules().SendCommand(net_cmds.input, stream);
	}
};

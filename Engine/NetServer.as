
// Authoritative server side of the GoldenEngine protocol.

class ServerPeer
{
	u16 netid = GE_NULL_ID;
	bool welcomed = false;
	bool baseline_done = false;
	u32 last_input_seq = 0;
	u32 last_state_seq = 0;
	u32 last_ack_tick = 0;
	u32 last_resync_tick = 0;
	u32 welcome_tick = 0;
	bool got_ack = false;
	bool entity_ready = false;
	bool has_input = false;
	InputState input;
};

class NetworkServer
{
	Game@ game;
	private ServerPeer@[] peers;

	NetworkServer(Game@ _game)
	{
		@game = _game;
	}

	void Reset()
	{
		peers.clear();
	}

	ServerPeer@ FindPeer(u16 netid)
	{
		for (uint i = 0; i < peers.size(); i++)
			if (peers[i].netid == netid) return peers[i];
		return null;
	}

	ServerPeer@ EnsurePeer(u16 netid)
	{
		ServerPeer@ peer = FindPeer(netid);
		if (peer is null)
		{
			@peer = ServerPeer();
			peer.netid = netid;
			peers.push_back(peer);
		}
		return peer;
	}

	bool HasPeers()
	{
		return peers.size() > 0;
	}

	void OnPlayerJoin(CPlayer@ player)
	{
		if (player is null) return;
		if (player.isMyPlayer()) return; // localhost: local player is simulated directly
		u16 netid = player.getNetworkID();
		ServerPeer@ peer = EnsurePeer(netid);

		// KAG fires onNewPlayerJoin once. The client's hello is the reliable
		// "my scripts are ready for a baseline" signal; send the welcome there
		// so a client that is still loading cannot miss a one-shot welcome.
		// Guard against a join event arriving after hello already did this.
		if (peer.entity_ready) return;

		peer.welcomed = false;
		peer.baseline_done = false;
		peer.has_input = false;
		peer.last_ack_tick = 0;
		peer.last_resync_tick = 0;
		peer.welcome_tick = 0;
		peer.got_ack = false;
		game.OnPlayerJoinServer(player);
		peer.entity_ready = true;
	}

	void OnPlayerLeave(CPlayer@ player)
	{
		if (player is null) return;
		u16 netid = player.getNetworkID();
		for (uint i = 0; i < peers.size(); i++)
		{
			if (peers[i].netid == netid)
			{
				peers.removeAt(i);
				break;
			}
		}
		game.OnPlayerLeaveServer(player);
	}

	void HandleCommand(u8 cmd, CBitStream@ stream)
	{
		if (stream is null) return;

		if (cmd == net_cmds.hello)
		{
			u16 protocol = stream.read_u16();
			u32 schema = stream.read_u32();
			u16 netid = stream.read_u16();
			CPlayer@ player = getPlayerByNetworkId(netid);
			if (player is null) return;

			if (protocol != GE_PROTOCOL_VERSION
				|| schema != game.registry.GlobalSchemaHash())
			{
				CBitStream reject;
				reject.write_u32(game.registry.GlobalSchemaHash());
				reject.write_u16(GE_PROTOCOL_VERSION);
				reject.write_u8(1);
				SendTo(player, net_cmds.reject, reject);
				Print("[GE] rejecting netid=" + netid
					+ " protocol=" + protocol + " schema=" + schema,
					PrintColor::RED);
				return;
			}

			ServerPeer@ peer = EnsurePeer(netid);
			if (!peer.entity_ready)
			{
				game.OnPlayerJoinServer(player);
				peer.entity_ready = true;
			}

			// A client that already has a baseline must not be reset by a
			// duplicate/retransmitted hello. A client that is still waiting
			// for its welcome retries after a couple of seconds.
			if (peer.welcomed && peer.baseline_done) return;
			u32 tick = game.entities.GetTick();
			if (peer.welcomed && tick - peer.welcome_tick < SnapshotIntervalTicks() * 30) return;

			peer.welcomed = false;
			peer.baseline_done = false;
			peer.last_ack_tick = 0;
			peer.last_resync_tick = 0;
			peer.welcome_tick = 0;
			peer.got_ack = false;
			SendWelcome(player, peer);
		}
		else if (cmd == net_cmds.ack)
		{
			u16 netid = stream.read_u16();
			ServerPeer@ peer = FindPeer(netid);
			if (peer !is null) peer.baseline_done = true;
		}
		else if (cmd == net_cmds.snapshot_ack)
		{
			u16 netid = stream.read_u16();
			u32 tick = stream.read_u32();
			ServerPeer@ peer = FindPeer(netid);
			if (peer is null) return;
			peer.got_ack = true;
			if (tick > peer.last_ack_tick) peer.last_ack_tick = tick;
		}
		else if (cmd == net_cmds.input)
		{
			u16 netid = stream.read_u16();
			ServerPeer@ peer = FindPeer(netid);
			if (peer is null) return;

			u32 seq = stream.read_u32();
			InputState input;
			if (!input.Read(stream)) return;
			if (seq <= peer.last_input_seq && peer.has_input) return;

			input.seq = seq;
			peer.last_input_seq = seq;
			peer.input = input;
			peer.has_input = true;
		}
	}

	bool GetInput(u16 netid, InputState& result)
	{
		ServerPeer@ peer = FindPeer(netid);
		if (peer is null || !peer.has_input) return false;
		result = peer.input;
		return true;
	}

	void SendWelcome(CPlayer@ player, ServerPeer@ peer)
	{
		peer.baseline_done = false;
		peer.last_input_seq = 0;
		peer.has_input = false;
		peer.last_state_seq = 0;
		game.ResetPlayerInput(peer.netid);
		CBitStream welcome;
		welcome.write_u32(game.registry.GlobalSchemaHash());
		welcome.write_u16(GE_PROTOCOL_VERSION);
		welcome.write_u32(game.entities.GetTick());
		welcome.write_u16(player.getNetworkID());
		welcome.write_u16(u16(game.entities.GetAll().size()));
		SendTo(player, net_cmds.welcome, welcome);

		Entity@[]@ all = game.entities.GetAll();
		uint total = all.size();
		uint start = 0;
		while (start < total)
		{
			uint count = total - start;
			if (count > GE_BASELINE_CHUNK) count = GE_BASELINE_CHUNK;

			CBitStream chunk;
			game.entities.WriteBaselineChunk(chunk, start, count);
			SendTo(player, net_cmds.baseline, chunk);
			start += count;
		}

		CBitStream done;
		done.write_u32(game.entities.GetTick());
		SendTo(player, net_cmds.baseline_done, done);

		peer.welcomed = true;
		peer.welcome_tick = game.entities.GetTick();
		peer.last_ack_tick = peer.welcome_tick;
		peer.last_resync_tick = peer.welcome_tick;
		peer.got_ack = false;
	}

	void PostTick()
	{
		if (!HasPeers()) return;

		u32 interval = SnapshotIntervalTicks();
		u32 tick = game.entities.GetTick();
		if (tick % interval != 0) return;

		CBitStream snapshot;
		snapshot.write_u32(tick);
		game.entities.WriteSnapshot(snapshot);
		Broadcast(net_cmds.snapshot, snapshot);

		// A client that stops acknowledging snapshots has missed one or more
		// delta packets. Re-send a full baseline instead of trying to repair
		// the delta history; the client resets its replica set on welcome.
		u32 timeout = interval * 30;      // 2 s at 30 Hz: a lost snapshot burst
		u32 grace = interval * 300;       // 20 s at 30 Hz: allow the client to finish loading
		for (uint i = 0; i < peers.size(); i++)
		{
			ServerPeer@ peer = peers[i];
			if (!peer.welcomed) continue;
			if (!peer.got_ack && tick - peer.welcome_tick < grace) continue;
			if (tick <= peer.last_ack_tick) continue;
			if (tick - peer.last_ack_tick < timeout) continue;
			if (tick - peer.last_resync_tick < timeout) continue;

			CPlayer@ player = getPlayerByNetworkId(peer.netid);
			if (player is null) continue;
			Print("[GE] resyncing netid=" + peer.netid + " last_ack=" + peer.last_ack_tick, PrintColor::WHT);
			SendWelcome(player, peer);
		}

		// Per-tick authoritative state for client-side prediction. This is
		// separate from the snapshot stream because it must be tied to the
		// exact input sequence the server consumed.
		for (uint i = 0; i < peers.size(); i++)
		{
			ServerPeer@ peer = peers[i];
			if (!peer.welcomed || !peer.entity_ready) continue;
			CPlayer@ player = getPlayerByNetworkId(peer.netid);
			if (player is null) continue;

			u32 seq;
			Vec3f position;
			Vec3f velocity;
			bool grounded;
			if (!game.GetPlayerState(peer.netid, seq, position, velocity, grounded))
				continue;
			if (seq == 0 || seq <= peer.last_state_seq) continue;
			peer.last_state_seq = seq;

			CBitStream state;
			state.write_u16(peer.netid);
			state.write_u32(seq);
			state.write_u32(tick);
			state.write_f32(position.x);
			state.write_f32(position.y);
			state.write_f32(position.z);
			state.write_f32(velocity.x);
			state.write_f32(velocity.y);
			state.write_f32(velocity.z);
			state.write_bool(grounded);
			game.WritePlayerState(peer.netid, state);
			SendTo(player, net_cmds.input_state, state);
		}
	}

	private void SendTo(CPlayer@ player, u8 cmd, CBitStream@ stream)
	{
		getRules().SendCommand(cmd, stream, player);
	}

	private void Broadcast(u8 cmd, CBitStream@ stream)
	{
		getRules().SendCommand(cmd, stream, true);
	}
};

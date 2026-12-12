
// Thin facade that owns the server/client objects and routes KAG commands.
// There is no NetworkClient on localhost: one context is both sides.

class Network
{
	Game@ game;
	NetworkServer@ server;
	NetworkClient@ client;
	bool attached = false;
	uint schema = 0;

	void Attach(Game@ _game)
	{
		@game = _game;
		@server = null;
		@client = null;

		CRules@ rules = getRules();
		net_cmds.Register(rules);

		if (isServer())
			@server = NetworkServer(game);
		else if (isClient())
			@client = NetworkClient(game);

		schema = game.registry.GlobalSchemaHash();
		attached = true;

		Print("[GE] role=" + RoleName()
			+ " server=" + (isServer() ? 1 : 0)
			+ " client=" + (isClient() ? 1 : 0)
			+ " schema=" + schema
			+ " entity_types=" + game.registry.infos.size(), PrintColor::GRN);
	}

	void PreTick() {}

	void PostTick()
	{
		if (client !is null) client.PostTick();
		if (server !is null) server.PostTick();
	}

	void HandleCommand(u8 cmd, CBitStream@ stream)
	{
		if (!attached || stream is null) return;

		if (server !is null && isServer())
		{
			if (cmd == net_cmds.hello || cmd == net_cmds.ack || cmd == net_cmds.input || cmd == net_cmds.snapshot_ack)
			{
				server.HandleCommand(cmd, stream);
				return;
			}
		}

		if (client !is null && isClient())
		{
			if (cmd == net_cmds.welcome
				|| cmd == net_cmds.baseline
				|| cmd == net_cmds.baseline_done
				|| cmd == net_cmds.snapshot
				|| cmd == net_cmds.input_state
				|| cmd == net_cmds.reject)
			{
				client.HandleCommand(cmd, stream);
				return;
			}
		}
	}

	void OnPlayerJoin(CPlayer@ player)
	{
		if (server !is null && isServer())
			server.OnPlayerJoin(player);
	}

	void OnPlayerLeave(CPlayer@ player)
	{
		if (server !is null && isServer())
			server.OnPlayerLeave(player);
	}

	bool GetInput(u16 netid, InputState& result)
	{
		if (!isServer()) return false;

		if (isClient() && game !is null)
		{
			CPlayer@ local = getLocalPlayer();
			if (local !is null && local.getNetworkID() == netid)
			{
				result = game.local_input;
				return game.has_local_input;
			}
		}

		if (server !is null)
			return server.GetInput(netid, result);

		return false;
	}

	float GetRenderTick()
	{
		if (client !is null)
			return client.GetRenderTick();
		if (game !is null)
			return game.GetLocalRenderTick();
		return 0.0f;
	}

	float GetServerTick()
	{
		if (client !is null) return float(client.GetServerTick());
		if (game !is null) return float(game.entities.GetTick());
		return 0.0f;
	}

	bool IsClientOnly()
	{
		return client !is null;
	}

	bool IsReady()
	{
		if (client !is null) return client.IsReady();
		return game !is null;
	}

	u16 GetLocalNetid()
	{
		if (client !is null) return client.GetMyNetid();
		CPlayer@ local = getLocalPlayer();
		if (local !is null) return local.getNetworkID();
		return GE_NULL_ID;
	}
};

Network@ g_network;

Network@ GetNetwork()
{
	if (g_network is null) @g_network = Network();
	return g_network;
}

void NetworkAttach(Game@ game)
{
	GetNetwork().Attach(game);
}

void onCommand(CRules@ this, u8 cmd, CBitStream@ params)
{
	Network@ network = GetNetwork();
	network.HandleCommand(cmd, params);
}

void onNewPlayerJoin(CRules@ this, CPlayer@ player)
{
	GetNetwork().OnPlayerJoin(player);
}

void onPlayerLeave(CRules@ this, CPlayer@ player)
{
	GetNetwork().OnPlayerLeave(player);
}

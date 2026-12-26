
// Demo debug overlay. Kept as a free function so DemoGame only orchestrates
// simulation and rendering.

void DrawDemoHUD(Game@ game, u32 local_seq, u32 ack_seq, uint history_size,
	bool third_person, bool noclip)
{
	CPlayer@ local = getLocalPlayer();
	if (local is null) return;

	ImGui::SetNextWindowPos(Vec2f(10, 10), 1);
	if (!ImGui::Begin("GoldenEngine")) return;

	ImGui::Text(RoleName());
	ImGui::Text("server tick " + uint(GetNetwork().GetServerTick()));
	ImGui::Text("entities " + game.entities.GetAll().size());
	ImGui::Text("player " + local.getUsername() + " netid " + GetNetwork().GetLocalNetid());
	if (GetNetwork().IsClientOnly())
		ImGui::Text("pred seq " + local_seq + " ack " + ack_seq
			+ " history " + history_size);
	ImGui::Text(IsShowingCollision()
		? "collision hitboxes ON (F3)" : "collision hitboxes OFF (F3)");
	ImGui::Text(third_person ? "third-person camera ON (V)"
		: "third-person camera OFF (V)");
	ImGui::Text(noclip ? "noclip ON (N) - Space up / Ctrl down"
		: "noclip OFF (N)");

	Entity@ local_entity = game.entities.GetPlayerEntity(GetNetwork().GetLocalNetid());
	if (local_entity !is null)
	{
		Vec3f p = local_entity.GetRenderPosition(GetNetwork().GetRenderTick());
		ImGui::Text("pos " + formatFloat(p.x, "", 0, 1) + ", "
			+ formatFloat(p.y, "", 0, 1) + ", "
			+ formatFloat(p.z, "", 0, 1));

		PlayerEntity@ player = cast<PlayerEntity>(local_entity);
		if (player !is null)
		{
			ImGui::Text("hp " + player.health.Get() + "/" + PLAYER_MAX_HEALTH
				+ "  kills " + player.kills.Get()
				+ "  deaths " + player.deaths.Get());
			if (!player.alive.Get())
				ImGui::Text("DEAD - respawning");
		}
	}

	ImGui::End();
}

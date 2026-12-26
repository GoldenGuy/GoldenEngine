
// GoldenEngine entry script. KAG loads this file first (see Internal/CRules.cfg).
// It only owns engine lifetime: build the game, attach networking, tick and render.

#include "Maths/Maths.as"
#include "Physics.as"
#include "Debug.as"
#include "Shader.as"
#include "AssetLibrary.as"
#include "RenderUtil.as"
#include "PhysicsDebug.as"

#include "NetProtocol.as"
#include "NetCommon.as"
#include "NetField.as"
#include "SelfTest.as"

#include "Entity.as"
#include "Camera.as"
#include "Game.as"

#include "NetServer.as"
#include "NetClient.as"
#include "Networking.as"

#include "Main.as" // game-specific

Game@ game;

void onInit(CRules@ this)
{
	if (isServer())
	{
		// The terrain fuzz and rigid-body groups account for almost all of
		// startup testing time. Run them only when explicitly requested; the
		// fast groups still cover movement and query primitives on every boot.
		ConfigFile self_test_cfg;
		bool include_slow = false;
		if (self_test_cfg.loadFile("Engine/SelfTest.cfg"))
			include_slow = self_test_cfg.read_s32("include_slow", 0) != 0;
		else
			Print("[GE] self-test config missing; running fast tests only",
				PrintColor::YLW);
		RunEngineSelfTests(include_slow);
	}

	if (isClient())
		this.set_s32("render_id", -1);

	onReload(this);

	if (isServer())
		server_CreateBlob("blob"); // avoids KAG's "Connecting..." overlay
}

void onReload(CRules@ this)
{
	@game = StartGame();
	game.Init();

	// Entities and their types must exist before the schema hash is computed.
	NetworkAttach(game);

	if (isClient())
	{
		if (g_shaders is null)
			@g_shaders = ShaderLibrary();
		game.RegisterAssetCallbacks(g_shaders);
		if (!LoadShaderManifest("Game/Assets.cfg"))
			g_shaders.Compile("unlit", AssetShaderPath("unlit.vert"),
				AssetShaderPath("unlit.frag"), SMaterial::SOLID,
				@ShaderTintCallback);
	}

	Print("[GE] " + RoleName() + " ready, schema=" + game.registry.GlobalSchemaHash(), PrintColor::GRN);

	if (isClient())
	{
		int id = this.get_s32("render_id");
		if (id != -1)
			Render::RemoveScript(id);

		id = Render::addScript(Render::layer_background, getCurrentScriptName(), "Render", 0);
		this.set_s32("render_id", id);
	}
}

void onTick(CRules@ this)
{
	if (game is null) return;
	game.Tick();
	GetNetwork().PostTick();
}

void Render(int id)
{
	if (game is null) return;

	float render_tick = GetNetwork().GetRenderTick();
	game.Render(render_tick);
}

// Disable the vanilla team menu (Tab).
void ShowTeamMenu(CRules@ this) {}

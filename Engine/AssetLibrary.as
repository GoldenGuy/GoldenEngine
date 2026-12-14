
// Asset manifest and path helpers.
//
// Game assets live under Mods/GoldenEngine/Game/. Shader sources live under
// Game/Shaders/ and are addressed relative to the KAG shader search root
// (Mods/GoldenEngine/Shaders/). Keep these helpers as the single place that
// knows those paths.
//
// Game/Assets.cfg lists shader programs:
//   shader_count=N
//   shaderN_name=name
//   shaderN_vertex=file.vert
//   shaderN_fragment=file.frag
//   shaderN_base=solid
//   shaderN_callback=tint|none
//
// Shaders that need game-specific uniforms/callbacks are compiled by the game
// through Game::RegisterAssetCallbacks (called before the manifest is loaded).

const string GE_ASSET_ROOT = "Game/";
const string GE_SHADER_ROOT = "../Game/Shaders/";

string AssetTexturePath(const string&in file)
{
	return GE_ASSET_ROOT + file;
}

string AssetShaderPath(const string&in file)
{
	return GE_SHADER_ROOT + file;
}

bool LoadShaderManifest(const string&in path)
{
	ConfigFile cfg;
	if (!cfg.loadFile(path))
	{
		Print("[GE] asset manifest not found: " + path, PrintColor::YLW);
		return false;
	}

	if (g_shaders is null)
		@g_shaders = ShaderLibrary();

	int count = cfg.read_s32("shader_count", 0);
	for (int i = 0; i < count; i++)
	{
		string prefix = "shader" + i;
		string name = cfg.read_string(prefix + "_name", "");
		string vertex = cfg.read_string(prefix + "_vertex", "");
		string fragment = cfg.read_string(prefix + "_fragment", "");
		if (name.empty() || vertex.empty() || fragment.empty())
		{
			Print("[GE] asset manifest: incomplete shader entry " + i,
				PrintColor::RED);
			continue;
		}

		string base = cfg.read_string(prefix + "_base", "solid");
		SMaterial::MType base_type = SMaterial::SOLID;
		if (base == "lightmap") base_type = SMaterial::LIGHTMAP;

		string callback = cfg.read_string(prefix + "_callback", "none");
		if (callback == "tint")
			g_shaders.Compile(name, AssetShaderPath(vertex),
				AssetShaderPath(fragment), base_type, @ShaderTintCallback);
		else
			g_shaders.Compile(name, AssetShaderPath(vertex),
				AssetShaderPath(fragment), base_type);
	}
	return true;
}

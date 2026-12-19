
// Level selection. BSP maps are converted into Game/Maps/<map>/<map>_level.cfg by
// bsp_to_level.py in the game's Python folder. Physics is loaded on both sides
// so client prediction sees the same world as the server.

const string DEMO_LEVEL_PATH = "Game/Maps/gm_construct/gm_construct_level.cfg";
const string DEMO_LEVEL_DIR = "Game/Maps/gm_construct/";
const string FALLBACK_LEVEL_PATH = "Game/Maps/arena.cfg";

LevelData@ LoadDemoLevel()
{
	LevelData@ level = LoadLevelConfig(DEMO_LEVEL_PATH);
	if (level is null)
		level = LoadLevelConfig(FALLBACK_LEVEL_PATH);
	else if (level !is null && !level.lightmap_file.empty())
		level.lightmap_path = DEMO_LEVEL_DIR + level.lightmap_file;
	return level;
}

void ApplyLevelPhysics(LevelData@ level)
{
	if (level is null) return;
	for (uint i = 0; i < level.objects.size(); i++)
	{
		LevelObject@ object = level.objects[i];
		if (object is null) continue;
		if (object.kind == "box" || object.kind == "trigger")
			GetPhysics().AddBox(AABB(object.min, object.max), object.layer);
	}
	for (uint i = 0; i < level.hulls.size(); i++)
	{
		LevelHull@ hull = level.hulls[i];
		if (hull is null) continue;
		GetPhysics().AddHull(hull.vertices, hull.normals, hull.offsets,
			hull.layer);
	}
	if (level.terrain_vertices.size() >= 3
		&& level.terrain_indices.size() >= 3)
		GetPhysics().AddTerrain(level.terrain_vertices, level.terrain_indices,
			PHYS_LAYER_WORLD);
}

void SpawnLevelWorld(Game@ game, LevelData@ level)
{
	SkyboxEntity@ skybox = SkyboxEntity();
	skybox.type = 4;
	skybox.SetName("skybox");
	game.entities.Add(skybox);

	GroundEntity@ ground = GroundEntity();
	ground.type = 5;
	ground.SetPosition(Vec3f(0.0f, -0.6f, 0.0f));
	ground.SetName("ground");
	game.entities.Add(ground);

	if (level is null) return;
	for (uint i = 0; i < level.objects.size(); i++)
	{
		LevelObject@ object = level.objects[i];
		if (object is null) continue;

		if (object.kind == "prop")
		{
			PropEntity@ prop = PropEntity();
			prop.type = 1;
			prop.SetPosition(object.position);
			prop.SetName(object.name);
			game.entities.Add(prop);
		}
		else if (object.kind == "spinner")
		{
			SpinnerEntity@ spinner = SpinnerEntity();
			spinner.type = 2;
			spinner.SetPosition(object.position);
			spinner.SetName(object.name);
			game.entities.Add(spinner);
		}
	}
}

void SpawnTestCube(Game@ game, LevelData@ level)
{
	Vec3f base_position(4.0f, 3.0f, 0.0f);
	if (level !is null && level.spawns.size() > 0)
		base_position = level.spawns[0] + Vec3f(0.0f, 2.5f, 3.0f);
	float spacing = TEST_CUBE_HALF_EXTENT * 2.0f;
	for (int i = 0; i < TEST_CUBE_SPAWN_COUNT; i++)
	{
		TestCubeEntity@ cube = TestCubeEntity();
		cube.type = 6;
		cube.Begin(base_position + Vec3f(0.0f, float(i) * spacing, 0.0f));
		cube.SetName("test_cube");
		game.entities.Add(cube);
	}
}

// Fallback used only if the map file is missing or malformed.
void AddFallbackDemoPhysics()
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

void SpawnFallbackDemoWorld(Game@ game)
{
	SkyboxEntity@ skybox = SkyboxEntity();
	skybox.type = 4;
	skybox.SetName("skybox");
	game.entities.Add(skybox);

	for (int i = 0; i < 5; i++)
	{
		PropEntity@ prop = PropEntity();
		prop.type = 1;
		Vec3f pos(-6.0f + i * 3.0f, 1.0f, 16.0f);
		prop.SetPosition(pos);
		prop.SetName("prop" + i);
		game.entities.Add(prop);
	}

	SpinnerEntity@ spinner = SpinnerEntity();
	spinner.type = 2;
	Vec3f spinner_pos(0.0f, 2.0f, 14.0f);
	spinner.SetPosition(spinner_pos);
	spinner.SetName("spinner");
	game.entities.Add(spinner);

	GroundEntity@ ground = GroundEntity();
	ground.type = 5;
	ground.SetPosition(Vec3f(0.0f, -0.5f, 0.0f));
	ground.SetName("ground");
	game.entities.Add(ground);
}

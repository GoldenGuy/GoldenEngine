
// Data-driven level description. Levels are ConfigFile key/value files so maps
// can change without editing AngelScript. Physics boxes are loaded on both
// sides; props/spinners are spawned by the server only.
//
// Supported keys:
//   box_count, boxN_min=x,y,z, boxN_max=x,y,z, boxN_layer=1 (optional)
//   trigger_count, triggerN_min=..., triggerN_max=...
//   prop_count, propN_pos=x,y,z, propN_name=name (optional)
//   spinner_count, spinnerN_pos=x,y,z
//   spawn_count, spawnN_pos=x,y,z

class LevelObject
{
	string kind;
	Vec3f position;
	Vec3f min;
	Vec3f max;
	u16 layer = PHYS_LAYER_WORLD;
	string name;
};

class LevelData
{
	LevelObject@[] objects;
	Vec3f[] spawns;
};

bool ParseVec3Text(const string&in text, Vec3f&out value)
{
	string[]@ parts = text.split(",");
	if (parts is null || parts.size() != 3) return false;
	value = Vec3f(float(parseFloat(parts[0])), float(parseFloat(parts[1])),
		float(parseFloat(parts[2])));
	return true;
}

LevelObject@ MakeLevelBox(const string&in kind, const string&in prefix, int index,
	ConfigFile@ cfg, u16 default_layer)
{
	string min_key = prefix + index + "_min";
	string max_key = prefix + index + "_max";
	if (!cfg.exists(min_key) || !cfg.exists(max_key)) return null;

	Vec3f min_pos, max_pos;
	if (!ParseVec3Text(cfg.read_string(min_key), min_pos)
		|| !ParseVec3Text(cfg.read_string(max_key), max_pos))
	{
		Print("[GE] level: bad bounds for " + min_key, PrintColor::RED);
		return null;
	}

	LevelObject@ object = LevelObject();
	object.kind = kind;
	object.min = min_pos;
	object.max = max_pos;
	object.layer = u16(cfg.read_s32(prefix + index + "_layer", int(default_layer)));
	return object;
}

LevelData@ LoadLevelConfig(const string&in path)
{
	ConfigFile cfg;
	if (!cfg.loadFile(path))
	{
		Print("[GE] level: could not load " + path, PrintColor::RED);
		return null;
	}

	LevelData@ level = LevelData();

	int box_count = cfg.read_s32("box_count", 0);
	for (int i = 0; i < box_count; i++)
	{
		LevelObject@ box = MakeLevelBox("box", "box", i, cfg, PHYS_LAYER_WORLD);
		if (box !is null) level.objects.insertLast(box);
	}

	int trigger_count = cfg.read_s32("trigger_count", 0);
	for (int i = 0; i < trigger_count; i++)
	{
		LevelObject@ trigger = MakeLevelBox("trigger", "trigger", i, cfg,
			PHYS_LAYER_TRIGGER);
		if (trigger !is null)
		{
			trigger.layer = PHYS_LAYER_TRIGGER;
			level.objects.insertLast(trigger);
		}
	}

	int prop_count = cfg.read_s32("prop_count", 0);
	for (int i = 0; i < prop_count; i++)
	{
		string key = "prop" + i + "_pos";
		if (!cfg.exists(key)) continue;
		Vec3f pos;
		if (!ParseVec3Text(cfg.read_string(key), pos)) continue;
		LevelObject@ object = LevelObject();
		object.kind = "prop";
		object.position = pos;
		object.name = cfg.read_string("prop" + i + "_name", "prop" + i);
		level.objects.insertLast(object);
	}

	int spinner_count = cfg.read_s32("spinner_count", 0);
	for (int i = 0; i < spinner_count; i++)
	{
		string key = "spinner" + i + "_pos";
		if (!cfg.exists(key)) continue;
		Vec3f pos;
		if (!ParseVec3Text(cfg.read_string(key), pos)) continue;
		LevelObject@ object = LevelObject();
		object.kind = "spinner";
		object.position = pos;
		object.name = "spinner" + i;
		level.objects.insertLast(object);
	}

	int spawn_count = cfg.read_s32("spawn_count", 0);
	for (int i = 0; i < spawn_count; i++)
	{
		string key = "spawn" + i + "_pos";
		if (!cfg.exists(key)) continue;
		Vec3f pos;
		if (ParseVec3Text(cfg.read_string(key), pos))
			level.spawns.insertLast(pos);
	}

	return level;
}

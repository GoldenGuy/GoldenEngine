
// Data-driven level description. Levels are ConfigFile key/value files so maps
// can change without editing AngelScript. Physics boxes are loaded on both
// sides; props/spinners are spawned by the server only.
//
// Supported keys:
//   box_count, boxN_min=x,y,z, boxN_max=x,y,z, boxN_layer=1 (optional)
//   hull_count, hullN_verts=x,y,z;..., hullN_planes=nx,ny,nz,d;...,
//   hullN_layer=1 (optional)
//   trigger_count, triggerN_min=..., triggerN_max=...
//   prop_count, propN_pos=x,y,z, propN_name=name (optional)
//   spinner_count, spinnerN_pos=x,y,z
//   spawn_count, spawnN_pos=x,y,z
//   mesh_tri_count, mesh_triN=x,y,z,u,v,x,y,z,u,v,x,y,z,u,v,rrggbb
//   terrain_vertex_count, terrain_vertexN=x,y,z,u,v,rrggbb (indexed mesh)
//   terrain_tri_count, terrain_triN=a,b,c (indices into terrain_vertexN)
//   water_tri_count, water_triN=x,y,z,x,y,z,x,y,z (reflective surface)
//   lightmap_file=gm_construct_lightmap.png (optional, relative to level folder)

class LevelObject
{
	string kind;
	Vec3f position;
	Vec3f min;
	Vec3f max;
	u16 layer = PHYS_LAYER_WORLD;
	string name;
};

class LevelHull
{
	Vec3f[] vertices;
	Vec3f[] normals;
	float[] offsets;
	u16 layer = PHYS_LAYER_WORLD;
};

class LevelData
{
	LevelObject@[] objects;
	LevelHull@[] hulls;
	Vec3f[] spawns;
	Vertex[] mesh_vertices;
	uint16[] mesh_indices;
	Vec3f[] terrain_vertices;
	uint16[] terrain_indices;
	Vertex[] terrain_mesh_vertices;
	uint16[] water_indices;
	Vertex[] water_mesh_vertices;
	string lightmap_file;
	string lightmap_path;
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

	int hull_count = cfg.read_s32("hull_count", 0);
	for (int i = 0; i < hull_count; i++)
	{
		string verts_key = "hull" + i + "_verts";
		string planes_key = "hull" + i + "_planes";
		if (!cfg.exists(verts_key) || !cfg.exists(planes_key)) continue;

		LevelHull@ hull = LevelHull();
		string[]@ vert_parts = cfg.read_string(verts_key).split(";");
		for (uint v = 0; v < vert_parts.size(); v++)
		{
			Vec3f point;
			if (ParseVec3Text(vert_parts[v], point))
				hull.vertices.insertLast(point);
		}

		string[]@ plane_parts = cfg.read_string(planes_key).split(";");
		for (uint p = 0; p < plane_parts.size(); p++)
		{
			string[]@ parts = plane_parts[p].split(",");
			if (parts is null || parts.size() != 4) continue;
			hull.normals.insertLast(Vec3f(float(parseFloat(parts[0])),
				float(parseFloat(parts[1])), float(parseFloat(parts[2]))));
			hull.offsets.insertLast(float(parseFloat(parts[3])));
		}
		if (hull.vertices.size() < 4
			|| hull.normals.size() < 4
			|| hull.normals.size() != hull.offsets.size())
		{
			Print("[GE] level: bad hull " + i, PrintColor::RED);
			continue;
		}
		hull.layer = u16(cfg.read_s32("hull" + i + "_layer",
			int(PHYS_LAYER_WORLD)));
		level.hulls.insertLast(hull);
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

	// Static map geometry is only needed by clients that render the world.
	int tri_count = cfg.read_s32("mesh_tri_count", 0);
	level.lightmap_file = cfg.read_string("lightmap_file", "");
	if (isClient() && tri_count > 0)
	{
		for (int i = 0; i < tri_count; i++)
		{
			string text = cfg.read_string("mesh_tri" + i);
			string[]@ parts = text.split(",");
			if (parts is null || parts.size() < 16) continue;
			if (level.mesh_vertices.size() > 65000) break;

			uint base_index = level.mesh_vertices.size();
			uint color_value = 0xff000000 | uint(parseInt(parts[15], 16));
			SColor color(color_value);
			for (int k = 0; k < 3; k++)
			{
				int o = k * 5;
				Vertex v(float(parseFloat(parts[o])), float(parseFloat(parts[o + 1])),
					float(parseFloat(parts[o + 2])), float(parseFloat(parts[o + 3])),
					float(parseFloat(parts[o + 4])), color);
				level.mesh_vertices.insertLast(v);
				level.mesh_indices.insertLast(uint16(base_index + k));
			}
		}
	}

	// Reflective water is a separate client-only mesh with its own material.
	int water_tri_count = cfg.read_s32("water_tri_count", 0);
	if (isClient() && water_tri_count > 0)
	{
		for (int i = 0; i < water_tri_count; i++)
		{
			string text = cfg.read_string("water_tri" + i);
			string[]@ parts = text.split(",");
			if (parts is null || parts.size() < 9) continue;
			if (level.water_mesh_vertices.size() > 65532) break;

			uint base_index = level.water_mesh_vertices.size();
			for (int k = 0; k < 3; k++)
			{
				int o = k * 3;
				Vertex v(float(parseFloat(parts[o])),
					float(parseFloat(parts[o + 1])),
					float(parseFloat(parts[o + 2])), 0.0f, 0.0f,
					SColor(0xffffffff));
				level.water_mesh_vertices.insertLast(v);
				level.water_indices.insertLast(uint16(base_index + k));
			}
		}
		Print("[GE] level: water vertices="
			+ level.water_mesh_vertices.size() + " triangles="
			+ (level.water_indices.size() / 3));
	}

	// Displaced terrain is one indexed mesh shared by rendering and physics.
	// Positions/indices load on both sides; vertex colour/UV data only on the
	// client that draws them. The separate mesh keeps all indices uint16.
	int terrain_vertex_count = cfg.read_s32("terrain_vertex_count", 0);
	int terrain_tri_count = cfg.read_s32("terrain_tri_count", 0);
	if (terrain_vertex_count > 65535)
	{
		Print("[GE] level: terrain vertex limit exceeded", PrintColor::RED);
	}
	else if (terrain_vertex_count > 0 && terrain_tri_count > 0)
	{
		for (int i = 0; i < terrain_vertex_count; i++)
		{
			string text = cfg.read_string("terrain_vertex" + i);
			string[]@ parts = text.split(",");
			if (parts is null || parts.size() < 6) continue;
			float x = float(parseFloat(parts[0]));
			float y = float(parseFloat(parts[1]));
			float z = float(parseFloat(parts[2]));
			level.terrain_vertices.insertLast(Vec3f(x, y, z));
			if (isClient())
			{
				uint color_value = 0xff000000
					| uint(parseInt(parts[5], 16));
				Vertex vertex(x, y, z, float(parseFloat(parts[3])),
					float(parseFloat(parts[4])), SColor(color_value));
				level.terrain_mesh_vertices.insertLast(vertex);
			}
		}
		for (int i = 0; i < terrain_tri_count; i++)
		{
			string text = cfg.read_string("terrain_tri" + i);
			string[]@ parts = text.split(",");
			if (parts is null || parts.size() < 3) continue;
			int a = parseInt(parts[0]);
			int b = parseInt(parts[1]);
			int c = parseInt(parts[2]);
			if (a < 0 || b < 0 || c < 0
				|| a >= int(level.terrain_vertices.size())
				|| b >= int(level.terrain_vertices.size())
				|| c >= int(level.terrain_vertices.size()))
				continue;
			level.terrain_indices.insertLast(uint16(a));
			level.terrain_indices.insertLast(uint16(b));
			level.terrain_indices.insertLast(uint16(c));
		}
		Print("[GE] level: terrain vertices="
			+ level.terrain_vertices.size() + " triangles="
			+ (level.terrain_indices.size() / 3) + (isClient()
				? " render_vertices=" + level.terrain_mesh_vertices.size()
				: ""));
	}

	return level;
}

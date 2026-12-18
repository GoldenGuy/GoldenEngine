
// Engine-side collision debug drawing. Boxes and dynamic bodies use the cached
// wireframe cube; convex hull edges and displacement triangles are compiled
// into cached wireframe meshes whenever the physics world's revision changes.

SMesh@ g_debug_hulls_mesh;
PhysicsWorld@ g_debug_hulls_world;
uint g_debug_hulls_rev = 0xFFFFFFFF;
bool g_debug_hulls_valid = false;
SMesh@ g_debug_terrain_mesh;
PhysicsWorld@ g_debug_terrain_world;
uint g_debug_terrain_rev = 0xFFFFFFFF;
bool g_debug_terrain_valid = false;

void EnsurePhysicsHullDebugMesh(PhysicsWorld@ world)
{
	if (world is null) return;
	uint rev = world.Revision();
	if (g_debug_hulls_valid && g_debug_hulls_world is world
		&& g_debug_hulls_rev == rev)
		return;

	@g_debug_hulls_world = world;
	g_debug_hulls_rev = rev;
	g_debug_hulls_valid = true;
	@g_debug_hulls_mesh = SMesh();

	Vertex[] verts;
	uint16[] indices;
	for (uint i = 0; i < world.HullCount(); i++)
	{
		if (verts.size() > 60000) break;
		PhysicsHull@ hull = world.GetHull(i);
		if (hull is null) continue;
		for (uint e = 0; e < hull.edge_a.size(); e++)
		{
			if (verts.size() > 60000) break;
			Vec3f a = hull.vertices[hull.edge_a[e]];
			Vec3f b = hull.vertices[hull.edge_b[e]];
			uint base = verts.size();
			verts.insertLast(Vertex(a.x, a.y, a.z, 0.0f, 0.0f, SColor(0xffffffff)));
			verts.insertLast(Vertex(b.x, b.y, b.z, 0.0f, 0.0f, SColor(0xffffffff)));
			indices.insertLast(uint16(base));
			indices.insertLast(uint16(base + 1));
			indices.insertLast(uint16(base + 1));
		}
	}
	if (verts.size() == 0) return;

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("pixel.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::WIREFRAME, true);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetFlag(SMaterial::ZBUFFER, false);
	material.SetFlag(SMaterial::ZWRITE_ENABLE, false);
	material.SetMaterialType(SMaterial::SOLID);
	if (g_shaders !is null)
	{
		ShaderProgram@ unlit = g_shaders.Get("unlit");
		if (unlit !is null && unlit.IsValid())
			material.SetShader(unlit.GetHandle());
	}

	g_debug_hulls_mesh.SetMaterial(material);
	g_debug_hulls_mesh.SetVertex(verts);
	g_debug_hulls_mesh.SetIndices(indices);
	g_debug_hulls_mesh.SetDirty(SMesh::VERTEX_INDEX);
	g_debug_hulls_mesh.SetHardwareMapping(SMesh::STATIC);
	g_debug_hulls_mesh.BuildMesh();
}

void EnsurePhysicsTerrainDebugMesh(PhysicsWorld@ world)
{
	if (world is null) return;
	uint rev = world.Revision();
	if (g_debug_terrain_valid && g_debug_terrain_world is world
		&& g_debug_terrain_rev == rev)
		return;

	@g_debug_terrain_world = world;
	g_debug_terrain_rev = rev;
	g_debug_terrain_valid = true;
	@g_debug_terrain_mesh = SMesh();

	Vertex[] verts;
	uint16[] indices;
	for (uint i = 0; i < world.TerrainCount(); i++)
	{
		PhysicsTerrain@ terrain = world.GetTerrain(i);
		if (terrain is null) continue;
		if (verts.size() + terrain.vertices.size() > 65535) break;
		uint base = verts.size();
		for (uint v = 0; v < terrain.vertices.size(); v++)
		{
			Vec3f point = terrain.vertices[v];
			verts.insertLast(Vertex(point.x, point.y, point.z,
				0.0f, 0.0f, SColor(0xffffffff)));
		}
		for (uint t = 0; t < terrain.triangles.size(); t++)
			indices.insertLast(uint16(base + terrain.triangles[t]));
	}
	if (verts.size() == 0) return;

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("pixel.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::WIREFRAME, true);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetFlag(SMaterial::ZBUFFER, false);
	material.SetFlag(SMaterial::ZWRITE_ENABLE, false);
	material.SetMaterialType(SMaterial::SOLID);
	if (g_shaders !is null)
	{
		ShaderProgram@ unlit = g_shaders.Get("unlit");
		if (unlit !is null && unlit.IsValid())
			material.SetShader(unlit.GetHandle());
	}

	g_debug_terrain_mesh.SetMaterial(material);
	g_debug_terrain_mesh.SetVertex(verts);
	g_debug_terrain_mesh.SetIndices(indices);
	g_debug_terrain_mesh.SetDirty(SMesh::VERTEX_INDEX);
	g_debug_terrain_mesh.SetHardwareMapping(SMesh::STATIC);
	g_debug_terrain_mesh.BuildMesh();
}

void DrawPhysicsDebug(PhysicsWorld@ world,
	SColor box_color = SColor(0xffff8a20),
	SColor hull_color = SColor(0xff30d8ff),
	SColor body_color = SColor(0xff60ff60),
	SColor terrain_color = SColor(0xffffe040))
{
	if (world is null) return;
	EnsureCubeMeshes();

	Render::SetZBuffer(false, false);

	for (uint i = 0; i < world.BoxCount(); i++)
	{
		PhysicsBox@ box = world.GetBox(i);
		if (box is null) continue;
		Vec3f center = (box.box.min + box.box.max) * 0.5f;
		Vec3f size = box.box.max - box.box.min;
		DrawDebugCube(center, size, box_color);
	}

	EnsurePhysicsHullDebugMesh(world);
	if (g_debug_hulls_mesh !is null && g_debug_hulls_valid)
	{
		float[] identity;
		Matrix::MakeIdentity(identity);
		Render::SetModelTransform(identity);
		SetShaderTint(hull_color);
		g_debug_hulls_mesh.RenderMeshWithMaterial();
	}

	EnsurePhysicsTerrainDebugMesh(world);
	if (g_debug_terrain_mesh !is null && g_debug_terrain_valid)
	{
		float[] identity;
		Matrix::MakeIdentity(identity);
		Render::SetModelTransform(identity);
		SetShaderTint(terrain_color);
		g_debug_terrain_mesh.RenderMeshWithMaterial();
	}

	for (uint i = 0; i < world.BodyCount(); i++)
	{
		PhysicsBody@ body = world.GetBody(i);
		if (body is null || !body.active) continue;
		AABB bounds = body.GetBounds();
		Vec3f center = (bounds.min + bounds.max) * 0.5f;
		Vec3f size = bounds.max - bounds.min;
		DrawDebugCube(center, size, body_color);
	}

	Render::SetZBuffer(true, true);
}


// GPU mesh helpers.
//
// The old DrawCube built a Vertex[] and called Render::RawTriangles every
// frame. That uploads geometry from the CPU to the GPU per draw. Instead the
// unit cube and its material are built once and reused through SMesh, which
// keeps the vertex/index buffers resident on the GPU.

enum CubeStyle
{
	CUBE_PROP = 0,
	CUBE_GROUND,
	CUBE_PROJECTILE,
	CUBE_DEBUG
}

SMesh g_cube_prop;
SMesh g_cube_ground;
SMesh g_cube_projectile;
SMesh g_cube_debug;
SMesh g_cube_sky;
bool g_cube_meshes_ready = false;
bool g_skybox_ready = false;

void BuildCubeMesh(SMesh@ mesh, float uv_tile = 1.0f, SColor color = SColor(0xffffffff),
	Render::Shader@ shader = null)
{
	// 24 vertices (4 per face) so every face gets its own 0..uv_tile UVs.
	// Shared corner vertices would make the texture stretch or wrap badly.
	Vertex[] verts = {
		// +Z
		Vertex(-0.5f, -0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f,  0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f,  0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f,  0.5f, 0.0f, uv_tile, SColor(0xffffffff)),
		// -Z
		Vertex( 0.5f, -0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f, -0.5f, -0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f, -0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f, -0.5f, 0.0f, uv_tile, SColor(0xffffffff)),
		// -X
		Vertex(-0.5f, -0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f, -0.5f,  0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f,  0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f, -0.5f, 0.0f, uv_tile, SColor(0xffffffff)),
		// +X
		Vertex( 0.5f, -0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f, -0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f, -0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f,  0.5f, 0.0f, uv_tile, SColor(0xffffffff)),
		// +Y
		Vertex(-0.5f,  0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f,  0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f, -0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f, -0.5f, 0.0f, uv_tile, SColor(0xffffffff)),
		// -Y
		Vertex(-0.5f, -0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f, -0.5f, uv_tile, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f,  0.5f, uv_tile, uv_tile, SColor(0xffffffff)),
		Vertex(-0.5f, -0.5f,  0.5f, 0.0f, uv_tile, SColor(0xffffffff))
	};

	uint16[] indices = {
		0, 1, 2, 0, 2, 3,
		4, 5, 6, 4, 6, 7,
		8, 9, 10, 8, 10, 11,
		12, 13, 14, 12, 14, 15,
		16, 17, 18, 16, 18, 19,
		20, 21, 22, 20, 22, 23
	};

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("default.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetAmbientColour(SColor(0xffffffff));
	material.SetDiffuseColor(color);
	material.SetEmissiveColor(color);
	material.SetFlag(SMaterial::LIGHTING, true);
	material.SetFlag(SMaterial::TEXTURE_WRAP, false);
	material.SetFlag(SMaterial::USE_MIP_MAPS, true);
	material.SetFlag(SMaterial::ZBUFFER, true);
	material.SetFlag(SMaterial::ZWRITE_ENABLE, true);
	material.SetFlag(SMaterial::BACK_FACE_CULLING, false);
	material.SetFlag(SMaterial::FOG_ENABLE, false);
	material.SetMaterialType(SMaterial::SOLID);
	if (shader !is null)
		material.SetShader(shader);

	mesh.Clear();
	mesh.SetMaterial(material);
	mesh.SetVertex(verts);
	mesh.SetIndices(indices);
	mesh.SetDirty(SMesh::VERTEX_INDEX);
	mesh.SetHardwareMapping(SMesh::STATIC);
	mesh.BuildMesh();
}

void BuildDebugCubeMesh(SMesh@ mesh)
{
	Vertex[] verts = {
		Vertex(-0.5f, -0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f, -0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f, -0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f, -0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex( 0.5f,  0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff)),
		Vertex(-0.5f,  0.5f,  0.5f, 0.0f, 0.0f, SColor(0xffffffff))
	};
	uint16[] indices = {
		0, 1, 1, 2, 2, 3, 3, 0,
		4, 5, 5, 6, 6, 7, 7, 4,
		0, 4, 1, 5, 2, 6, 3, 7
	};

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("pixel.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::WIREFRAME, true);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetMaterialType(SMaterial::SOLID);

	mesh.Clear();
	mesh.SetMaterial(material);
	mesh.SetVertex(verts);
	mesh.SetIndices(indices);
	mesh.SetDirty(SMesh::VERTEX_INDEX);
	mesh.SetHardwareMapping(SMesh::STATIC);
	mesh.BuildMesh();
}

// SkyBox.png is a 4x3 cube cross: 512x512 faces, middle row is the horizon
// strip, +Y is above it and -Y below it. The mesh keeps that layout as UVs.
void AddSkyFace(Vertex[]@ verts, uint16[]@ indices, Vec3f a, Vec3f b,
	Vec3f c, Vec3f d, float u0, float v0, float u1, float v1)
{
	uint16 base = uint16(verts.size());
	verts.insertLast(Vertex(a.x, a.y, a.z, u0, v0, SColor(0xffffffff)));
	verts.insertLast(Vertex(b.x, b.y, b.z, u1, v0, SColor(0xffffffff)));
	verts.insertLast(Vertex(c.x, c.y, c.z, u1, v1, SColor(0xffffffff)));
	verts.insertLast(Vertex(d.x, d.y, d.z, u0, v1, SColor(0xffffffff)));

	indices.insertLast(base);
	indices.insertLast(base + 1);
	indices.insertLast(base + 2);
	indices.insertLast(base);
	indices.insertLast(base + 2);
	indices.insertLast(base + 3);
}

void BuildSkyboxMesh(SMesh@ mesh)
{
	const float w = 0.25f;
	const float h = 1.0f / 3.0f;

	Vertex[] verts;
	uint16[] indices;

	// +Z front: middle row, third face (contains the sun).
	AddSkyFace(verts, indices,
		Vec3f(-0.5f, -0.5f,  0.5f), Vec3f( 0.5f, -0.5f,  0.5f),
		Vec3f( 0.5f,  0.5f,  0.5f), Vec3f(-0.5f,  0.5f,  0.5f),
		w * 2.0f, h, w * 3.0f, h * 2.0f);
	// -Z back: middle row, first face.
	AddSkyFace(verts, indices,
		Vec3f( 0.5f, -0.5f, -0.5f), Vec3f(-0.5f, -0.5f, -0.5f),
		Vec3f(-0.5f,  0.5f, -0.5f), Vec3f( 0.5f,  0.5f, -0.5f),
		0.0f, h, w, h * 2.0f);
	// -X left: middle row, second face.
	AddSkyFace(verts, indices,
		Vec3f(-0.5f, -0.5f, -0.5f), Vec3f(-0.5f, -0.5f,  0.5f),
		Vec3f(-0.5f,  0.5f,  0.5f), Vec3f(-0.5f,  0.5f, -0.5f),
		w, h, w * 2.0f, h * 2.0f);
	// +X right: middle row, fourth face.
	AddSkyFace(verts, indices,
		Vec3f( 0.5f, -0.5f,  0.5f), Vec3f( 0.5f, -0.5f, -0.5f),
		Vec3f( 0.5f,  0.5f, -0.5f), Vec3f( 0.5f,  0.5f,  0.5f),
		w * 3.0f, h, w * 4.0f, h * 2.0f);
	// +Y top: top row, second face.
	AddSkyFace(verts, indices,
		Vec3f(-0.5f,  0.5f,  0.5f), Vec3f( 0.5f,  0.5f,  0.5f),
		Vec3f( 0.5f,  0.5f, -0.5f), Vec3f(-0.5f,  0.5f, -0.5f),
		w, h * 2.0f, w * 2.0f, h * 3.0f);
	// -Y bottom: top row, second face (KAG's texture origin is bottom-left).
	AddSkyFace(verts, indices,
		Vec3f(-0.5f, -0.5f, -0.5f), Vec3f( 0.5f, -0.5f, -0.5f),
		Vec3f( 0.5f, -0.5f,  0.5f), Vec3f(-0.5f, -0.5f,  0.5f),
		w, 0.0f, w * 2.0f, h);

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("Game/SkyBox.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetFlag(SMaterial::TEXTURE_WRAP, false);
	material.SetFlag(SMaterial::USE_MIP_MAPS, true);
	material.SetFlag(SMaterial::ZBUFFER, false);
	material.SetFlag(SMaterial::ZWRITE_ENABLE, false);
	material.SetFlag(SMaterial::BACK_FACE_CULLING, false);
	material.SetMaterialType(SMaterial::SOLID);
	if (g_shaders !is null)
	{
		ShaderProgram@ program = g_shaders.Get("skybox");
		if (program !is null && program.IsValid())
			material.SetShader(program.GetHandle());
	}

	mesh.Clear();
	mesh.SetMaterial(material);
	mesh.SetVertex(verts);
	mesh.SetIndices(indices);
	mesh.SetDirty(SMesh::VERTEX_INDEX);
	mesh.SetHardwareMapping(SMesh::STATIC);
	mesh.BuildMesh();
}

void EnsureSkyboxMesh()
{
	if (g_skybox_ready) return;
	g_skybox_ready = true;
	BuildSkyboxMesh(g_cube_sky);
}

// Draw with the view matrix's translation removed, so the cube acts as an
// infinitely distant background rather than a box around the level.
void DrawSkybox(float yaw_deg = 0.0f)
{
	EnsureSkyboxMesh();
	if (g_cube_sky is null) return;

	float[] model;
	Matrix::MakeIdentity(model);
	if (yaw_deg != 0.0f)
		Matrix::SetRotationDegrees(model, 0.0f, yaw_deg, 0.0f);
	Render::SetModelTransform(model);
	g_cube_sky.RenderMeshWithMaterial();
}

void EnsureCubeMeshes()
{
	if (g_cube_meshes_ready) return;
	g_cube_meshes_ready = true;

	Render::Shader@ shader = null;
	if (g_shaders !is null)
	{
		ShaderProgram@ program = g_shaders.Get("unlit");
		if (program !is null && program.IsValid())
			@shader = program.GetHandle();
	}

	BuildCubeMesh(g_cube_prop, 1.0f, SColor(0xffffd24a), shader);
	BuildCubeMesh(g_cube_ground, 100.0f, SColor(0xff305030), shader);
	BuildCubeMesh(g_cube_projectile, 1.0f, SColor(0xffff8020), shader);
	BuildDebugCubeMesh(g_cube_debug);
}

SMesh@ GetCubeMesh(CubeStyle style)
{
	EnsureCubeMeshes();
	if (style == CUBE_GROUND) return @g_cube_ground;
	if (style == CUBE_PROJECTILE) return @g_cube_projectile;
	if (style == CUBE_DEBUG) return @g_cube_debug;
	return @g_cube_prop;
}

void DrawCube(CubeStyle style, Vec3f center, Vec3f size, float yaw_deg = 0.0f,
	SColor color = SColor(0xffffffff))
{
	SMesh@ mesh = GetCubeMesh(style);
	if (mesh is null) return;

	// The texture is modulated by the material's emissive color, so callers
	// can recolor a model without touching its vertices.
	SMaterial@ material = mesh.GetMaterial();
	if (material !is null)
		material.SetEmissiveColor(color);

	// Shader cubes read the same color through uTint. Keeping one source
	// (the DrawCube color) means callers do not care which path is active.
	SetShaderTint(color);

	// KAG's SetScale and SetRotationDegrees each overwrite the whole matrix,
	// so build them separately and combine them before translating.
	float[] scale, rotation, model;
	Matrix::MakeIdentity(scale);
	Matrix::SetScale(scale, size.x, size.y, size.z);

	Matrix::MakeIdentity(rotation);
	if (yaw_deg != 0.0f)
		Matrix::SetRotationDegrees(rotation, 0.0f, yaw_deg, 0.0f);

	Matrix::Multiply(scale, rotation, model);
	Matrix::SetTranslation(model, center.x, center.y, center.z);
	Render::SetModelTransform(model);
	mesh.RenderMeshWithMaterial();
}

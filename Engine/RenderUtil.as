
// GPU mesh helpers.
//
// The old DrawCube built a Vertex[] and called Render::RawTriangles every
// frame. That uploads geometry from the CPU to the GPU per draw. Instead the
// unit cube and its material are built once and reused through SMesh, which
// keeps the vertex/index buffers resident on the GPU.

SMesh g_cube_mesh;
SMesh g_cube_debug;
bool g_cube_meshes_ready = false;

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
	if (shader is null && g_shaders !is null)
	{
		ShaderProgram@ unlit = g_shaders.Get("unlit");
		if (unlit !is null) @shader = unlit.GetHandle();
	}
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
	// WIREFRAME draws triangle edges, so each cube edge is one degenerate
	// triangle. Listing loose line pairs here caused missing edges and a
	// diagonal once the renderer grouped them into triangles.
	uint16[] indices = {
		0, 1, 1,  1, 2, 2,  2, 3, 3,  3, 0, 0,
		4, 5, 5,  5, 6, 6,  6, 7, 7,  7, 4, 4,
		0, 4, 4,  1, 5, 5,  2, 6, 6,  3, 7, 7
	};

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("pixel.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::WIREFRAME, true);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetMaterialType(SMaterial::SOLID);
	if (g_shaders !is null)
	{
		ShaderProgram@ unlit = g_shaders.Get("unlit");
		if (unlit !is null && unlit.IsValid())
			material.SetShader(unlit.GetHandle());
	}

	mesh.Clear();
	mesh.SetMaterial(material);
	mesh.SetVertex(verts);
	mesh.SetIndices(indices);
	mesh.SetDirty(SMesh::VERTEX_INDEX);
	mesh.SetHardwareMapping(SMesh::STATIC);
	mesh.BuildMesh();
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

	BuildCubeMesh(g_cube_mesh, 1.0f, SColor(0xffffffff), shader);
	BuildDebugCubeMesh(g_cube_debug);
}

SMesh@ GetCubeMesh()
{
	EnsureCubeMeshes();
	return @g_cube_mesh;
}

// Generic mesh draw: engine code never needs to know what a mesh represents.
void DrawMesh(SMesh@ mesh, Vec3f center, Vec3f size, float yaw_deg = 0.0f,
	SColor color = SColor(0xffffffff))
{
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

void DrawCube(Vec3f center, Vec3f size, float yaw_deg = 0.0f,
	SColor color = SColor(0xffffffff))
{
	DrawMesh(GetCubeMesh(), center, size, yaw_deg, color);
}

// Draw the unit cube at an arbitrary quaternion orientation. The mesh uses
// its unscaled unit extents, so scale around its centre before rotating.
void DrawOrientedCube(Vec3f center, Vec3f size, Quaternion orientation,
	SColor color = SColor(0xffffffff))
{
	SMesh@ mesh = GetCubeMesh();
	if (mesh is null) return;
	SMaterial@ material = mesh.GetMaterial();
	if (material !is null)
		material.SetEmissiveColor(color);
	SetShaderTint(color);

	float[] scale, rotation, model;
	Matrix::MakeIdentity(scale);
	Matrix::SetScale(scale, size.x, size.y, size.z);
	rotation.resize(16);
	// KAG multiplies column vectors by this model matrix. getMatrix() is laid
	// out for its row-vector multiply path, so using it here drew the inverse
	// orientation (a cube spinning the opposite way from the simulated one).
	orientation.getMatrixTransposed(rotation);
	Matrix::Multiply(scale, rotation, model);
	Matrix::SetTranslation(model, center.x, center.y, center.z);
	Render::SetModelTransform(model);
	mesh.RenderMeshWithMaterial();
}

void DrawDebugCube(Vec3f center, Vec3f size, SColor color = SColor(0xffffffff))
{
	if (g_cube_debug is null) return;
	DrawMesh(g_cube_debug, center, size, 0.0f, color);
}

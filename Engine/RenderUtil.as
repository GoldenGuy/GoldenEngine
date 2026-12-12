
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
bool g_cube_meshes_ready = false;

void BuildCubeMesh(SMesh@ mesh, SColor color)
{
	Vertex[] verts = {
		Vertex(-0.5f, -0.5f, -0.5f, 0.0f, 0.0f, color),
		Vertex( 0.5f, -0.5f, -0.5f, 0.0f, 0.0f, color),
		Vertex( 0.5f,  0.5f, -0.5f, 0.0f, 0.0f, color),
		Vertex(-0.5f,  0.5f, -0.5f, 0.0f, 0.0f, color),
		Vertex(-0.5f, -0.5f,  0.5f, 0.0f, 0.0f, color),
		Vertex( 0.5f, -0.5f,  0.5f, 0.0f, 0.0f, color),
		Vertex( 0.5f,  0.5f,  0.5f, 0.0f, 0.0f, color),
		Vertex(-0.5f,  0.5f,  0.5f, 0.0f, 0.0f, color)
	};

	// Same face layout the immediate-mode cube used. Culling stays off
	// because the faces share corners and are not all wound identically.
	uint16[] indices = {
		0, 1, 2, 0, 2, 3,
		4, 6, 5, 4, 7, 6,
		0, 4, 5, 0, 5, 1,
		3, 2, 6, 3, 6, 7,
		0, 3, 7, 0, 7, 4,
		1, 5, 6, 1, 6, 2
	};

	SMaterial material;
	material.DisableAllFlags();
	material.AddTexture("pixel.png", 0);
	material.SetFlag(SMaterial::COLOR_MASK, true);
	material.SetFlag(SMaterial::ZBUFFER, true);
	material.SetFlag(SMaterial::ZWRITE_ENABLE, true);
	material.SetFlag(SMaterial::BACK_FACE_CULLING, false);
	material.SetFlag(SMaterial::LIGHTING, false);
	material.SetFlag(SMaterial::FOG_ENABLE, false);
	material.SetMaterialType(SMaterial::SOLID);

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

void EnsureCubeMeshes()
{
	if (g_cube_meshes_ready) return;
	g_cube_meshes_ready = true;

	BuildCubeMesh(g_cube_prop, SColor(0xffffd24a));
	BuildCubeMesh(g_cube_ground, SColor(0xff305030));
	BuildCubeMesh(g_cube_projectile, SColor(0xffff8020));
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

void DrawCube(CubeStyle style, Vec3f center, Vec3f size, float yaw_deg = 0.0f)
{
	SMesh@ mesh = GetCubeMesh(style);
	if (mesh is null) return;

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

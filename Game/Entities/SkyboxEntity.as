// Skybox entity. All skybox-specific rendering, mesh layout, shader uniforms
// and bloom animation live here; the engine only knows "background entity".
//
// SkyBox.png is a 4x3 cube cross: 512x512 faces. The middle row is the horizon
// strip, +Y is centered above it, and -Y is centered below it.

SMesh g_skybox_mesh;
bool g_skybox_ready = false;
float g_skybox_bloom_radius = 0.006f;
float g_skybox_bloom_threshold = 0.55f;
float g_skybox_bloom_strength = 0.2f;

void SkyboxUniformCallback(Render::Uniforms&in fragment,
	Render::Uniforms&in vertex, any@ userData)
{
	fragment.SetFloat("uBloomRadius", g_skybox_bloom_radius);
	fragment.SetFloat("uBloomThreshold", g_skybox_bloom_threshold);
	fragment.SetFloat("uBloomStrength", g_skybox_bloom_strength);
}

void SetSkyboxBloom(float radius, float threshold, float strength)
{
	g_skybox_bloom_radius = radius;
	g_skybox_bloom_threshold = threshold;
	g_skybox_bloom_strength = strength;
}

void AddSkyFace(Vertex[]@ verts, uint16[]@ indices, Vec3f a, Vec3f b,
	Vec3f c, Vec3f d, float u0, float v0, float u1, float v1,
	SColor color = SColor(0xffffffff))
{
	uint16 base = uint16(verts.size());
	verts.insertLast(Vertex(a.x, a.y, a.z, u0, v0, color));
	verts.insertLast(Vertex(b.x, b.y, b.z, u1, v0, color));
	verts.insertLast(Vertex(c.x, c.y, c.z, u1, v1, color));
	verts.insertLast(Vertex(d.x, d.y, d.z, u0, v1, color));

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
	// +Y top: top row, second face. The source face is much brighter than the
	// upper side faces, so tint it down to keep the zenith from popping.
	AddSkyFace(verts, indices,
		Vec3f(-0.5f,  0.5f,  0.5f), Vec3f( 0.5f,  0.5f,  0.5f),
		Vec3f( 0.5f,  0.5f, -0.5f), Vec3f(-0.5f,  0.5f, -0.5f),
		w, 0.0f, w * 2.0f, h, SColor(0xff6f7f8f));
	// -Y bottom: bottom row, second face. Alpha 0 tells the shader to boost
	// this face because the source row is much darker than the sides.
	AddSkyFace(verts, indices,
		Vec3f(-0.5f, -0.5f, -0.5f), Vec3f( 0.5f, -0.5f, -0.5f),
		Vec3f( 0.5f, -0.5f,  0.5f), Vec3f(-0.5f, -0.5f,  0.5f),
		w, h * 2.0f, w * 2.0f, h * 3.0f, SColor(0, 255, 255, 255));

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

	// The skybox owns its shader; the engine only keeps the generic library.
	if (g_shaders !is null && g_shaders.Get("skybox") is null)
		g_shaders.Compile("skybox", "skybox.vert", "skybox.frag",
			SMaterial::SOLID, @SkyboxUniformCallback);
	BuildSkyboxMesh(g_skybox_mesh);
}

class SkyboxEntity : Entity
{
	NetF32@ bloom_radius;
	NetF32@ bloom_threshold;
	NetF32@ bloom_strength;

	SkyboxEntity()
	{
		@bloom_radius = NetF32("bloom_radius");
		bloom_radius.Set(0.006f);
		AddField(bloom_radius);

		@bloom_threshold = NetF32("bloom_threshold");
		bloom_threshold.Set(0.55f);
		AddField(bloom_threshold);

		@bloom_strength = NetF32("bloom_strength");
		bloom_strength.Set(0.2f);
		AddField(bloom_strength);
	}

	// Background entities render before the world depth buffer is cleared.
	bool IsBackground() { return true; }

	// Animate on the authority; the replicated fields carry the value to clients.
	void TickServer()
	{
		float bloom = float(getGameTime() % 50) / 50.0f;
		if (bloom > 0.5f) bloom = 1.0f - bloom;
		SetBloomStrength(bloom * 0.8f);
	}

	void Render(float render_tick)
	{
		if (game is null) return;

		EnsureSkyboxMesh();
		if (g_skybox_mesh is null) return;

		SetSkyboxBloom(bloom_radius.Get(), bloom_threshold.Get(),
			bloom_strength.Get());

		float[] model;
		Matrix::MakeIdentity(model);
		float yaw = GetRenderRotation(render_tick).y;
		if (yaw != 0.0f)
			Matrix::SetRotationDegrees(model, 0.0f, yaw, 0.0f);

		// Direction-only view: remove camera translation so the cube cannot
		// move relative to the player.
		float[] view = game.camera.getViewMatrix();
		view[12] = 0.0f;
		view[13] = 0.0f;
		view[14] = 0.0f;

		float[] projection;
		Matrix::MakeIdentity(projection);
		Matrix::MakePerspective(projection,
			Maths::Pi / 180.0f * 90.0f,
			float(getScreenWidth()) / float(getScreenHeight()),
			0.01f, 200.0f);

		Render::SetTransform(model, view, projection);
		Render::SetZBuffer(false, false);
		Render::SetAlphaBlend(false);
		g_skybox_mesh.RenderMeshWithMaterial();
	}

	// Script-facing bloom controls. These write replicated fields; on the
	// server a change is sent to clients in the next snapshot.
	void SetBloom(float radius, float threshold, float strength)
	{
		SetBloomRadius(radius);
		SetBloomThreshold(threshold);
		SetBloomStrength(strength);
	}

	void SetBloomRadius(float value)
	{
		if (value < 0.0f) value = 0.0f;
		bloom_radius.Set(value);
	}

	void SetBloomThreshold(float value)
	{
		if (value < 0.0f) value = 0.0f;
		if (value > 1.0f) value = 1.0f;
		bloom_threshold.Set(value);
	}

	void SetBloomStrength(float value)
	{
		if (value < 0.0f) value = 0.0f;
		bloom_strength.Set(value);
	}

	float GetBloomRadius() { return bloom_radius.Get(); }
	float GetBloomThreshold() { return bloom_threshold.Get(); }
	float GetBloomStrength() { return bloom_strength.Get(); }
}

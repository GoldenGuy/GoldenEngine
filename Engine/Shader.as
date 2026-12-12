
// GPU shader programs.
//
// KAG exposes GLSL shaders through Render::Shader. A program is compiled from
// two files under Mods/GoldenEngine/Shaders/ and is then attached to an
// SMaterial. Uniforms are supplied by a callback every time the material is
// rendered; the callback signature is:
//     void Callback(Render::Uniforms&in fragment,
//                   Render::Uniforms&in vertex,
//                   any@ userData)
//
// Shaders use KAG's fixed-function vertex layout: gl_Vertex,
// gl_MultiTexCoord0, gl_Color and gl_ModelViewProjectionMatrix are available.
// Do not add #version: the engine compiles the legacy compatibility profile.

class ShaderProgram
{
	private string m_name;
	private Render::Shader@ m_handle;
	private bool m_valid;

	ShaderProgram(const string&in name, const string&in vertex_file,
		const string&in fragment_file, SMaterial::MType base_type,
		Render::UniformCallback@ callback = null, any@ user_data = null)
	{
		m_name = name;
		@m_handle = Render::CompileShader(vertex_file, fragment_file,
			base_type, callback, user_data);
		m_valid = (m_handle !is null);
	}

	string GetName() const { return m_name; }
	bool IsValid() const { return m_valid && m_handle !is null; }
	Render::Shader@ GetHandle() const { return m_handle; }
}

// Small registry so systems can ask for a program by name instead of holding
// raw engine handles. Programs are never freed explicitly; clearing the
// library drops the last handles and lets the engine collect them.
class ShaderLibrary
{
	private ShaderProgram@[] m_programs;

	ShaderProgram@ Compile(const string&in name, const string&in vertex_file,
		const string&in fragment_file, SMaterial::MType base_type,
		Render::UniformCallback@ callback = null, any@ user_data = null)
	{
		ShaderProgram@ existing = Get(name);
		if (existing !is null) return existing;

		ShaderProgram@ program = ShaderProgram(name, vertex_file, fragment_file,
			base_type, callback, user_data);
		m_programs.insertLast(program);
		if (!program.IsValid())
			Print("[GE] shader '" + name + "' failed to compile", PrintColor::RED);
		return program;
	}

	ShaderProgram@ Get(const string&in name) const
	{
		for (uint i = 0; i < m_programs.size(); ++i)
		{
			if (m_programs[i] !is null && m_programs[i].GetName() == name)
				return m_programs[i];
		}
		return null;
	}

	uint Count() const { return m_programs.size(); }
	void Clear() { m_programs.resize(0); }
}

ShaderLibrary@ g_shaders = null;

// Shared unlit-cube tint. DrawCube sets this before submitting a cube; the
// material shader reads it in its uniform callback.
float[] g_shader_tint = { 1.0f, 1.0f, 1.0f, 1.0f };

void ShaderTintCallback(Render::Uniforms&in fragment,
	Render::Uniforms&in vertex, any@ userData)
{
	fragment.SetFloatArray("uTint", g_shader_tint);
}

void SetShaderTint(SColor color)
{
	g_shader_tint[0] = color.getRed() / 255.0f;
	g_shader_tint[1] = color.getGreen() / 255.0f;
	g_shader_tint[2] = color.getBlue() / 255.0f;
	g_shader_tint[3] = color.getAlpha() / 255.0f;
}

// Skybox bloom parameters. The skybox entity writes these from its replicated
// fields every time it is rendered; script can also call SetSkyboxBloom().
float g_skybox_bloom_radius = 0.006f;
float g_skybox_bloom_threshold = 0.55f;
float g_skybox_bloom_strength = 0.8f;

void SetSkyboxBloom(float radius, float threshold, float strength)
{
	g_skybox_bloom_radius = radius;
	g_skybox_bloom_threshold = threshold;
	g_skybox_bloom_strength = strength;
}

void SkyboxUniformCallback(Render::Uniforms&in fragment,
	Render::Uniforms&in vertex, any@ userData)
{
	fragment.SetFloat("uBloomRadius", g_skybox_bloom_radius);
	fragment.SetFloat("uBloomThreshold", g_skybox_bloom_threshold);
	fragment.SetFloat("uBloomStrength", g_skybox_bloom_strength);
}

// The skybox is a real entity so the game can find it, replicate its settings,
// and drive it like any other object. It has no gameplay collision and renders
// in the background pass before the world depth buffer is cleared.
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
		bloom_strength.Set(0.8f);
		AddField(bloom_strength);
	}

	bool IsBackground() { return true; }

	void Render(float render_tick)
	{
		SetSkyboxBloom(bloom_radius.Get(), bloom_threshold.Get(),
			bloom_strength.Get());
		DrawSkybox(GetRenderRotation(render_tick).y);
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

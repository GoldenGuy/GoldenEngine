
// Continuously changing entity: exercises authoritative simulation and
// client interpolation without any client-side prediction.

class SpinnerEntity : Entity
{
	NetF32@ angle;

	SpinnerEntity()
	{
		@angle = NetF32("angle");
		AddField(angle);
	}

	void TickServer()
	{
		float dt = 1.0f / float(getTicksASecond());
		angle.Set(angle.Get() + 90.0f * dt);
	}

	void Render(float render_tick)
	{
		DrawCube(CUBE_PROP, GetRenderPosition(render_tick),
			Vec3f(1.0f, 1.0f, 1.0f), angle.Get(), SColor(0xffffa040));
	}
}

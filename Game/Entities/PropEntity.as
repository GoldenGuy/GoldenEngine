
// Static world prop used to verify baselines, snapping and interpolation.

class PropEntity : Entity
{
	PropEntity() {}

	void Render(float render_tick)
	{
		DrawCube(CUBE_PROP, GetRenderPosition(render_tick),
			Vec3f(2.0f, 2.0f, 2.0f), GetRenderRotation(render_tick).y,
			SColor(0xffffd24a));
	}
}


// The visual floor. Physics uses PhysicsWorld's static ground plane; this
// entity only exists so the world can be replaced or styled without engine
// code knowing anything about the ground.

SMesh g_ground_mesh;
bool g_ground_mesh_ready = false;

void EnsureGroundMesh()
{
	if (g_ground_mesh_ready) return;
	g_ground_mesh_ready = true;
	// 100 texture repeats per unit face keeps the checker readable over 400m.
	BuildCubeMesh(g_ground_mesh, 100.0f, SColor(0xffffffff));
}

class GroundEntity : Entity
{
	GroundEntity() {}

	void Render(float render_tick)
	{
		EnsureGroundMesh();
		DrawMesh(g_ground_mesh, GetRenderPosition(render_tick),
			Vec3f(400.0f, 1.0f, 400.0f), GetRenderRotation(render_tick).y,
			SColor(0xff305030));
	}
}

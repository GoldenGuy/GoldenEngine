
// Small immediate-mode helpers used by the demo entities.

void DrawCube(Vec3f center, Vec3f size, float yaw_deg = 0.0f,
	const string&in texture = "default.png",
	SColor color = SColor(0xffffffff))
{
	float hx = size.x * 0.5f;
	float hy = size.y * 0.5f;
	float hz = size.z * 0.5f;

	float yaw = yaw_deg * Maths::Pi / 180.0f;
	float c = Maths::Cos(yaw);
	float s = Maths::Sin(yaw);

	Vec3f[] corners(8);
	corners[0] = Vec3f(-hx, -hy, -hz);
	corners[1] = Vec3f( hx, -hy, -hz);
	corners[2] = Vec3f( hx,  hy, -hz);
	corners[3] = Vec3f(-hx,  hy, -hz);
	corners[4] = Vec3f(-hx, -hy,  hz);
	corners[5] = Vec3f( hx, -hy,  hz);
	corners[6] = Vec3f( hx,  hy,  hz);
	corners[7] = Vec3f(-hx,  hy,  hz);

	for (uint i = 0; i < 8; i++)
	{
		Vec3f p = corners[i];
		// Positive yaw must match the camera/input convention: looking toward
		// +Z at yaw 0, yaw=+90 looks toward +X. The previous matrix rotated by
		// -yaw, which made remote player models turn opposite the camera.
		corners[i] = Vec3f(p.x * c + p.z * s, p.y, -p.x * s + p.z * c) + center;
	}

	int[] faces = {
		0, 1, 2, 0, 2, 3, // back
		4, 6, 5, 4, 7, 6, // front
		0, 4, 5, 0, 5, 1, // bottom
		3, 2, 6, 3, 6, 7, // top
		0, 3, 7, 0, 7, 4, // left
		1, 5, 6, 1, 6, 2  // right
	};

	Vertex[] verts;
	for (uint i = 0; i < faces.size(); i++)
	{
		Vec3f p = corners[faces[i]];
		verts.push_back(Vertex(p.x, p.y, p.z, 0.0f, 0.0f, color));
	}
	Render::RawTriangles(texture, verts);
}

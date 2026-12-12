
enum PrintColor
{
	WHT = 0xFFC6C6C6,
	GRY = 0xFF6B6B6B,
	GRN = 0xFF199600,
	RED = 0xFFB51200,
	YLW = 0xFFC6AF00,
	BLU = 0xFF004BC4
}

void S_Print(const string&in text, uint color = PrintColor::WHT)
{
	if(isServer())
		Print(text, color);
}

void Print(const string&in text, uint color = PrintColor::WHT)
{
	print(text, SColor(color));
}

void PrintCallStack()
{
	string[]@ stack = getCallStack();
	for(int i = 0; i < stack.size(); i++)
	{
		Print(stack[i], PrintColor::GRY);
	}
}

void DrawAABB(AABB box, SColor color)
{
	// Debug geometry uses the cached wireframe cube mesh. The mesh is built
	// once; the per-call colour is kept for API compatibility, while the
	// shared debug material currently renders white.
	Vec3f center = (box.min + box.max) * 0.5f;
	Vec3f size = box.max - box.min;
	DrawCube(CUBE_DEBUG, center, size);
}
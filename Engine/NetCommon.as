
// Role and small networking utilities shared by both sides.

bool IsServerLogic()  { return isServer(); }
bool IsClientLogic()  { return isClient(); }
bool IsLocalHost()    { return isServer() && isClient(); }
bool IsDedicated()    { return isServer() && !isClient(); }

string RoleName()
{
	if (isServer() && isClient()) return "localhost";
	if (isServer())              return "server";
	if (isClient())              return "client";
	return "unknown";
}

float InterpFactor()
{
	float f = getInterpolationFactor();
	if (f < 0.0f) f = 0.0f;
	if (f > 1.0f) f = 1.0f;
	return f;
}

uint HashCombine(uint hash, uint value)
{
	hash ^= value + uint(0x9e3779b9) + (hash << 6) + (hash >> 2);
	return hash;
}

uint HashString(const string&in value)
{
	return uint(value.getHash());
}

// Interpolate an angle expressed in degrees along the shortest arc.
float LerpAngleDeg(float from, float to, float t)
{
	float delta = to - from;
	while (delta > 180.0f)  delta -= 360.0f;
	while (delta < -180.0f) delta += 360.0f;
	return from + delta * t;
}

float Clamp01(float value)
{
	if (value < 0.0f) return 0.0f;
	if (value > 1.0f) return 1.0f;
	return value;
}

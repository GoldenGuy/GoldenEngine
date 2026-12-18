uniform sampler2D baseMap;
uniform float uCameraPosX;
uniform float uCameraPosY;
uniform float uCameraPosZ;
uniform float uDepthNear;
uniform float uDepthFar;

varying vec3 vWorldPos;
varying float vViewDepth;

// SkyBox.png is a 4x3 cross of 512x512 sky faces. These functions follow the
// exact corner orientation used by SkyboxEntity.as, but accept a reflected
// world direction instead of projecting a skybox cube around the camera.
vec2 clampFaceUV(vec2 uv, float cx, float cy)
{
	const float insetU = 0.0008;
	const float insetV = 0.0008;
	return clamp(uv, vec2(cx - 0.125 + insetU, cy - 0.16666667 + insetV),
		vec2(cx + 0.125 - insetU, cy + 0.16666667 - insetV));
}

vec2 skyDirectionUV(vec3 d)
{
	vec3 a = abs(d);
	if (a.z >= a.x && a.z >= a.y)
	{
		if (d.z > 0.0)
			return clampFaceUV(vec2(0.625 + 0.125 * d.x / a.z,
				0.5 - 0.16666667 * d.y / a.z), 0.625, 0.5);
		return clampFaceUV(vec2(0.125 - 0.125 * d.x / a.z,
			0.5 - 0.16666667 * d.y / a.z), 0.125, 0.5);
	}
	if (a.x >= a.y)
	{
		if (d.x > 0.0)
			return clampFaceUV(vec2(0.875 - 0.125 * d.z / a.x,
				0.5 - 0.16666667 * d.y / a.x), 0.875, 0.5);
		return clampFaceUV(vec2(0.375 + 0.125 * d.z / a.x,
			0.5 - 0.16666667 * d.y / a.x), 0.375, 0.5);
	}
	if (d.y > 0.0)
		return clampFaceUV(vec2(0.375 + 0.125 * d.z / a.y,
			0.16666667 - 0.16666667 * d.x / a.y), 0.375, 0.16666667);
	return clampFaceUV(vec2(0.375 + 0.125 * d.z / a.y,
		0.83333333 + 0.16666667 * d.x / a.y), 0.375, 0.83333333);
}

void main()
{
	vec3 normal = vec3(0.0, 1.0, 0.0);
	vec3 viewDir = normalize(vec3(uCameraPosX, uCameraPosY, uCameraPosZ)
		- vWorldPos);
	float ndotv = max(dot(normal, viewDir), 0.0);
	vec3 reflectDir = reflect(-viewDir, normal);
	vec3 reflection = texture2D(baseMap, skyDirectionUV(reflectDir)).rgb;

	// Schlick Fresnel: looking straight down shows tinted water, while the
	// grazing view across a pool becomes a bright sunset reflection.
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndotv, 5.0);
	vec3 deepColor = vec3(0.035, 0.145, 0.18);
	gl_FragColor = vec4(mix(deepColor, reflection, fresnel), 1.0);
	gl_FragDepth = clamp((vViewDepth - uDepthNear)
		/ max(uDepthFar - uDepthNear, 0.0001), 0.0, 1.0);
}

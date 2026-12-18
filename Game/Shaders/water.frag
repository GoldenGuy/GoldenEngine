uniform sampler2D baseMap;
uniform float uCameraPosX;
uniform float uCameraPosY;
uniform float uCameraPosZ;
uniform float uTime;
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

// Smooth, non-periodic value noise. The water normal is built from a slowly
// domain-warped fBm of these cells instead of summing a few plane waves,
// which otherwise leaves a visible repeating lattice in the reflection.
float waterHash(vec2 p)
{
	vec3 q = fract(vec3(p.xyx) * 0.1031);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}

float waterNoise(vec2 p)
{
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float a = waterHash(i);
	float b = waterHash(i + vec2(1.0, 0.0));
	float c = waterHash(i + vec2(0.0, 1.0));
	float d = waterHash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float rippleHeight(vec2 p, float t)
{
	// Low-frequency cross-currents wander the sample position. They break up
	// the noise lattice and make neighbouring ripples bend around each other.
	vec2 warp = vec2(
		waterNoise(p * 0.21 + vec2(3.7, 1.9) + vec2(0.07, -0.05) * t),
		waterNoise(p * 0.21 + vec2(-5.2, 8.4) + vec2(-0.04, 0.06) * t));
	vec2 q = p + (warp - 0.5) * 3.2;

	// Four drifting octaves: slow long swells with finer ripples on top.
	// Amplitudes fall faster than frequencies rise, keeping the surface calm.
	float h = 0.075 * waterNoise(q * 0.23 + vec2(0.08, 0.05) * t);
	h += 0.042 * waterNoise(q * 0.54 + vec2(-0.17, 0.11) * t
		+ vec2(13.1, 4.7));
	h += 0.018 * waterNoise(q * 1.23 + vec2(0.25, -0.17) * t
		+ vec2(9.1, 2.7));
	h += 0.006 * waterNoise(q * 2.55 + vec2(-0.45, 0.29) * t
		+ vec2(-4.6, 7.3));
	return h;
}

vec3 rippleNormal(vec2 p, float t)
{
	const float eps = 0.03;
	float hL = rippleHeight(p - vec2(eps, 0.0), t);
	float hR = rippleHeight(p + vec2(eps, 0.0), t);
	float hD = rippleHeight(p - vec2(0.0, eps), t);
	float hU = rippleHeight(p + vec2(0.0, eps), t);
	vec2 slope = vec2(hR - hL, hU - hD) / (2.0 * eps);
	return normalize(vec3(-slope.x, 1.0, -slope.y));
}

void main()
{
	vec3 normal = rippleNormal(vWorldPos.xz, uTime * 2.0);
	vec3 viewDir = normalize(vec3(uCameraPosX, uCameraPosY, uCameraPosZ)
		- vWorldPos);
	float ndotv = max(dot(normal, viewDir), 0.0);
	vec3 reflectDir = reflect(-viewDir, normal);
	vec3 reflection = texture2D(baseMap, skyDirectionUV(reflectDir)).rgb;

	// Schlick Fresnel: looking straight down shows tinted water, while the
	// grazing view across a pool becomes a bright sunset reflection.
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndotv, 5.0);
	vec3 deepColor = vec3(0.035, 0.145, 0.18);
	// Look-through increases when looking down into the water; grazing
	// reflections stay nearly opaque.
	float alpha = mix(0.42, 0.82, fresnel);
	gl_FragColor = vec4(mix(deepColor, reflection, fresnel), alpha);
	gl_FragDepth = clamp((vViewDepth - uDepthNear)
		/ max(uDepthFar - uDepthNear, 0.0001), 0.0, 1.0);
}

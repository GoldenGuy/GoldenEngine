uniform sampler2D baseMap;
uniform float uBloomRadius;
uniform float uBloomThreshold;
uniform float uBloomStrength;

varying vec2 vTexCoord;
varying vec4 vColor;

void main()
{
	vec4 tint = vColor;
	// Alpha is a per-face brightness flag: 1.0 = as authored, 0.0 = boost x3.
	float boost = 1.0 + (1.0 - tint.a) * 2.0;
	vec3 color = texture2D(baseMap, vTexCoord).rgb * tint.rgb * boost;

	// Bright-pass + 8-tap ring blur. The parameters are replicated through
	// SkyboxEntity and uploaded per frame by SkyboxUniformCallback.
	float radius = uBloomRadius;
	vec3 threshold = vec3(uBloomThreshold);
	vec3 bloom = vec3(0.0);
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius,  0.0)).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius,  0.0)).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( 0.0,  radius)).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( 0.0, -radius)).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius,  radius) * 0.7).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius,  radius) * 0.7).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius, -radius) * 0.7).rgb - threshold, vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius, -radius) * 0.7).rgb - threshold, vec3(0.0));

	gl_FragColor = vec4(color + bloom * uBloomStrength * tint.rgb * boost, 1.0);
}

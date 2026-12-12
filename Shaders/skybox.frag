uniform sampler2D baseMap;
uniform float uBloomRadius;
uniform float uBloomThreshold;
uniform float uBloomStrength;

varying vec2 vTexCoord;

void main()
{
	vec3 color = texture2D(baseMap, vTexCoord).rgb;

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

	gl_FragColor = vec4(color + bloom * uBloomStrength, 1.0);
}

uniform sampler2D baseMap;

varying vec2 vTexCoord;

void main()
{
	vec3 color = texture2D(baseMap, vTexCoord).rgb;

	// Cheap bloom: isolate the bright part of the sun/clouds and add a small
	// ring of blurred samples around it. This stays entirely in the skybox
	// shader, so it needs no extra render target.
	float radius = 0.006;
	vec3 bloom = vec3(0.0);
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius,  0.0)).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius,  0.0)).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( 0.0,  radius)).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( 0.0, -radius)).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius,  radius) * 0.7).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius,  radius) * 0.7).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2( radius, -radius) * 0.7).rgb - vec3(0.55), vec3(0.0));
	bloom += max(texture2D(baseMap, vTexCoord + vec2(-radius, -radius) * 0.7).rgb - vec3(0.55), vec3(0.0));

	gl_FragColor = vec4(color + bloom * 0.8, 1.0);
}

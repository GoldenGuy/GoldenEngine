
uniform sampler2D baseMap;
uniform vec4 uTint;

void main()
{
	gl_FragColor = texture2D(baseMap, gl_TexCoord[0].xy) * uTint;
}

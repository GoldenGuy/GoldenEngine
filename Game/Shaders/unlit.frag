
uniform sampler2D baseMap;
uniform vec4 uTint;
varying vec4 vColor;

void main()
{
	gl_FragColor = texture2D(baseMap, gl_TexCoord[0].xy) * uTint * vColor;
}

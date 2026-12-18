
uniform sampler2D baseMap;
uniform vec4 uTint;
uniform float uDepthNear;
uniform float uDepthFar;
varying vec4 vColor;
varying float vViewDepth;

void main()
{
	gl_FragColor = texture2D(baseMap, gl_TexCoord[0].xy) * uTint * vColor;
	gl_FragDepth = clamp((vViewDepth - uDepthNear) / max(uDepthFar - uDepthNear, 0.0001), 0.0, 1.0);
}

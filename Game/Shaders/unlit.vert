
varying vec4 vColor;
varying float vViewDepth;

void main()
{
	vec4 viewPos = gl_ModelViewMatrix * gl_Vertex;
	vViewDepth = -viewPos.z;
	gl_Position = gl_ModelViewProjectionMatrix * gl_Vertex;
	gl_TexCoord[0] = gl_MultiTexCoord0;
	vColor = gl_Color;
}

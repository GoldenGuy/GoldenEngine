
varying vec4 vColor;
varying float vViewDepth;

void main()
{
	gl_Position = gl_ModelViewProjectionMatrix * gl_Vertex;
	// gl_Position.w is the perspective view-space distance. Do not use
	// gl_ModelViewMatrix: KAG feeds the shader only the combined matrix.
	vViewDepth = gl_Position.w;
	gl_TexCoord[0] = gl_MultiTexCoord0;
	vColor = gl_Color;
}

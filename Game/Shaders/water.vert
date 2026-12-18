varying vec3 vWorldPos;
varying float vViewDepth;

void main()
{
	gl_Position = gl_ModelViewProjectionMatrix * gl_Vertex;
	// The map mesh is drawn with the identity model transform, so the vertex
	// position is already in world space.
	vWorldPos = gl_Vertex.xyz;
	vViewDepth = gl_Position.w;
}

// Reflective water uses the sky cross as a static environment map. The
// renderer uploads the camera position here before drawing the water mesh;
// the fragment shader combines the reflected sunset with a deep water tint.

float g_water_camera_x = 0.0f;
float g_water_camera_y = 0.0f;
float g_water_camera_z = 0.0f;
float g_water_time = 0.0f;

void WaterUniformCallback(Render::Uniforms&in fragment,
	Render::Uniforms&in vertex, any@ userData)
{
	fragment.SetFloat("uCameraPosX", g_water_camera_x);
	fragment.SetFloat("uCameraPosY", g_water_camera_y);
	fragment.SetFloat("uCameraPosZ", g_water_camera_z);
	fragment.SetFloat("uTime", g_water_time);
	fragment.SetFloat("uDepthNear", GE_DEPTH_NEAR);
	fragment.SetFloat("uDepthFar", GE_DEPTH_FAR);
}

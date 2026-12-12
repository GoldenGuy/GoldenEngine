
class Camera
{
    Vec3f position;
    Quaternion angle;

    Camera()
    {
        position = Vec3f();
        angle = Quaternion();
    }

    float[] getViewMatrix()
    {
        float[] view;
        Matrix::MakeIdentity(view);

        angle.getMatrixTransposed(view); // negative since we need to actually move objects away

        float[] temp_mat;
		Matrix::MakeIdentity(temp_mat);
        Matrix::SetTranslation(temp_mat, -position.x, -position.y, -position.z);

        Matrix::MultiplyImmediate(view, temp_mat);

        return view;
    }
}
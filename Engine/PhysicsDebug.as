// Collision-debug overlay for both legacy AABB bodies and rigid bodies. It
// reads the world's public snapshots only, so it needs no access to solver or
// broadphase internals. Rigid bodies use the oriented cube path; all other
// colliders use their conservative world AABB.

void DrawPhysicsDebug(PhysicsWorld@ world,
	SColor box_color = SColor(0xffff8a20),
	SColor hull_color = SColor(0xff30d8ff),
	SColor body_color = SColor(0xff60ff60),
	SColor terrain_color = SColor(0xffffe040))
{
	if (world is null) return;
	EnsureCubeMeshes();
	Render::SetZBuffer(false, false);

	for (int i = 0; i < world.GetColliderSlotCount(); i++)
	{
		PhysicsCollider@ c = world.GetCollider(i);
		if (c is null || !c.IsEnabled()) continue;
		int kind = c.GetShapeKind();
		PhysicsBody@ b = c.GetBody();
		if (b is null) continue;
		AABB bounds = c.GetBounds();
		Vec3f center = (bounds.min + bounds.max) * 0.5f;
		Vec3f size = bounds.max - bounds.min;
		SColor color = box_color;
		if (kind == PHYS_SHAPE_HULL) color = hull_color;
		else if (kind == PHYS_SHAPE_MESH) color = terrain_color;
		else if (kind == PHYS_SHAPE_PLANE) continue;

		if (b.IsDynamic())
		{
			if (!b.IsEnabled()) continue;
			color = b.IsSleeping() ? SColor(0xff808080) : body_color;
			if (!world.GetBodyRotationLocked(b.index, b.generation) && kind == PHYS_SHAPE_BOX)
			{
				Vec3f local_size = world.GetBodyHalfExtents(b.index, b.generation) * 2.0f;
				DrawOrientedCube(world.GetBodyPosition(b.index, b.generation), local_size,
					world.GetBodyOrientation(b.index, b.generation), color);
				continue;
			}
		}
		DrawDebugCube(center, size, color);
	}
	Render::SetZBuffer(true, true);
}

// Public handles. They are intentionally small and may be copied; every
// access is checked against the world generation so a stale handle becomes
// a safe no-op after its body/collider has been destroyed.

class PhysicsBody
{
	protected PhysicsWorld@ world_;
	int index = -1;
	uint generation = 0;

	PhysicsBody() {}
	PhysicsBody(PhysicsWorld@ world, int slot, uint gen)
	{
		@world_ = world;
		index = slot;
		generation = gen;
	}

	bool IsValid() const { return world_ !is null && world_.IsBodyValid(index, generation); }
	bool IsDynamic() const { return world_ !is null && world_.GetBodyType(index, generation) == PHYS_BODY_DYNAMIC; }
	bool IsStatic() const { return world_ !is null && world_.GetBodyType(index, generation) == PHYS_BODY_STATIC; }
	bool IsSleeping() const { return world_ !is null && world_.BodyIsSleeping(index, generation); }
	bool IsAwake() const { return world_ !is null && world_.IsBodyAwake(index, generation); }
	bool IsEnabled() const { return world_ !is null && world_.IsBodyEnabled(index, generation); }
	bool IsGrounded() const { return world_ !is null && world_.IsBodyGrounded(index, generation); }
	PhysicsWorld@ GetWorld() const { return world_; }
	int GetId() const { return world_ !is null ? world_.GetBodyLogicalId(index, generation) : -1; }
	AABB GetBounds() const { return world_ !is null ? world_.GetBodyBounds(index, generation) : AABB(Vec3f_ZERO, Vec3f_ZERO); }

	void SetPosition(Vec3f p) { if (world_ !is null) world_.SetBodyPosition(index, generation, p); }
	void SetOrientation(Quaternion q) { if (world_ !is null) world_.SetBodyOrientation(index, generation, q); }
	void SyncTransform(Vec3f p, Quaternion q) { if (world_ !is null) world_.SetBodyTransform(index, generation, p, q); }
	void SyncTransform(Vec3f p) { if (world_ !is null) world_.SetBodyPosition(index, generation, p); }
	void SetLinearVelocity(Vec3f v) { if (world_ !is null) world_.SetBodyVelocity(index, generation, v); }
	void SetAngularVelocity(Vec3f w) { if (world_ !is null) world_.SetBodyAngularVelocity(index, generation, w); }
	void AddLinearVelocity(Vec3f v) { if (world_ !is null) world_.AddBodyVelocity(index, generation, v); }
	void AddForce(Vec3f f) { if (world_ !is null) world_.AddBodyForce(index, generation, f); }
	void ApplyImpulse(Vec3f impulse, Vec3f world_point) { if (world_ !is null) world_.AddBodyImpulse(index, generation, impulse, world_point); }
	void SetSimulationEnabled(bool enabled) { if (world_ !is null) world_.SetBodyEnabled(index, generation, enabled); }
	void EnableSimulation(bool enabled) { SetSimulationEnabled(enabled); }
	void Wake() { if (world_ !is null) world_.WakeBody(index); }
	void SetMass(float mass) { if (world_ !is null) world_.SetBodyMass(index, generation, mass); }
	void SetGravityScale(float scale) { if (world_ !is null) world_.SetBodyGravityScale(index, generation, scale); }
	void SetDamping(float linear, float angular) { if (world_ !is null) world_.SetBodyDamping(index, generation, linear, angular); }
	void SetRotationLocked(bool locked) { if (world_ !is null) world_.SetBodyRotationLocked(index, generation, locked); }
	void SetBullet(bool bullet) { if (world_ !is null) world_.SetBodyBullet(index, generation, bullet); }
	void SetGrounded(bool grounded) { if (world_ !is null) world_.SetBodyGrounded(index, generation, grounded); }

	// Names preserved from the previous facade so gameplay conversion stays
	// mechanical. Setters never resurrect a body disabled during carrying.
	Vec3f position
	{
		get { return world_ !is null ? world_.GetBodyPosition(index, generation) : Vec3f_ZERO; }
		set { if (world_ !is null) world_.SetBodyPosition(index, generation, value); }
	}
	Quaternion orientation
	{
		get { return world_ !is null ? world_.GetBodyOrientation(index, generation) : Quaternion(0.0f, 0.0f, 0.0f, 1.0f); }
		set { if (world_ !is null) world_.SetBodyOrientation(index, generation, value); }
	}
	Vec3f velocity
	{
		get { return world_ !is null ? world_.GetBodyVelocity(index, generation) : Vec3f_ZERO; }
		set { if (world_ !is null) world_.SetBodyVelocity(index, generation, value); }
	}
	Vec3f angular_velocity
	{
		get { return world_ !is null ? world_.GetBodyAngularVelocity(index, generation) : Vec3f_ZERO; }
		set { if (world_ !is null) world_.SetBodyAngularVelocity(index, generation, value); }
	}
	Vec3f half_extents
	{
		get { return world_ !is null ? world_.GetBodyHalfExtents(index, generation) : Vec3f_ZERO; }
	}
	float mass
	{
		get { return world_ !is null ? world_.GetBodyMass(index, generation) : 0.0f; }
		set { if (world_ !is null) world_.SetBodyMass(index, generation, value); }
	}
	float gravity_scale
	{
		get { return world_ !is null && IsValid() ? world_.GetBodyGravityScale(index, generation) : 1.0f; }
		set { if (world_ !is null) world_.SetBodyGravityScale(index, generation, value); }
	}
	float linear_drag
	{
		get { return world_ !is null ? world_.GetBodyDamping(index, generation, false) : 0.0f; }
		set { if (world_ !is null) world_.SetBodyDamping(index, generation, value, angular_drag); }
	}
	float angular_drag
	{
		get { return world_ !is null ? world_.GetBodyDamping(index, generation, true) : 0.0f; }
		set { if (world_ !is null) world_.SetBodyAngularDamping(index, generation, value); }
	}
	float air_drag
	{
		get { return world_ !is null ? world_.GetBodyAirDrag(index, generation) : 0.0f; }
		set { if (world_ !is null) world_.SetBodyAirDrag(index, generation, value); }
	}
	float sliding_drag
	{
		get { return world_ !is null ? world_.GetBodySlidingDrag(index, generation) : 0.0f; }
		set { if (world_ !is null) world_.SetBodySlidingDrag(index, generation, value); }
	}
	bool active
	{
		get { return IsEnabled(); }
		set { SetSimulationEnabled(value); }
	}
	bool dynamic
	{
		get { return IsDynamic(); }
		set { if (world_ !is null) world_.SetBodyType(this, value ? PHYS_BODY_DYNAMIC : PHYS_BODY_STATIC); }
	}
	bool grounded
	{
		get { return IsGrounded(); }
		set { SetGrounded(value); }
	}
};

class PhysicsRigidBody : PhysicsBody
{
	PhysicsRigidBody() {}
	PhysicsRigidBody(PhysicsWorld@ world, int slot, uint gen)
	{
		super(world, slot, gen);
	}
};

class PhysicsCollider
{
	protected PhysicsWorld@ world_;
	int index = -1;
	uint generation = 0;

	PhysicsCollider() {}
	PhysicsCollider(PhysicsWorld@ world, int slot, uint gen)
	{
		@world_ = world;
		index = slot;
		generation = gen;
	}

	bool IsValid() const { return world_ !is null && world_.IsColliderValid(index, generation); }
	int GetId() const { return world_ !is null ? world_.GetColliderLogicalId(index, generation) : -1; }
	int GetBodyId() const
	{
		if (world_ is null || !IsValid()) return -1;
		return world_.GetColliderBodyLogicalId(index, generation);
	}
	int GetShapeKind() const { return world_ !is null ? world_.GetColliderShapeKind(index, generation) : -1; }
	bool IsDynamic() const { return world_ !is null && world_.ColliderIsDynamic(index, generation); }
	bool IsPlane() const { return GetShapeKind() == PHYS_SHAPE_PLANE; }
	AABB GetBounds() const { return world_ !is null ? world_.GetColliderBounds(index, generation) : AABB(Vec3f_ZERO, Vec3f_ZERO); }
	AABB GetWorldBounds() const { return GetBounds(); }
	PhysicsBody@ GetBody() const
	{
		if (world_ is null || !IsValid()) return null;
		int bi = world_.GetColliderBodyIndex(index, generation);
		PhysicsBody@ b = world_.GetBody(bi);
		return b;
	}
	void SetEnabled(bool enabled) { if (world_ !is null) world_.SetColliderEnabled(index, generation, enabled); }
	bool IsEnabled() const { return world_ !is null && world_.IsColliderEnabled(index, generation); }
	void SetMaterial(float friction, float restitution) { if (world_ !is null) world_.SetColliderMaterial(index, generation, friction, restitution); }
	void SetFilter(u16 layer, u16 mask) { if (world_ !is null) world_.SetColliderFilter(index, generation, layer, mask); }

	u16 layer
	{
		get { return world_ !is null ? world_.GetColliderLayer(index, generation) : 0; }
		set { if (world_ !is null) world_.SetColliderFilter(index, generation, value, mask); }
	}
	u16 mask
	{
		get { return world_ !is null ? world_.GetColliderMask(index, generation) : 0; }
		set { if (world_ !is null) world_.SetColliderFilter(index, generation, layer, value); }
	}
	float friction
	{
		get { return world_ !is null ? world_.GetColliderFriction(index, generation) : 0.0f; }
		set { if (world_ !is null) world_.SetColliderMaterial(index, generation, value, restitution); }
	}
	float restitution
	{
		get { return world_ !is null ? world_.GetColliderRestitution(index, generation) : 0.0f; }
		set { if (world_ !is null) world_.SetColliderMaterial(index, generation, friction, value); }
	}
};

// Quaternion helpers are free functions: orientation is a value type in the
// physics core and does not need a heavyweight class.
Quaternion RigidNormalizeQuat(Quaternion q) { return PhysQuatNormalized(q); }
bool PhysValidQuaternion(Quaternion q) { return PhysValidQuatForNetwork(q); }
Quaternion RigidQuatFromNet(Vec3f rotation)
{
	float vv = rotation.x * rotation.x + rotation.y * rotation.y + rotation.z * rotation.z;
	float ww = 1.0f - vv;
	return PhysQuatNormalized(Quaternion(rotation.x, rotation.y, rotation.z, ww > 0.0f ? Maths::Sqrt(ww) : 0.0f));
}

Quaternion RigidQuatLerp(Quaternion a, Quaternion b, float t)
{
	a = PhysQuatNormalized(a);
	b = PhysQuatNormalized(b);
	float dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
	if (dot < 0.0f) b = Quaternion(-b.x, -b.y, -b.z, -b.w);
	return PhysQuatNormalized(Quaternion(a.x * (1.0f - t) + b.x * t,
		a.y * (1.0f - t) + b.y * t, a.z * (1.0f - t) + b.z * t,
		a.w * (1.0f - t) + b.w * t));
}

Vec3f[] RigidBodyCorners(PhysicsRigidBody@ body)
{
	Vec3f[] corners;
	corners.resize(8);
	if (body is null) return corners;
	Vec3f h = body.half_extents;
	Quaternion q = body.orientation;
	int n = 0;
	for (int sx = -1; sx <= 1; sx += 2)
		for (int sy = -1; sy <= 1; sy += 2)
			for (int sz = -1; sz <= 1; sz += 2)
			{
				Vec3f local(float(sx) * h.x, float(sy) * h.y, float(sz) * h.z);
				corners[n++] = body.position + PhysRotate(q, local);
			}
	return corners;
}

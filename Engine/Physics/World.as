// PhysicsWorld owns all simulation resources. Gameplay receives short-lived,
// generation-checked handles (PhysicsBody / PhysicsCollider). No pointer from
// a collision record, broadphase node or solver contact reaches game code.

class PhysicsHit
{
	bool hit = false;
	float t = 1.0f;
	float distance = 0.0f;
	Vec3f point;
	Vec3f normal = Vec3f(0.0f, 1.0f, 0.0f);
	int collider_id = 0;
	int body_id = 0;
	int shape_kind = -1;
	bool is_dynamic = false;
};

class PhysicsWorld
{
	private uint next_generation = 1;
	private int next_body_id = 1;
	private int next_collider_id = 1;
	private int revision = 0;
	private int tick = 0;
	private float step_time = 1.0f / 60.0f;
	private bool busy = false;
	private int solver_iterations = 16;
	private bool sleep_enabled = true;

	PhysicsBodyData[] bodies_;
	PhysicsColliderData[] colliders_;
	PhysicsShape@[] shapes_;
	int[] free_bodies_;
	int[] free_colliders_;
	int[] unused_collider_ids_;
	PhysicsDynamicTree tree_;
	PhysicsContactPair@[] contacts_;
	Vec3f gravity = Vec3f(0.0f, PHYS_DEFAULT_GRAVITY, 0.0f);

	// Scratch objects are never exposed. Reusing them keeps narrowphase steady
	// state off the script heap in the common (no contact) case.
	private PhysicsHullShape@ sweep_triangle_;
	private PhysicsBoxShape@ sweep_box_;
	private PhysicsManifold@ sweep_manifold_;
	private PhysicsManifold@ triangle_manifold_;
	private PhysicsManifold@ mesh_manifold_;
	private int[] mesh_query_scratch_;
	private int[] mesh_query_stack_;
	// Reused by the per-substep island and sleep passes. Keeping these on the
	// world avoids handing several temporary arrays to the script heap every
	// tick while a stack is resting.
	private int[] solve_parent_;
	private bool[] solve_root_awake_;
	private bool[] solve_root_contact_;
	private bool[] solve_low_;
	private bool[] solve_root_penetrating_;
	private bool[] solve_root_all_ready_;

	PhysicsWorld()
	{
		@sweep_triangle_ = PhysicsHullShape();
		@sweep_box_ = PhysicsBoxShape();
		@sweep_manifold_ = PhysicsManifold();
		@triangle_manifold_ = PhysicsManifold();
		@mesh_manifold_ = PhysicsManifold();
		CreateImplicitFloor();
	}

	// The world floor is ordinary static plane geometry so rigid bodies,
	// speculative contacts and sleep all use the same solver path as authored
	// planes. It is tagged so public counts keep describing only user content.
	private void CreateImplicitFloor()
	{
		PhysicsBody@ floor = CreateBody(Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_STATIC);
		if (floor is null) return;
		PhysicsCollider@ c = AddPlaneToBody(floor, Vec3f(0.0f, 1.0f, 0.0f), 0.0f, -1.0f, 0.0f, PHYS_LAYER_WORLD, PHYS_LAYER_ALL);
		if (c !is null)
		{
			PhysicsColliderData@ cd = colliders_[c.index];
			if (cd !is null) cd.implicit_floor = true;
		}
	}

	float GetStepTime() { return step_time; }
	int Revision() { return revision; }
	int GetContactCount() { return int(contacts_.size()); }
	int GetColliderCount() { return CountAliveColliders(); }
	Vec3f GetGravity() { return gravity; }
	void SetGravity(Vec3f g) { gravity = g; WakeAll(); }
	void SetSolverIterations(int n) { if (n >= 1 && n <= 64) solver_iterations = n; }
	void SetSleepEnabled(bool enabled) { sleep_enabled = enabled; if (!enabled) WakeAll(); }
	bool IsSleepEnabled() { return sleep_enabled; }

	private int CountAliveColliders()
	{
		int n = 0;
		for (uint i = 0; i < colliders_.size(); i++) if (colliders_[i].alive && !colliders_[i].implicit_floor) n++;
		return n;
	}

	void WakeAll()
	{
		for (uint i = 0; i < bodies_.size(); i++)
		{
			bodies_[i].awake = true;
			bodies_[i].sleep_time = 0.0f;
		}
	}

	// -- Resource creation --------------------------------------------------

	int AddBoxShape(Vec3f half_extents)
	{
		if (!PhysFiniteVec(half_extents) || half_extents.x <= 0.0f || half_extents.y <= 0.0f || half_extents.z <= 0.0f)
			return -1;
		PhysicsBoxShape box;
		box.Build(half_extents);
		box.id = int(shapes_.size());
		shapes_.insertLast(box);
		return box.id;
	}

	int AddHullShape(Vec3f[] vertices, Vec3f[] normals, float[] offsets)
	{
		PhysicsHullShape hull;
		if (!hull.Build(vertices, normals, offsets)) return -1;
		hull.id = int(shapes_.size());
		shapes_.insertLast(hull);
		return hull.id;
	}

	int AddTriangleShape(Vec3f a, Vec3f b, Vec3f c)
	{
		PhysicsHullShape tri;
		if (!tri.BuildTriangle(a, b, c)) return -1;
		tri.id = int(shapes_.size());
		shapes_.insertLast(tri);
		return tri.id;
	}

	int AddMeshShape(Vec3f[] vertices, uint[] indices)
	{
		PhysicsMeshShape mesh;
		if (!mesh.Build(vertices, indices)) return -1;
		mesh.id = int(shapes_.size());
		shapes_.insertLast(mesh);
		return mesh.id;
	}

	int AddPlaneShape(Vec3f normal, float offset)
	{
		if (!PhysFiniteVec(normal) || normal.SquaredLength() < 0.00000001f) return -1;
		normal.Normalize();
		PhysicsPlaneShape plane;
		plane.Build(normal, offset);
		plane.id = int(shapes_.size());
		shapes_.insertLast(plane);
		return plane.id;
	}

	int GetShapeCount() { return int(shapes_.size()); }
	PhysicsShape@ GetShape(int id)
	{
		if (id < 0 || id >= int(shapes_.size())) return null;
		return shapes_[id];
	}

	// -- Bodies -------------------------------------------------------------

	bool IsBodyValid(int index, uint generation)
	{
		return index >= 0 && index < int(bodies_.size()) && bodies_[index].alive
			&& bodies_[index].generation == generation;
	}

	bool IsColliderValid(int index, uint generation)
	{
		return index >= 0 && index < int(colliders_.size()) && colliders_[index].alive
			&& colliders_[index].generation == generation;
	}

	int AllocateBody()
	{
		int index;
		if (free_bodies_.size() > 0)
		{
			index = free_bodies_[free_bodies_.size() - 1];
			free_bodies_.resize(free_bodies_.size() - 1);
			bodies_[index] = PhysicsBodyData();
		}
		else
		{
			index = int(bodies_.size());
			bodies_.insertLast(PhysicsBodyData());
		}
		bodies_[index].alive = true;
		bodies_[index].generation = next_generation++;
		bodies_[index].id = next_body_id++;
		bodies_[index].orientation = Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
		bodies_[index].awake = true;
		return index;
	}

	PhysicsBody@ CreateBody(Vec3f position, Quaternion orientation = Quaternion(0.0f, 0.0f, 0.0f, 1.0f), int type = PHYS_BODY_DYNAMIC)
	{
		if (!PhysFiniteVec(position) || !PhysValidQuatForNetwork(orientation)) return null;
		int index = AllocateBody();
		PhysicsBodyData@ b = bodies_[index];
		b.position = position;
		b.orientation = PhysQuatNormalized(orientation);
		b.type = type;
		revision++;
		return PhysicsBody(this, index, b.generation);
	}

	PhysicsBody@ CreateBoxBody(Vec3f position, Vec3f half_extents, float mass = 1.0f,
		Quaternion orientation = Quaternion(0.0f, 0.0f, 0.0f, 1.0f), u16 layer = PHYS_LAYER_ACTOR,
		u16 mask = PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR)
	{
		PhysicsBody@ b = CreateBody(position, orientation, mass > 0.0f ? PHYS_BODY_DYNAMIC : PHYS_BODY_STATIC);
		if (b is null) return null;
		PhysicsCollider@ c = AddBoxToBody(b, half_extents, -1.0f, -1.0f, layer, mask);
		if (c is null) { DestroyBody(b); return null; }
		if (mass > 0.0f) SetBodyMass(b.index, b.generation, mass);
		return b;
	}

	bool DestroyBody(PhysicsBody@ body)
	{
		if (body is null || !IsBodyValid(body.index, body.generation)) return false;
		int bi = body.index;
		for (uint i = 0; i < colliders_.size(); i++)
		{
			if (colliders_[i].alive && colliders_[i].body_index == bi)
			{
				RemoveColliderSlot(int(i));
			}
		}
		bodies_[bi].alive = false;
		bodies_[bi].generation = next_generation++;
		free_bodies_.insertLast(bi);
		PruneDetachedContacts();
		revision++;
		return true;
	}

	int BodyCount()
	{
		int n = 0;
		for (uint i = 0; i < bodies_.size(); i++) if (bodies_[i].alive) n++;
		return n;
	}

	PhysicsBody@ GetBody(int index)
	{
		if (index < 0 || index >= int(bodies_.size()) || !bodies_[index].alive) return null;
		return PhysicsBody(this, index, bodies_[index].generation);
	}

	PhysicsBody@ FindBody(int index) { return GetBody(index); }

	bool SetBodyType(PhysicsBody@ body, int type)
	{
		if (body is null || !IsBodyValid(body.index, body.generation)) return false;
		bodies_[body.index].type = type;
		SetBodyMass(body.index, body.generation, type == PHYS_BODY_DYNAMIC ? 1.0f : 0.0f);
		WakeBody(body.index);
		revision++;
		return true;
	}

	// Rotational inertia in body-local space. A single axis-aligned box gets
	// the exact solid-box tensor. Compound bodies use the parallel-axis
	// contribution of each collider centre and the local box extent rotated
	// into the body frame (box-equivalent, not an exact arbitrary-polyhedron
	// tensor).
	void SetBodyMass(int index, uint generation, float mass)
	{
		if (!IsBodyValid(index, generation)) return;
		if (mass <= 0.0f || bodies_[index].type == PHYS_BODY_STATIC)
		{
			bodies_[index].mass = 0.0f;
			bodies_[index].inv_mass = 0.0f;
			bodies_[index].inv_inertia_local = Vec3f_ZERO;
			WakeBody(index);
			return;
		}
		bodies_[index].mass = mass;
		bodies_[index].inv_mass = 1.0f / mass;
		RefreshBodyInertia(index);
		WakeBody(index);
	}

	void RefreshBodyInertia(int index)
	{
		if (index < 0 || index >= int(bodies_.size()) || !bodies_[index].alive) return;
		PhysicsBodyData@ b = bodies_[index];
		if (b.type != PHYS_BODY_DYNAMIC || b.inv_mass <= 0.0f)
		{
			b.inv_inertia_local = Vec3f_ZERO;
			return;
		}
		int parts = 0;
		Vec3f centre = Vec3f_ZERO;
		for (uint ci = 0; ci < colliders_.size(); ci++)
		{
			PhysicsColliderData@ c = colliders_[ci];
			if (!c.alive || c.body_index != index) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh is null || sh.kind == PHYS_SHAPE_PLANE) continue;
			parts++;
			centre += c.local_position;
		}
		if (parts == 0) { b.inv_inertia_local = Vec3f_ZERO; return; }
		centre *= 1.0f / float(parts);
		float ix = 0.0f; float iy = 0.0f; float iz = 0.0f;
		float part_mass = b.mass / float(parts);
		for (uint ci = 0; ci < colliders_.size(); ci++)
		{
			PhysicsColliderData@ c = colliders_[ci];
			if (!c.alive || c.body_index != index) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh is null || sh.kind == PHYS_SHAPE_PLANE) continue;
			Vec3f d = sh.local_max - sh.local_min;
			// Project the collider's local box extent on each body axis so an
			// oriented attachment remains conservative in the body frame.
			Vec3f ex = PhysRotate(c.local_orientation, Vec3f(1.0f, 0.0f, 0.0f));
			Vec3f ey = PhysRotate(c.local_orientation, Vec3f(0.0f, 1.0f, 0.0f));
			Vec3f ez = PhysRotate(c.local_orientation, Vec3f(0.0f, 0.0f, 1.0f));
			float dx = Maths::Abs(ex.x) * d.x + Maths::Abs(ey.x) * d.y + Maths::Abs(ez.x) * d.z;
			float dy = Maths::Abs(ex.y) * d.x + Maths::Abs(ey.y) * d.y + Maths::Abs(ez.y) * d.z;
			float dz = Maths::Abs(ex.z) * d.x + Maths::Abs(ey.z) * d.y + Maths::Abs(ez.z) * d.z;
			Vec3f r = c.local_position - centre;
			ix += part_mass * ((dy * dy + dz * dz) / 12.0f + r.y * r.y + r.z * r.z);
			iy += part_mass * ((dx * dx + dz * dz) / 12.0f + r.x * r.x + r.z * r.z);
			iz += part_mass * ((dx * dx + dy * dy) / 12.0f + r.x * r.x + r.y * r.y);
		}
		bodies_[index].inv_inertia_local = Vec3f(
			ix > 1.0e-7f ? 1.0f / ix : 0.0f,
			iy > 1.0e-7f ? 1.0f / iy : 0.0f,
			iz > 1.0e-7f ? 1.0f / iz : 0.0f);
	}

	void WakeBody(int index)
	{
		if (index < 0 || index >= int(bodies_.size()) || !bodies_[index].alive) return;
		if (bodies_[index].type != PHYS_BODY_DYNAMIC) return;
		bodies_[index].awake = true;
		bodies_[index].sleep_time = 0.0f;
	}

	// Wake every dynamic body touching the given body, then follow the contact
	// graph through those neighbours. This is deliberately based on the
	// contacts that exist *before* a support is removed: once the broadphase
	// link is pruned there is no graph edge left to tell the upper bodies that
	// they have lost their support.
	void WakeContactIsland(int seed_body)
	{
		if (seed_body < 0 || seed_body >= int(bodies_.size())) return;
		bool[] queued;
		int[] queue;
		queued.resize(bodies_.size());
		for (uint i = 0; i < bodies_.size(); i++) queued[i] = false;
		queue.insertLast(seed_body);
		queued[seed_body] = true;
		uint head = 0;
		while (head < queue.size())
		{
			int current = queue[head++];
			for (uint k = 0; k < contacts_.size(); k++)
			{
				PhysicsContactPair@ c = contacts_[k];
				int other = -1;
				if (c.body_a == current) other = c.body_b;
				else if (c.body_b == current) other = c.body_a;
				if (other < 0 || other >= int(bodies_.size()) || queued[other]) continue;
				queued[other] = true;
				queue.insertLast(other);
				WakeBody(other);
			}
		}
	}

	bool BodyIsSleeping(int index, uint generation)
	{
		if (!IsBodyValid(index, generation)) return false;
		return bodies_[index].type == PHYS_BODY_DYNAMIC && bodies_[index].enabled && !bodies_[index].awake;
	}

	// Read-only views used by the short-lived facade handles and debug UI.
	Vec3f GetBodyPosition(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].position : Vec3f_ZERO;
	}
	Quaternion GetBodyOrientation(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].orientation : Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
	}
	Vec3f GetBodyVelocity(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].velocity : Vec3f_ZERO;
	}
	Vec3f GetBodyAngularVelocity(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].angular_velocity : Vec3f_ZERO;
	}
	float GetBodyMass(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].mass : 0.0f;
	}
	int GetBodyType(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].type : PHYS_BODY_STATIC;
	}
	bool IsBodyEnabled(int index, uint generation)
	{
		return IsBodyValid(index, generation) && bodies_[index].enabled;
	}
	bool IsBodyGrounded(int index, uint generation)
	{
		return IsBodyValid(index, generation) && bodies_[index].grounded;
	}
	bool IsBodyAwake(int index, uint generation)
	{
		return IsBodyValid(index, generation) && bodies_[index].awake;
	}
	AABB GetBodyBounds(int index, uint generation)
	{
		if (!IsBodyValid(index, generation)) return AABB(Vec3f_ZERO, Vec3f_ZERO);
		AABB result; bool has_any = false;
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || c.body_index != index) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh is null || sh.kind == PHYS_SHAPE_PLANE) continue;
			if (!has_any) { result = c.bounds; has_any = true; }
			else result = PhysUnion(result, c.bounds);
		}
		if (!has_any) result = AABB(bodies_[index].position, bodies_[index].position);
		return result;
	}
	Vec3f GetBodyHalfExtents(int index, uint generation)
	{
		if (!IsBodyValid(index, generation)) return Vec3f_ZERO;
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || c.body_index != index) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh !is null && sh.kind == PHYS_SHAPE_BOX)
				return (sh.local_max - sh.local_min) * 0.5f;
		}
		return Vec3f_ZERO;
	}
	bool GetBodyRotationLocked(int index, uint generation)
	{
		return IsBodyValid(index, generation) && bodies_[index].rotation_locked;
	}
	float GetBodyDamping(int index, uint generation, bool angular)
	{
		if (!IsBodyValid(index, generation)) return 0.0f;
		return angular ? bodies_[index].angular_damping : bodies_[index].linear_damping;
	}
	float GetBodyAirDrag(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].air_drag : 0.0f;
	}
	float GetBodySlidingDrag(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].sliding_drag : 0.0f;
	}
	float GetBodyGravityScale(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].gravity_scale : 1.0f;
	}

	// Read-only collider views. Debug drawing, editor tools and tests use
	// these instead of reaching into the solver's storage.
	int GetColliderSlotCount() { return int(colliders_.size()); }
	int GetBodyLogicalId(int index, uint generation)
	{
		return IsBodyValid(index, generation) ? bodies_[index].id : -1;
	}
	int GetColliderLogicalId(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].id : -1;
	}
	int GetColliderShapeKind(int index, uint generation)
	{
		if (!IsColliderValid(index, generation)) return -1;
		return shapes_[colliders_[index].shape_index].kind;
	}
	int GetColliderBodyIndex(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].body_index : -1;
	}
	int GetColliderBodyLogicalId(int index, uint generation)
	{
		if (!IsColliderValid(index, generation)) return -1;
		return bodies_[colliders_[index].body_index].id;
	}
	AABB GetColliderBounds(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].bounds : AABB(Vec3f_ZERO, Vec3f_ZERO);
	}
	u16 GetColliderLayer(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].layer : 0;
	}
	u16 GetColliderMask(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].mask : 0;
	}
	float GetColliderFriction(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].friction : 0.0f;
	}
	float GetColliderRestitution(int index, uint generation)
	{
		return IsColliderValid(index, generation) ? colliders_[index].restitution : 0.0f;
	}
	bool IsColliderEnabled(int index, uint generation)
	{
		return IsColliderValid(index, generation) && colliders_[index].enabled;
	}
	bool ColliderIsDynamic(int index, uint generation)
	{
		if (!IsColliderValid(index, generation)) return false;
		return bodies_[colliders_[index].body_index].type == PHYS_BODY_DYNAMIC;
	}

	void SetBodyPosition(int index, uint generation, Vec3f p)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(p)) return;
		bodies_[index].position = p;
		bodies_[index].moved = true;
		WakeContactIsland(index);
		WakeBody(index);
		UpdateBodyColliders(index);
	}

	void SetBodyOrientation(int index, uint generation, Quaternion q)
	{
		if (!IsBodyValid(index, generation) || !PhysValidQuatForNetwork(q)) return;
		bodies_[index].orientation = PhysQuatNormalized(q);
		bodies_[index].moved = true;
		WakeContactIsland(index);
		WakeBody(index);
		UpdateBodyColliders(index);
	}

	void SetBodyTransform(int index, uint generation, Vec3f p, Quaternion q)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(p) || !PhysValidQuatForNetwork(q)) return;
		bodies_[index].position = p;
		bodies_[index].orientation = PhysQuatNormalized(q);
		bodies_[index].moved = true;
		WakeContactIsland(index);
		WakeBody(index);
		UpdateBodyColliders(index);
	}

	void SetBodyVelocity(int index, uint generation, Vec3f v)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(v)) return;
		bodies_[index].velocity = v;
		bodies_[index].sleep_time = 0.0f;
		if (v.SquaredLength() > 0.0001f) WakeBody(index);
	}

	void AddBodyVelocity(int index, uint generation, Vec3f v)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(v)) return;
		bodies_[index].velocity += v;
		WakeBody(index);
	}

	void SetBodyAngularVelocity(int index, uint generation, Vec3f w)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(w)) return;
		if (bodies_[index].rotation_locked) { bodies_[index].angular_velocity = Vec3f_ZERO; return; }
		bodies_[index].angular_velocity = w;
		bodies_[index].sleep_time = 0.0f;
		if (w.SquaredLength() > 0.0001f) WakeBody(index);
	}

	void AddBodyForce(int index, uint generation, Vec3f f)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(f)) return;
		bodies_[index].force += f;
		WakeBody(index);
	}

	void AddBodyImpulse(int index, uint generation, Vec3f impulse, Vec3f point)
	{
		if (!IsBodyValid(index, generation) || !PhysFiniteVec(impulse) || !PhysFiniteVec(point)) return;
		PhysicsBodyData@ b = bodies_[index];
		if (b.inv_mass > 0.0f)
		{
			b.velocity += impulse * b.inv_mass;
			if (!b.rotation_locked)
			{
				Vec3f r = point - b.position;
				Vec3f torque = r.Cross(impulse);
				b.angular_velocity += PhysRotate(b.orientation, PhysRotateInverse(b.orientation, torque) * b.inv_inertia_local);
			}
		}
		WakeBody(index);
	}

	void SetBodyEnabled(int index, uint generation, bool enabled)
	{
		if (!IsBodyValid(index, generation)) return;
		if (!enabled) WakeContactIsland(index);
		bodies_[index].enabled = enabled;
		bodies_[index].moved = true;
		if (enabled)
		{
			WakeBody(index);
		}
		else { bodies_[index].velocity = Vec3f_ZERO; bodies_[index].angular_velocity = Vec3f_ZERO; }
		UpdateBodyColliders(index);
	}

	void SetBodyRotationLocked(int index, uint generation, bool locked)
	{
		if (!IsBodyValid(index, generation)) return;
		bodies_[index].rotation_locked = locked;
		if (locked) bodies_[index].angular_velocity = Vec3f_ZERO;
	}

	void SetBodyGravityScale(int index, uint generation, float s) { if (IsBodyValid(index, generation)) { bodies_[index].gravity_scale = s; WakeBody(index); } }
	void SetBodyDamping(int index, uint generation, float linear, float angular)
	{
		if (!IsBodyValid(index, generation)) return;
		bodies_[index].linear_damping = Maths::Max(0.0f, linear);
		bodies_[index].angular_damping = Maths::Max(0.0f, angular);
		bodies_[index].use_air_sliding_drag = false;
	}
	void SetBodyAngularDamping(int index, uint generation, float angular)
	{
		if (!IsBodyValid(index, generation)) return;
		bodies_[index].angular_damping = Maths::Max(0.0f, angular);
	}
	void SetBodyAirDrag(int index, uint generation, float drag)
	{
		if (!IsBodyValid(index, generation)) return;
		bodies_[index].air_drag = Maths::Max(0.0f, drag);
		bodies_[index].use_air_sliding_drag = true;
	}
	void SetBodySlidingDrag(int index, uint generation, float drag)
	{
		if (!IsBodyValid(index, generation)) return;
		bodies_[index].sliding_drag = Maths::Max(0.0f, drag);
		bodies_[index].use_air_sliding_drag = true;
	}
	void SetBodyBullet(int index, uint generation, bool bullet) { if (IsBodyValid(index, generation)) bodies_[index].bullet = bullet; }
	void SetBodyGrounded(int index, uint generation, bool grounded) { if (IsBodyValid(index, generation)) bodies_[index].grounded = grounded; }

	// -- Colliders ----------------------------------------------------------

	int AllocateCollider()
	{
		int index;
		if (free_colliders_.size() > 0)
		{
			index = free_colliders_[free_colliders_.size() - 1];
			free_colliders_.resize(free_colliders_.size() - 1);
			colliders_[index] = PhysicsColliderData();
		}
		else
		{
			index = int(colliders_.size());
			colliders_.insertLast(PhysicsColliderData());
		}
		colliders_[index].alive = true;
		colliders_[index].generation = next_generation++;
		colliders_[index].id = next_collider_id++;
		colliders_[index].local_orientation = Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
		return index;
	}

	PhysicsCollider@ AttachShape(PhysicsBody@ body, int shape_index, Vec3f local_position,
		Quaternion local_orientation, float friction, float restitution, u16 layer, u16 mask)
	{
		if (body is null || !IsBodyValid(body.index, body.generation)) return null;
		if (shape_index < 0 || shape_index >= int(shapes_.size()) || !PhysValidQuatForNetwork(local_orientation)) return null;
		int index = AllocateCollider();
		PhysicsColliderData@ c = colliders_[index];
		c.body_index = body.index;
		c.shape_index = shape_index;
		c.local_position = local_position;
		c.local_orientation = PhysQuatNormalized(local_orientation);
		c.friction = friction < 0.0f ? PHYS_DEFAULT_FRICTION : friction;
		c.restitution = restitution < 0.0f ? PHYS_DEFAULT_RESTITUTION : restitution;
		c.layer = layer;
		c.mask = mask;
		c.enabled = true;
		tree_.EnsureSlot(index);
		UpdateColliderBounds(index);
		if (bodies_[body.index].mass > 0.0f) RefreshBodyInertia(body.index);
		revision++;
		return PhysicsCollider(this, index, c.generation);
	}

	PhysicsCollider@ AddBoxToBody(PhysicsBody@ body, Vec3f half_extents, float friction = -1.0f,
		float restitution = -1.0f, u16 layer = PHYS_LAYER_WORLD, u16 mask = PHYS_LAYER_ALL)
	{
		int shape_index = AddBoxShape(half_extents);
		if (shape_index < 0) return null;
		return AttachShape(body, shape_index, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), friction, restitution, layer, mask);
	}

	PhysicsCollider@ AddHullToBody(PhysicsBody@ body, Vec3f[] vertices, Vec3f[] normals, float[] offsets,
		float friction = -1.0f, float restitution = -1.0f, u16 layer = PHYS_LAYER_WORLD, u16 mask = PHYS_LAYER_ALL)
	{
		int shape_index = AddHullShape(vertices, normals, offsets);
		if (shape_index < 0) return null;
		return AttachShape(body, shape_index, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), friction, restitution, layer, mask);
	}

	PhysicsCollider@ AddMeshToBody(PhysicsBody@ body, Vec3f[] vertices, uint[] indices,
		u16 layer = PHYS_LAYER_WORLD, u16 mask = PHYS_LAYER_ALL)
	{
		int shape_index = AddMeshShape(vertices, indices);
		if (shape_index < 0) return null;
		return AttachShape(body, shape_index, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), 1.0f, 0.0f, layer, mask);
	}

	PhysicsCollider@ AddPlaneToBody(PhysicsBody@ body, Vec3f normal, float offset, float friction = -1.0f, float restitution = -1.0f, u16 layer = PHYS_LAYER_WORLD, u16 mask = PHYS_LAYER_ALL)
	{
		int shape_index = AddPlaneShape(normal, offset);
		if (shape_index < 0) return null;
		return AttachShape(body, shape_index, Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), friction, restitution, layer, mask);
	}

	// Compatibility static-geometry entry points. They create an ordinary
	// static body behind the scenes; there is no separate static-only system.
	int AddBox(AABB box, u16 layer = PHYS_LAYER_WORLD)
	{
		// Callers occasionally hand us two opposite corners in either order.
		// Normalize here instead of silently passing a negative extent to the
		// shape builder.
		Vec3f lo = Vec3f(Maths::Min(box.min.x, box.max.x), Maths::Min(box.min.y, box.max.y), Maths::Min(box.min.z, box.max.z));
		Vec3f hi = Vec3f(Maths::Max(box.min.x, box.max.x), Maths::Max(box.min.y, box.max.y), Maths::Max(box.min.z, box.max.z));
		Vec3f half = (hi - lo) * 0.5f;
		PhysicsBody@ b = CreateBody((hi + lo) * 0.5f, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_STATIC);
		PhysicsCollider@ c = AddBoxToBody(b, half, -1.0f, 0.2f, layer, PHYS_LAYER_ALL);
		return c is null ? 0 : c.GetId();
	}

	int AddHull(Vec3f[] vertices, Vec3f[] normals, float[] offsets, u16 layer = PHYS_LAYER_WORLD)
	{
		PhysicsBody@ b = CreateBody(Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_STATIC);
		PhysicsCollider@ c = AddHullToBody(b, vertices, normals, offsets, -1.0f, 0.12f, layer, PHYS_LAYER_ALL);
		return c is null ? 0 : c.GetId();
	}

	int AddTerrain(Vec3f[] vertices, uint[] indices, u16 layer = PHYS_LAYER_WORLD)
	{
		PhysicsBody@ b = CreateBody(Vec3f_ZERO, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_STATIC);
		PhysicsCollider@ c = AddMeshToBody(b, vertices, indices, layer, PHYS_LAYER_ALL);
		return c is null ? 0 : c.GetId();
	}

	int AddTerrain(Vec3f[] vertices, uint16[] indices, u16 layer = PHYS_LAYER_WORLD)
	{
		uint[] wide;
		wide.resize(indices.size());
		for (uint i = 0; i < indices.size(); i++) wide[i] = indices[i];
		return AddTerrain(vertices, wide, layer);
	}

	PhysicsCollider@ GetCollider(int index)
	{
		if (index < 0 || index >= int(colliders_.size()) || !colliders_[index].alive) return null;
		return PhysicsCollider(this, index, colliders_[index].generation);
	}

	PhysicsCollider@ FindCollider(int logical_id)
	{
		for (uint i = 0; i < colliders_.size(); i++)
			if (colliders_[i].alive && colliders_[i].id == logical_id) return PhysicsCollider(this, int(i), colliders_[i].generation);
		return null;
	}

	bool RemoveCollider(PhysicsCollider@ collider)
	{
		if (collider is null || !IsColliderValid(collider.index, collider.generation)) return false;
		RemoveColliderSlot(collider.index);
		revision++;
		return true;
	}

	bool RemoveColliderById(int logical_id)
	{
		for (uint i = 0; i < colliders_.size(); i++)
		{
			if (colliders_[i].alive && colliders_[i].id == logical_id)
			{
				RemoveColliderSlot(int(i));
				revision++;
				return true;
			}
		}
		return false;
	}

	void RemoveColliderSlot(int index)
	{
		if (index < 0 || index >= int(colliders_.size()) || !colliders_[index].alive) return;
		WakeContactIsland(colliders_[index].body_index);
		tree_.RemoveSlot(index);
		colliders_[index].alive = false;
		colliders_[index].generation = next_generation++;
		free_colliders_.insertLast(index);
		RefreshBodyInertia(colliders_[index].body_index);
		PruneDetachedContacts();
	}

	void SetColliderEnabled(int index, uint generation, bool enabled)
	{
		if (!IsColliderValid(index, generation)) return;
		WakeContactIsland(colliders_[index].body_index);
		colliders_[index].enabled = enabled;
		int bi = colliders_[index].body_index;
		WakeBody(bi);
		if (enabled) UpdateColliderBounds(index); else tree_.RemoveSlot(index);
	}

	void SetColliderMaterial(int index, uint generation, float friction, float restitution)
	{
		if (!IsColliderValid(index, generation)) return;
		colliders_[index].friction = Maths::Max(0.0f, friction);
		colliders_[index].restitution = Maths::Max(0.0f, restitution);
		WakeBody(colliders_[index].body_index);
	}

	void SetColliderFilter(int index, uint generation, u16 layer, u16 mask)
	{
		if (!IsColliderValid(index, generation)) return;
		colliders_[index].layer = layer;
		colliders_[index].mask = mask;
		WakeBody(colliders_[index].body_index);
	}

	void SetColliderPose(int index, uint generation, Vec3f local_position, Quaternion local_orientation)
	{
		if (!IsColliderValid(index, generation) || !PhysValidQuatForNetwork(local_orientation)) return;
		colliders_[index].local_position = local_position;
		colliders_[index].local_orientation = PhysQuatNormalized(local_orientation);
		WakeBody(colliders_[index].body_index);
		UpdateColliderBounds(index);
	}

	bool ColliderHasMesh(int index)
	{
		if (index < 0 || index >= int(colliders_.size()) || !colliders_[index].alive) return false;
		PhysicsShape@ sh = shapes_[colliders_[index].shape_index];
		return sh !is null && sh.kind == PHYS_SHAPE_MESH;
	}

	void PruneDetachedContacts()
	{
		int write = 0;
		for (uint i = 0; i < contacts_.size(); i++)
		{
			PhysicsContactPair@ p = contacts_[i];
			if (p.collider_a < int(colliders_.size()) && p.collider_b < int(colliders_.size())
				&& colliders_[p.collider_a].alive && colliders_[p.collider_b].alive)
			{
				if (write != int(i)) contacts_[write] = p;
				write++;
			}
		}
		contacts_.resize(write);
	}

	// -- Bounds and broadphase ----------------------------------------------

	void GetColliderWorldPose(int index, Vec3f&out pos, Quaternion&out ori)
	{
		PhysicsColliderData@ c = colliders_[index];
		PhysicsBodyData@ b = bodies_[c.body_index];
		pos = b.position + PhysRotate(b.orientation, c.local_position);
		ori = PhysQuatNormalized(b.orientation * c.local_orientation);
	}

	void ShapeWorldBounds(PhysicsShape@ shape, Vec3f pos, Quaternion ori, AABB&out bounds)
	{
		Vec3f p0 = shape.local_min;
		Vec3f p1 = shape.local_max;
		Vec3f lo = Vec3f(1.0e30f, 1.0e30f, 1.0e30f);
		Vec3f hi = Vec3f(-1.0e30f, -1.0e30f, -1.0e30f);
		for (int mask = 0; mask < 8; mask++)
		{
			Vec3f local = Vec3f((mask & 1) != 0 ? p1.x : p0.x, (mask & 2) != 0 ? p1.y : p0.y, (mask & 4) != 0 ? p1.z : p0.z);
			Vec3f w = pos + PhysRotate(ori, local);
			lo.x = Maths::Min(lo.x, w.x); lo.y = Maths::Min(lo.y, w.y); lo.z = Maths::Min(lo.z, w.z);
			hi.x = Maths::Max(hi.x, w.x); hi.y = Maths::Max(hi.y, w.y); hi.z = Maths::Max(hi.z, w.z);
		}
		bounds = AABB(lo, hi);
	}

	void UpdateColliderBounds(int index)
	{
		if (index < 0 || index >= int(colliders_.size()) || !colliders_[index].alive) return;
		PhysicsColliderData@ c = colliders_[index];
		PhysicsBodyData@ b = bodies_[c.body_index];
		if (!c.enabled || !b.enabled)
		{
			tree_.RemoveSlot(index);
			return;
		}
		Vec3f pos; Quaternion ori;
		GetColliderWorldPose(index, pos, ori);
		ShapeWorldBounds(shapes_[c.shape_index], pos, ori, c.bounds);
		if (shapes_[c.shape_index].kind == PHYS_SHAPE_PLANE) { tree_.RemoveSlot(index); return; }
		c.proxy = PhysExpand(c.bounds, PHYS_SPECULATIVE_MARGIN + 0.06f);
		tree_.EnsureSlot(index);
		tree_.UpdateSlot(index, c.proxy);
	}

	void UpdateBodyColliders(int body_index)
	{
		for (uint i = 0; i < colliders_.size(); i++)
			if (colliders_[i].alive && colliders_[i].body_index == body_index) UpdateColliderBounds(int(i));
	}

	void RefreshBroadphase()
	{
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || !bodies_[c.body_index].moved) continue;
			UpdateColliderBounds(int(i));
		}
		// The first refresh in a substep clears the integration flag. A second
		// refresh then sees only bodies moved by contact projection.
		for (uint i = 0; i < bodies_.size(); i++) bodies_[i].moved = false;
	}

	void Clear()
	{
		contacts_.resize(0);
		bodies_.resize(0);
		colliders_.resize(0);
		shapes_.resize(0);
		free_bodies_.resize(0);
		free_colliders_.resize(0);
		tree_.Clear();
		next_collider_id = 1;
		next_body_id = 1;
		CreateImplicitFloor();
		revision++;
		tick = 0;
	}

	// -- Rays and mesh traversal -------------------------------------------

	bool RayVsConvex(PhysicsConvexShape shape, Vec3f pos, Quaternion ori, Vec3f start, Vec3f end,
		float&out t_hit, Vec3f&out normal)
	{
		t_hit = 1.0f;
		Vec3f o = PhysRotateInverse(ori, start - pos);
		Vec3f dir = PhysRotateInverse(ori, end - start);
		float tmin = 0.0f;
		float tmax = 1.0f;
		bool inside = true;
		Vec3f enter_n = Vec3f(0.0f, 1.0f, 0.0f);
		int face_count = int(shape.face_first.size()) - 1;
		for (int f = 0; f < face_count; f++)
		{
			int first = shape.face_first[f];
			Vec3f n = shape.face_normals[f];
			float off = PhysDot(n, shape.vertices[shape.face_vertices[first]]);
			float ds = PhysDot(n, o) - off;
			if (ds > 0.000001f) inside = false;
			float denom = PhysDot(n, dir);
			float num = off - PhysDot(n, o);
			if (Maths::Abs(denom) < 0.000000001f)
			{
				if (num < -0.000001f) return false;
				continue;
			}
			float t = num / denom;
			if (denom < 0.0f)
			{
				if (t > tmin) { tmin = t; enter_n = n; }
				if (t > tmax) return false;
			}
			else
			{
				if (t < tmax) tmax = t;
				if (t < tmin) return false;
			}
			if (tmin > tmax) return false;
		}
		if (inside)
		{
			// Starting on/inside a solid: the first instant is reported with an
			// outward-ish normal facing the ray origin.
			float dl = dir.Length();
			if (dl < 0.0000001f) return false;
			t_hit = 0.0f;
			normal = PhysRotate(ori, dir * (-1.0f / dl));
			return true;
		}
		if (tmin < 0.0f || tmin > 1.0f) return false;
		t_hit = tmin;
		normal = PhysRotate(ori, enter_n);
		if (PhysDot(normal, end - start) > 0.0f) normal *= -1.0f;
		return true;
	}

	bool RayVsMesh(PhysicsMeshShape mesh, Vec3f pos, Quaternion ori, Vec3f start, Vec3f end,
		float&out t_hit, Vec3f&out normal)
	{
		bool hit = false;
		float best = 2.0f;
		Vec3f best_n = Vec3f(0.0f, 1.0f, 0.0f);
		Vec3f o = PhysRotateInverse(ori, start - pos);
		Vec3f e = PhysRotateInverse(ori, end - pos);
		Vec3f d = e - o;
		if (mesh.root < 0) return false;
		int[] stack;
		stack.insertLast(mesh.root);
		while (stack.size() > 0)
		{
			int ni = stack[stack.size() - 1];
			stack.resize(stack.size() - 1);
			PhysicsMeshNode@ node = mesh.nodes[ni];
			if (!PhysSegmentAABB(o, e, node.bounds, 0.0001f)) continue;
			if (node.left >= 0)
			{
				stack.insertLast(node.left);
				stack.insertLast(node.right);
				continue;
			}
			for (int k = node.start; k < node.start + node.count; k++)
			{
				int tri = mesh.tri_order[k];
				Vec3f a = mesh.vertices[int(mesh.indices[tri * 3])];
				Vec3f b = mesh.vertices[int(mesh.indices[tri * 3 + 1])];
				Vec3f c = mesh.vertices[int(mesh.indices[tri * 3 + 2])];
				Vec3f e1 = b - a;
				Vec3f e2 = c - a;
				Vec3f pv = d.Cross(e2);
				float det = PhysDot(e1, pv);
				if (Maths::Abs(det) < 0.00000001f) continue;
				float inv = 1.0f / det;
				Vec3f tv = o - a;
				float u = PhysDot(tv, pv) * inv;
				if (u < -0.000001f || u > 1.000001f) continue;
				Vec3f qv = tv.Cross(e1);
				float v = PhysDot(d, qv) * inv;
				if (v < -0.000001f || u + v > 1.000001f) continue;
				float t = PhysDot(e2, qv) * inv;
				if (t < 0.0f || t > best) continue;
				Vec3f n = e1.Cross(e2);
				if (n.SquaredLength() < 0.00000001f) continue;
				n.Normalize();
				if (PhysDot(n, d) > 0.0f) n *= -1.0f;
				best = t;
				best_n = n;
				hit = true;
			}
		}
		if (!hit) return false;
		t_hit = best;
		normal = PhysRotate(ori, best_n);
		return true;
	}

	void PlaneWorld(PhysicsPlaneShape plane, Vec3f pos, Quaternion ori, Vec3f&out n, float&out off)
	{
		n = PhysRotate(ori, plane.normal);
		off = plane.offset + PhysDot(n, pos);
	}

	void MeshQuery(PhysicsMeshShape mesh, Vec3f pos, Quaternion ori, AABB query, int[]&out tris)
	{
		tris.resize(0);
		if (mesh.root < 0) return;
		Quaternion inv = ori.Inverse();
		// Transform all eight corners so the local query is conservative even
		// when the mesh is rotated or offset in its body.
		Vec3f lo = Vec3f(1.0e30f, 1.0e30f, 1.0e30f);
		Vec3f hi = Vec3f(-1.0e30f, -1.0e30f, -1.0e30f);
		for (int c = 0; c < 8; c++)
		{
			Vec3f p = Vec3f((c & 1) != 0 ? query.max.x : query.min.x,
				(c & 2) != 0 ? query.max.y : query.min.y,
				(c & 4) != 0 ? query.max.z : query.min.z);
			Vec3f l = PhysRotate(inv, p - pos);
			lo.x = Maths::Min(lo.x, l.x); lo.y = Maths::Min(lo.y, l.y); lo.z = Maths::Min(lo.z, l.z);
			hi.x = Maths::Max(hi.x, l.x); hi.y = Maths::Max(hi.y, l.y); hi.z = Maths::Max(hi.z, l.z);
		}
		AABB local = AABB(lo, hi);
		int[] stack;
		stack.insertLast(mesh.root);
		while (stack.size() > 0)
		{
			int ni = stack[stack.size() - 1];
			stack.resize(stack.size() - 1);
			PhysicsMeshNode@ node = mesh.nodes[ni];
			if (!PhysOverlapsAABB(node.bounds, local)) continue;
			if (node.left >= 0) { stack.insertLast(node.left); stack.insertLast(node.right); }
			else
			{
				for (int k = node.start; k < node.start + node.count; k++) tris.insertLast(mesh.tri_order[k]);
			}
		}
	}

	// -- Queries ------------------------------------------------------------

	// `only_body_index` is an internal filter used by `RaycastBody`; callers
	// normally leave it at -1 and query the whole world.
	PhysicsHit@ Raycast(Vec3f start, Vec3f end, u16 mask = PHYS_LAYER_ALL,
		int only_body_index = -1)
	{
		PhysicsHit@ result = PhysicsHit();
		if (!PhysFiniteVec(start) || !PhysFiniteVec(end)) return result;
		float best_t = 2.0f;
		Vec3f best_n = Vec3f(0.0f, 1.0f, 0.0f);
		int best_collider = 0;
		Vec3f delta = end - start;
		int[] candidates;
		tree_.QuerySweptBox(start, end, Vec3f(0.001f, 0.001f, 0.001f), candidates);
		for (uint k = 0; k < candidates.size(); k++)
		{
			int ci = candidates[k];
			if (ci < 0 || ci >= int(colliders_.size()) || !colliders_[ci].alive || !colliders_[ci].enabled) continue;
			PhysicsColliderData@ c = colliders_[ci];
			PhysicsBodyData@ b = bodies_[c.body_index];
			if (only_body_index >= 0 && c.body_index != only_body_index) continue;
			if (!b.enabled || (c.layer & mask) == 0) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh is null) continue;
			Vec3f pos; Quaternion ori; GetColliderWorldPose(ci, pos, ori);
			float t = 1.0f; Vec3f n;
			bool hit = false;
			if (sh.kind == PHYS_SHAPE_PLANE)
			{
				PhysicsPlaneShape@ pl = cast<PhysicsPlaneShape@>(sh);
				Vec3f pn; float poff; PlaneWorld(pl, pos, ori, pn, poff);
				float denom = PhysDot(pn, delta);
				if (Maths::Abs(denom) > 0.000000001f)
				{
					t = (poff - PhysDot(pn, start)) / denom;
					if (t >= 0.0f && t <= 1.0f) { hit = true; n = pn; if (denom > 0.0f) n *= -1.0f; }
				}
			}
			else if (sh.kind == PHYS_SHAPE_MESH)
			{
				hit = RayVsMesh(cast<PhysicsMeshShape@>(sh), pos, ori, start, end, t, n);
			}
			else
			{
				PhysicsConvexShape@ conv = cast<PhysicsConvexShape@>(sh);
				if (conv !is null) hit = RayVsConvex(conv, pos, ori, start, end, t, n);
			}
			if (hit && t < best_t - 0.0000001f)
			{
				best_t = t; best_n = n; best_collider = c.id;
				result.body_id = b.id;
				result.shape_kind = sh.kind;
				result.is_dynamic = b.type == PHYS_BODY_DYNAMIC;
			}
		}
		// Planes are unbounded and never enter the tree, so test each authored
		// plane explicitly. The implicit world floor follows this same path.
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || !c.enabled) continue;
			PhysicsBodyData@ b = bodies_[c.body_index];
			if (only_body_index >= 0 && c.body_index != only_body_index) continue;
			if (!b.enabled || (c.layer & mask) == 0) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh is null || sh.kind != PHYS_SHAPE_PLANE) continue;
			PhysicsPlaneShape@ pl = cast<PhysicsPlaneShape@>(sh);
			Vec3f pos; Quaternion ori; GetColliderWorldPose(int(i), pos, ori);
			Vec3f pn; float poff; PlaneWorld(pl, pos, ori, pn, poff);
			float denom = PhysDot(pn, delta);
			if (Maths::Abs(denom) < 0.000000001f) continue;
			float t = (poff - PhysDot(pn, start)) / denom;
			if (t < 0.0f || t > 1.0f) continue;
			Vec3f n = pn;
			if (denom > 0.0f) n *= -1.0f;
			if (t < best_t - 0.0000001f)
			{
				best_t = t; best_n = n; best_collider = c.id;
				result.body_id = b.id;
				result.shape_kind = sh.kind;
				result.is_dynamic = b.type == PHYS_BODY_DYNAMIC;
			}
		}
		if (best_t <= 1.0f && best_collider > 0)
		{
			result.hit = true;
			result.t = best_t;
			result.point = start + delta * best_t;
			result.normal = best_n;
			result.distance = delta.Length() * best_t;
			result.collider_id = best_collider;
		}
		return result;
	}

	// Exact swept ray against one body's enabled colliders. This follows every
	// attached box, hull, mesh or plane at its current collider pose, so it is
	// valid for compound bodies without exposing their storage to gameplay.
	PhysicsHit@ RaycastBody(PhysicsBody@ body, Vec3f start, Vec3f end)
	{
		if (body is null || !body.IsValid()) return PhysicsHit();
		return Raycast(start, end, PHYS_LAYER_ALL, body.index);
	}

	bool BoxOverlapsShapeAt(Vec3f center, Vec3f half_extents, int ci, float strict, float&out depth, Vec3f&out normal)
	{
		depth = 0.0f; normal = Vec3f_ZERO;
		PhysicsColliderData@ c = colliders_[ci];
		PhysicsShape@ sh = shapes_[c.shape_index];
		Vec3f pos; Quaternion ori; GetColliderWorldPose(ci, pos, ori);
		sweep_box_.Build(half_extents);
		if (sh.kind == PHYS_SHAPE_PLANE)
		{
			PhysicsPlaneShape@ pl = cast<PhysicsPlaneShape@>(sh);
			Vec3f pn; float poff; PlaneWorld(pl, pos, ori, pn, poff);
			float ext = dot_half(pn, half_extents);
			depth = poff - (PhysDot(pn, center) - ext);
			normal = pn * -1.0f;
			return depth > strict;
		}
		if (sh.kind == PHYS_SHAPE_MESH)
		{
			PhysicsMeshShape@ mesh = cast<PhysicsMeshShape@>(sh);
			AABB q = AABB(center - half_extents, center + half_extents);
			int[] tris;
			MeshQuery(mesh, pos, ori, PhysExpand(q, 0.004f), tris);
			bool has_any = false;
			for (uint k = 0; k < tris.size(); k++)
			{
				int tri = tris[k];
				sweep_triangle_.BuildTriangle(mesh.vertices[int(mesh.indices[tri * 3])],
					mesh.vertices[int(mesh.indices[tri * 3 + 1])], mesh.vertices[int(mesh.indices[tri * 3 + 2])]);
				PhysicsManifold@ m = PhysicsManifold();
				if (PhysCollideConvex(sweep_box_, center, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), sweep_triangle_, pos, ori, 0.001f, m))
				{
					if (m.penetration > strict)
					{
						if (!has_any || m.penetration > depth)
						{
							depth = m.penetration;
							normal = m.normal * -1.0f;
							has_any = true;
						}
					}
				}
			}
			return has_any;
		}
		PhysicsConvexShape@ conv = cast<PhysicsConvexShape@>(sh);
		if (conv is null) return false;
		PhysicsManifold@ m = PhysicsManifold();
		if (!PhysCollideConvex(sweep_box_, center, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), conv, pos, ori, strict, m)) return false;
		if (m.penetration > strict)
		{
			depth = m.penetration;
			normal = m.normal * -1.0f;
			return true;
		}
		return false;
	}

	bool OverlapsWorld(Vec3f position, Vec3f half_extents, u16 mask = PHYS_LAYER_WORLD)
	{
		if (!PhysFiniteVec(position) || half_extents.x < 0.0f || half_extents.y < 0.0f || half_extents.z < 0.0f) return false;
		AABB query = PhysExpand(AABB(position - half_extents, position + half_extents), 0.004f);
		int[] cand;
		tree_.QueryBox(query, cand);
		for (uint k = 0; k < cand.size(); k++)
		{
			int ci = cand[k];
			if (ci < 0 || ci >= int(colliders_.size()) || !colliders_[ci].alive || !colliders_[ci].enabled) continue;
			PhysicsColliderData@ c = colliders_[ci];
			if ((c.layer & mask) == 0 || !bodies_[c.body_index].enabled) continue;
			float depth; Vec3f n;
			if (BoxOverlapsShapeAt(position, half_extents, ci, 0.001f, depth, n)) return true;
		}
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || !c.enabled || (c.layer & mask) == 0 || !c.enabled || shapes_[c.shape_index].kind != PHYS_SHAPE_PLANE || !bodies_[c.body_index].enabled) continue;
			float depth; Vec3f n;
			if (BoxOverlapsShapeAt(position, half_extents, int(i), 0.001f, depth, n)) return true;
		}
		return false;
	}

	bool PointBlocked(Vec3f point, u16 mask = PHYS_LAYER_WORLD)
	{
		return OverlapsWorld(point, Vec3f(0.0001f, 0.0001f, 0.0001f), mask);
	}

	int[] QueryAABB(AABB query, u16 mask = PHYS_LAYER_ALL)
	{
		int[] result;
		int[] cand;
		tree_.QueryBox(query, cand);
		for (uint k = 0; k < cand.size(); k++)
		{
			int ci = cand[k];
			if (ci < 0 || ci >= int(colliders_.size()) || !colliders_[ci].alive || !colliders_[ci].enabled) continue;
			PhysicsColliderData@ c = colliders_[ci];
			if ((c.layer & mask) == 0 || !bodies_[c.body_index].enabled) continue;
			if (PhysOverlapsAABB(c.bounds, query)) result.insertLast(c.id);
		}
		return result;
	}

	int[] QueryAABBAll(AABB query) { return QueryAABB(query, PHYS_LAYER_ALL); }
	float OverlapAABB(AABB query, u16 mask = PHYS_LAYER_ALL) { return QueryAABB(query, mask).size(); }

	// Exact translation-only swept box against the requested layers. Every
	// plane, including the implicit floor, goes through ConsiderPlaneSweep.
	PhysicsSweepResult@ SweepBox(Vec3f start, Vec3f displacement, Vec3f half_extents,
		u16 layer_mask = PHYS_LAYER_WORLD, int ignore_body = -1)
	{
		PhysicsSweepResult@ result = PhysicsSweepResult();
		if (!PhysFiniteVec(start) || !PhysFiniteVec(displacement) || half_extents.x < 0.0f || half_extents.y < 0.0f || half_extents.z < 0.0f) return result;
		Vec3f end = start + displacement;
		AABB swept = AABB(Vec3f(Maths::Min(start.x, end.x), Maths::Min(start.y, end.y), Maths::Min(start.z, end.z)) - half_extents,
			Vec3f(Maths::Max(start.x, end.x), Maths::Max(start.y, end.y), Maths::Max(start.z, end.z)) + half_extents);
		int[] candidates;
		tree_.QuerySweptBox(start, end, half_extents + Vec3f(0.02f, 0.02f, 0.02f), candidates);
		for (uint k = 0; k < candidates.size(); k++)
		{
			int ci = candidates[k];
			if (ci < 0 || ci >= int(colliders_.size()) || !colliders_[ci].alive || !colliders_[ci].enabled) continue;
			PhysicsColliderData@ c = colliders_[ci];
			PhysicsBodyData@ b = bodies_[c.body_index];
			if (!b.enabled || (c.layer & layer_mask) == 0) continue;
			if (c.body_index == ignore_body) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh.kind == PHYS_SHAPE_PLANE) continue;
			Vec3f pos; Quaternion ori; GetColliderWorldPose(ci, pos, ori);
			if (sh.kind == PHYS_SHAPE_MESH)
			{
				PhysicsMeshShape@ mesh = cast<PhysicsMeshShape@>(sh);
				int[] tris;
				MeshQuery(mesh, pos, ori, swept, tris);
				for (uint ti = 0; ti < tris.size(); ti++)
				{
					int tri = tris[ti];
					sweep_triangle_.BuildTriangle(mesh.vertices[int(mesh.indices[tri * 3])],
						mesh.vertices[int(mesh.indices[tri * 3 + 1])], mesh.vertices[int(mesh.indices[tri * 3 + 2])]);
					PhysicsSweepResult@ sr = PhysicsSweepResult();
					if (!PhysSweepBoxConvex(start, displacement, half_extents, sweep_triangle_, pos, ori, PHYS_SPECULATIVE_MARGIN, sr)) continue;
					if (sr.t < result.t - 0.000001f || (Maths::Abs(sr.t - result.t) <= 0.000001f && (!result.hit || sr.normal.y > result.normal.y + 0.000001f)))
					{
						result.hit = true; result.t = sr.t; result.normal = sr.normal; result.collider_id = c.id; result.feature_id = tri;
					}
				}
			}
			else
			{
				PhysicsConvexShape@ conv = cast<PhysicsConvexShape@>(sh);
				if (conv is null) continue;
				PhysicsSweepResult@ sr = PhysicsSweepResult();
				if (!PhysSweepBoxConvex(start, displacement, half_extents, conv, pos, ori, PHYS_SPECULATIVE_MARGIN, sr)) continue;
				if (sr.t < result.t - 0.000001f || (Maths::Abs(sr.t - result.t) <= 0.000001f && (!result.hit || sr.normal.y > result.normal.y + 0.000001f)))
				{
					result.hit = true; result.t = sr.t; result.normal = sr.normal; result.collider_id = c.id; result.feature_id = -1;
				}
			}
		}
		// Plane colliders are unbounded and therefore do not live in the tree.
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || !c.enabled || (c.layer & layer_mask) == 0 || !bodies_[c.body_index].enabled) continue;
			if (c.body_index == ignore_body) continue;
			PhysicsShape@ sh = shapes_[c.shape_index];
			if (sh.kind != PHYS_SHAPE_PLANE) continue;
			Vec3f pos; Quaternion ori; GetColliderWorldPose(int(i), pos, ori);
			PhysicsPlaneShape@ pl = cast<PhysicsPlaneShape@>(sh);
			Vec3f pn; float poff; PlaneWorld(pl, pos, ori, pn, poff);
			ConsiderPlaneSweep(start, displacement, half_extents, pn, poff, c.id, result);
		}
		return result;
	}

	void ConsiderPlaneSweep(Vec3f start, Vec3f displacement, Vec3f half, Vec3f nw, float off, int id, PhysicsSweepResult@ result)
	{
		float ext = dot_half(nw, half);
		float gap = (PhysDot(nw, start) - ext) - off;
		float vn = PhysDot(nw, displacement);
		float t = -1.0f;
		if (gap < -0.00001f)
		{
			t = 0.0f;
		}
		else if (vn < -0.000000001f)
		{
			t = gap / (-vn);
		}
		if (t < 0.0f || t > 1.0f) return;
		if (t < result.t - 0.000001f || (Maths::Abs(t - result.t) <= 0.000001f && (!result.hit || nw.y > result.normal.y + 0.000001f)))
		{
			result.hit = true; result.t = t; result.normal = nw; result.collider_id = id; result.feature_id = -2;
		}
	}

	PhysicsSweepResult@ SweepAABB(Vec3f position, Vec3f half_extents, Vec3f displacement, u16 mask = PHYS_LAYER_WORLD)
	{
		return SweepBox(position, displacement, half_extents, mask);
	}

	// -- Simulation ---------------------------------------------------------

	// Extra substeps are only useful when a bullet is about to reach a
	// collision during this tick. Checking the trajectory first keeps distant
	// projectiles and free-falling cubes on the normal one-substep path.
	private int BulletSubstepCount(int index, PhysicsBodyData@ b, float dt)
	{
		float speed = b.velocity.Length() + b.angular_velocity.Length() * 2.0f;
		float thickness = 1.0e30f;
		for (uint k = 0; k < colliders_.size(); k++)
		{
			PhysicsColliderData@ c = colliders_[k];
			if (!c.alive || !c.enabled || c.body_index != index) continue;
			PhysicsShape@ shape = shapes_[c.shape_index];
			if (shape.kind == PHYS_SHAPE_PLANE) continue;
			Vec3f extent = (shape.local_max - shape.local_min) * 0.5f;
			float thin = 2.0f * Maths::Min(extent.x, Maths::Min(extent.y, extent.z));
			if (thin < thickness) thickness = thin;
		}
		// A discrete step that moves less than the body's thinnest dimension
		// cannot pass completely through a collider it touches.
		if (thickness >= 1.0e29f || speed * dt <= thickness * 0.9f) return 1;
		AABB bounds = GetBodyBounds(index, b.generation);
		Vec3f center = (bounds.min + bounds.max) * 0.5f;
		Vec3f half = (bounds.max - bounds.min) * 0.5f;
		Vec3f displacement = b.velocity * dt + gravity * (b.gravity_scale * 0.5f * dt * dt);
		u16 mask = 0;
		for (uint k = 0; k < colliders_.size(); k++)
		{
			PhysicsColliderData@ c = colliders_[k];
			if (c.alive && c.enabled && c.body_index == index) mask |= c.mask;
		}
		if (mask == 0) return 1;
		PhysicsSweepResult@ hit = SweepBox(center, displacement, half, mask, index);
		if (!hit.hit || hit.feature_id == -2) return 1; // Infinite planes never need a sweep.
		if (-PhysDot(b.velocity, hit.normal) > 0.25f)
			return int(Maths::Min(8.0f, Maths::Ceil(speed * dt / (thickness * 0.9f))));
		// A body already resting on a surface reports that surface at t=0.
		// Lift the probe off it and look for a wall in the remaining travel.
		if (hit.normal.y <= 0.5f) return 1;
		hit = SweepBox(center + hit.normal * (PHYS_SPECULATIVE_MARGIN + 0.01f), displacement, half, mask, index);
		if (!hit.hit || hit.feature_id == -2 || -PhysDot(b.velocity, hit.normal) <= 0.25f) return 1;
		return int(Maths::Min(8.0f, Maths::Ceil(speed * dt / (thickness * 0.9f))));
	}

	void Step(float dt)
	{
		if (busy || !PhysFinite(dt) || dt <= 0.0f) return;
		if (dt > 0.1f) dt = 0.1f;
		busy = true;
		step_time = dt;
		// Bullet bodies and very short high-speed moves use additional substeps
		// so discrete SAT never skips a thin obstacle.
		int substeps = 1;
		for (uint i = 0; i < bodies_.size(); i++)
		{
			PhysicsBodyData@ b = bodies_[i];
			if (!b.alive || !b.enabled || b.type != PHYS_BODY_DYNAMIC || !b.awake) continue;
			if (b.bullet)
			{
				int need = BulletSubstepCount(int(i), b, dt);
				if (need > substeps) substeps = need;
			}
		}
		if (substeps > 8) substeps = 8;
		for (int s = 0; s < substeps; s++) StepSubstep(dt / float(substeps));
		step_time = dt;
		busy = false;
	}

	Vec3f InvInertiaWorld(PhysicsBodyData@ b, Vec3f v)
	{
		if (b.rotation_locked || b.type != PHYS_BODY_DYNAMIC) return Vec3f_ZERO;
		return PhysRotate(b.orientation, PhysRotateInverse(b.orientation, v) * b.inv_inertia_local);
	}

	Vec3f PointVelocity(PhysicsBodyData@ b, Vec3f r)
	{
		return b.velocity + b.angular_velocity.Cross(r);
	}

	float ContactMass(PhysicsBodyData@ a, PhysicsBodyData@ b, Vec3f rA, Vec3f rB, Vec3f axis)
	{
		float k = 0.0f;
		if (a.type == PHYS_BODY_DYNAMIC && a.inv_mass > 0.0f)
			k += a.inv_mass + PhysDot(axis, InvInertiaWorld(a, rA.Cross(axis)).Cross(rA));
		if (b.type == PHYS_BODY_DYNAMIC && b.inv_mass > 0.0f)
			k += b.inv_mass + PhysDot(axis, InvInertiaWorld(b, rB.Cross(axis)).Cross(rB));
		return k;
	}

	void ApplyPairImpulse(PhysicsBodyData@ a, PhysicsBodyData@ b, Vec3f rA, Vec3f rB, Vec3f impulse)
	{
		if (a.type == PHYS_BODY_DYNAMIC && a.inv_mass > 0.0f)
		{
			a.velocity -= impulse * a.inv_mass;
			a.angular_velocity -= InvInertiaWorld(a, rA.Cross(impulse));
		}
		if (b.type == PHYS_BODY_DYNAMIC && b.inv_mass > 0.0f)
		{
			b.velocity += impulse * b.inv_mass;
			b.angular_velocity += InvInertiaWorld(b, rB.Cross(impulse));
		}
	}

	bool BuildPairManifold(int ci, int cj, float margin, PhysicsManifold@ result)
	{
		result.separated = true;
		result.points.resize(0);
		result.feature_ids.resize(0);
		result.normals.resize(0);
		result.depths.resize(0);
		PhysicsColliderData@ cA = colliders_[ci];
		PhysicsColliderData@ cB = colliders_[cj];
		PhysicsShape@ sA = shapes_[cA.shape_index];
		PhysicsShape@ sB = shapes_[cB.shape_index];
		Vec3f pA; Quaternion qA; Vec3f pB; Quaternion qB;
		GetColliderWorldPose(ci, pA, qA);
		GetColliderWorldPose(cj, pB, qB);
		PhysicsBodyData@ bA = bodies_[cA.body_index];
		PhysicsBodyData@ bB = bodies_[cB.body_index];
		Vec3f ca = bA.position; Vec3f cb = bB.position;

		// Plane against a convex polyhedron (or mesh vertices). The plane's
		// positive side is its solid-free side.
		if (sA.kind == PHYS_SHAPE_PLANE || sB.kind == PHYS_SHAPE_PLANE)
		{
			if (sA.kind == PHYS_SHAPE_PLANE && sB.kind == PHYS_SHAPE_PLANE) return false;
			bool plane_is_a = sA.kind == PHYS_SHAPE_PLANE;
			PhysicsPlaneShape@ pl = cast<PhysicsPlaneShape@>(plane_is_a ? sA : sB);
			PhysicsShape@ other = plane_is_a ? sB : sA;
			if (other.kind != PHYS_SHAPE_CONVEX && other.kind != PHYS_SHAPE_BOX && other.kind != PHYS_SHAPE_HULL && other.kind != PHYS_SHAPE_MESH) return false;
			Vec3f pPos = plane_is_a ? pA : pB;
			Quaternion pOri = plane_is_a ? qA : qB;
			Vec3f oPos = plane_is_a ? pB : pA;
			Quaternion oOri = plane_is_a ? qB : qA;
			Vec3f pn; float poff; PlaneWorld(pl, pPos, pOri, pn, poff);
			float min_d = 1.0e30f;
			Vec3f[] verts;
			if (other.kind == PHYS_SHAPE_MESH)
			{
				PhysicsMeshShape@ ms = cast<PhysicsMeshShape@>(other);
				for (uint i = 0; i < ms.vertices.size(); i++) verts.insertLast(oPos + PhysRotate(oOri, ms.vertices[i]));
			}
			else
			{
				PhysicsConvexShape@ cv = cast<PhysicsConvexShape@>(other);
				if (cv is null) return false;
				for (uint i = 0; i < cv.vertices.size(); i++) verts.insertLast(oPos + PhysRotate(oOri, cv.vertices[i]));
			}
			for (uint i = 0; i < verts.size(); i++)
			{
				float d = PhysDot(pn, verts[i]) - poff;
				if (d < min_d) min_d = d;
			}
			if (min_d > margin) return false;
			result.normal = plane_is_a ? pn : pn * -1.0f;
			result.penetration = -min_d;
			result.separated = min_d > 0.0f;
			// Keep a corner-first impact on the tight patch. Once the body is
			// nearly at rest, include the whole near-flat support patch. A
			// rocking box otherwise swaps between one-point manifolds on
			// opposite edges, dropping its warm start and chattering.
			int other_ci = plane_is_a ? cj : ci;
			PhysicsBodyData@ other_body = bodies_[colliders_[other_ci].body_index];
			bool resting_patch = other_body.type == PHYS_BODY_DYNAMIC && other_body.awake
				&& other_body.velocity.SquaredLength() < PHYS_PLANE_RESTING_SPEED_SQ
				&& other_body.angular_velocity.SquaredLength() < PHYS_PLANE_RESTING_SPIN_SQ;
			float threshold = min_d + (resting_patch ? PHYS_PLANE_RESTING_PATCH : PHYS_PLANE_IMPACT_PATCH);
			for (uint pass = 0; pass < 4; pass++)
			{
				int best = -1;
				float best_d = 1.0e30f;
				for (uint i = 0; i < verts.size(); i++)
				{
					float d = PhysDot(pn, verts[i]) - poff;
					if (d > threshold) continue;
					bool used = false;
					for (uint k = 0; k < result.feature_ids.size(); k++)
						if (result.feature_ids[k] == 4000 + int(i)) used = true;
					if (used) continue;
					// Pick spread points: the extreme first, then farthest from
					// the current patch; this avoids duplicate coplanar verts.
					bool accept = result.points.size() == 0;
					float far = 0.0f;
					for (uint k = 0; k < result.points.size(); k++)
						far = Maths::Max(far, (verts[i] - result.points[k]).SquaredLength());
					if (result.points.size() == 1 || far > 0.0004f) accept = true;
					if (accept && d < best_d + 0.00001f) { best_d = d; best = int(i); }
				}
				if (best < 0) break;
				Vec3f v = verts[best];
				float d = PhysDot(pn, v) - poff;
				result.points.insertLast(v - pn * (d * 0.5f));
				result.feature_ids.insertLast(4000 + best);
				result.normals.insertLast(result.normal);
				result.depths.insertLast(-d);
			}
			return result.points.size() > 0;
		}

		bool a_mesh = sA.kind == PHYS_SHAPE_MESH;
		bool b_mesh = sB.kind == PHYS_SHAPE_MESH;
		if (a_mesh && b_mesh) return false;
		if (!a_mesh && !b_mesh)
		{
			PhysicsConvexShape@ caShape = cast<PhysicsConvexShape@>(sA);
			PhysicsConvexShape@ cbShape = cast<PhysicsConvexShape@>(sB);
			if (caShape is null || cbShape is null) return false;
			return PhysCollideConvex(caShape, pA, qA, cbShape, pB, qB, margin, result);
		}

		int mesh_ci = a_mesh ? ci : cj;
		int conv_ci = a_mesh ? cj : ci;
		PhysicsMeshShape@ mesh = cast<PhysicsMeshShape@>(a_mesh ? sA : sB);
		PhysicsConvexShape@ conv = cast<PhysicsConvexShape@>(a_mesh ? sB : sA);
		if (mesh is null || conv is null) return false;
		PhysicsColliderData@ mc = colliders_[mesh_ci];
		PhysicsColliderData@ cc = colliders_[conv_ci];
		Vec3f mp = a_mesh ? pA : pB; Quaternion mq = a_mesh ? qA : qB;
		Vec3f cp = a_mesh ? pB : pA; Quaternion cq = a_mesh ? qB : qA;
		AABB convBounds = cc.bounds;
		// Hot-path mesh lookup stays inline: passing the triangle list through a
		// helper made otherwise trivial broadphase queries dominate the tick.
		AABB expandedQuery = PhysExpand(convBounds, margin);
		mesh_query_scratch_.resize(0);
		if (mesh.root >= 0)
		{
			Quaternion qinv = mq.Inverse();
			Vec3f qlo = Vec3f(1.0e30f, 1.0e30f, 1.0e30f);
			Vec3f qhi = Vec3f(-1.0e30f, -1.0e30f, -1.0e30f);
			for (int c = 0; c < 8; c++)
			{
				Vec3f corner = Vec3f((c & 1) != 0 ? expandedQuery.max.x : expandedQuery.min.x,
					(c & 2) != 0 ? expandedQuery.max.y : expandedQuery.min.y,
					(c & 4) != 0 ? expandedQuery.max.z : expandedQuery.min.z);
				Vec3f l = PhysRotate(qinv, corner - mp);
				qlo.x = Maths::Min(qlo.x, l.x); qlo.y = Maths::Min(qlo.y, l.y); qlo.z = Maths::Min(qlo.z, l.z);
				qhi.x = Maths::Max(qhi.x, l.x); qhi.y = Maths::Max(qhi.y, l.y); qhi.z = Maths::Max(qhi.z, l.z);
			}
			AABB qlocal = AABB(qlo, qhi);
			mesh_query_stack_.resize(0);
			mesh_query_stack_.insertLast(mesh.root);
			while (mesh_query_stack_.size() > 0)
			{
				int ni = mesh_query_stack_[mesh_query_stack_.size() - 1];
				mesh_query_stack_.resize(mesh_query_stack_.size() - 1);
				PhysicsMeshNode@ qnode = mesh.nodes[ni];
				if (!PhysOverlapsAABB(qnode.bounds, qlocal)) continue;
				if (qnode.left >= 0) { mesh_query_stack_.insertLast(qnode.left); mesh_query_stack_.insertLast(qnode.right); }
				else
				{
					for (int k = qnode.start; k < qnode.start + qnode.count; k++) mesh_query_scratch_.insertLast(mesh.tri_order[k]);
				}
			}
		}
		bool has_any = false;
		PhysicsManifold@ best = mesh_manifold_;
		best.points.resize(0);
		best.feature_ids.resize(0);
		best.normals.resize(0);
		best.depths.resize(0);
		best.penetration = 0.0f;
		best.separated = true;
		for (uint tk = 0; tk < mesh_query_scratch_.size(); tk++)
		{
			int tri = mesh_query_scratch_[tk];
			sweep_triangle_.BuildTriangle(mesh.vertices[int(mesh.indices[tri * 3])],
				mesh.vertices[int(mesh.indices[tri * 3 + 1])], mesh.vertices[int(mesh.indices[tri * 3 + 2])]);
			PhysicsManifold@ m = triangle_manifold_;
			bool hit;
			if (a_mesh) hit = PhysCollideConvex(sweep_triangle_, mp, mq, conv, cp, cq, margin, m);
			else hit = PhysCollideConvex(conv, cp, cq, sweep_triangle_, mp, mq, margin, m);
			if (!hit) continue;
			if (!has_any || m.penetration > best.penetration)
			{
				has_any = true;
				best.penetration = m.penetration;
				best.separated = m.separated;
			}
			// Keep all overlapping triangles, including a second face of a
			// ridge. Each point carries its own normal and depth so a corner
			// cannot be pulled toward only the steeper triangle.
			for (uint p = 0; p < m.points.size() && best.points.size() < 12; p++)
			{
				Vec3f mn = m.normals.size() > p ? m.normals[p] : m.normal;
				float md = m.depths.size() > p ? m.depths[p] : m.penetration;
				bool duplicate = false;
				for (uint q = 0; q < best.points.size(); q++)
					if ((m.points[p] - best.points[q]).SquaredLength() < 0.000001f
						&& PhysDot(mn, best.normals[q]) > 0.9999f) duplicate = true;
				if (!duplicate)
				{
					best.points.insertLast(m.points[p]);
					best.feature_ids.insertLast(tri * 10007 + m.feature_ids[p]);
					best.normals.insertLast(mn);
					best.depths.insertLast(md);
				}
			}
		}
		if (!has_any) return false;
		result.normal = best.normals[0];
		result.penetration = best.penetration;
		result.separated = best.separated;
		for (uint p = 0; p < best.points.size(); p++)
		{
			result.points.insertLast(best.points[p]);
			result.feature_ids.insertLast(best.feature_ids[p]);
			result.normals.insertLast(best.normals[p]);
			result.depths.insertLast(best.depths[p]);
		}
		return result.points.size() > 0;
	}

	PhysicsContactPair@ FindOldPair(PhysicsContactPair@[] old, int ca, int cb)
	{
		for (uint i = 0; i < old.size(); i++)
			if (old[i].collider_a == ca && old[i].collider_b == cb) return old[i];
		return null;
	}

	void ConsiderContactPair(int ci, int cj, PhysicsContactPair@[] old, int current_tick)
	{
		if (ci > cj) { int tmp = ci; ci = cj; cj = tmp; }
		if (ci == cj) return;
		if (ci < 0 || cj >= int(colliders_.size())) return;
		PhysicsColliderData@ ca = colliders_[ci];
		PhysicsColliderData@ cb = colliders_[cj];
		if (!ca.alive || !cb.alive || !ca.enabled || !cb.enabled) return;
		PhysicsBodyData@ ba = bodies_[ca.body_index];
		PhysicsBodyData@ bb = bodies_[cb.body_index];
		if (!ba.enabled || !bb.enabled) return;
		if (ba.type == PHYS_BODY_STATIC && bb.type == PHYS_BODY_STATIC) return;
		if ((ca.layer & cb.mask) == 0 || (cb.layer & ca.mask) == 0) return;
		// The broadphase proxy is deliberately fat. Reject pairs whose real
		// bounds are farther apart than the speculative contact margin. Plane
		// bounds are not a finite box and take their own analytic path below.
		float tm = PHYS_SPECULATIVE_MARGIN;
		if (shapes_[ca.shape_index].kind != PHYS_SHAPE_PLANE && shapes_[cb.shape_index].kind != PHYS_SHAPE_PLANE)
		{
			if (ca.bounds.max.x + tm < cb.bounds.min.x || cb.bounds.max.x + tm < ca.bounds.min.x
				|| ca.bounds.max.y + tm < cb.bounds.min.y || cb.bounds.max.y + tm < ca.bounds.min.y
				|| ca.bounds.max.z + tm < cb.bounds.min.z || cb.bounds.max.z + tm < ca.bounds.min.z) return;
		}
		PhysicsManifold@ m = sweep_manifold_;
		if (!BuildPairManifold(ci, cj, PHYS_SPECULATIVE_MARGIN, m)) return;
		if (m.penetration < -PHYS_SPECULATIVE_MARGIN - 0.00001f) return;
		PhysicsContactPair@ oldp = FindOldPair(old, ci, cj);
		PhysicsContactPair@ p = PhysicsContactPair();
		p.collider_a = ci;
		p.collider_b = cj;
		p.body_a = ca.body_index;
		p.body_b = cb.body_index;
		p.normal = m.normal;
		p.penetration = m.penetration;
		p.friction = Maths::Sqrt(Maths::Max(0.0f, ca.friction * cb.friction));
		p.restitution = Maths::Max(ca.restitution, cb.restitution);
		p.last_touched = current_tick;
		p.fresh = true;
		// New contacts outnumber old ones when a box settles onto a wider
		// support patch. Let each cached point seed at most one new point so a
		// sudden manifold expansion cannot copy the same impulse several times.
		int old_point_used = 0;
		for (uint k = 0; k < m.points.size(); k++)
		{
			PhysicsContactPoint pt;
			pt.position = m.points[k];
			pt.normal = m.normals.size() > k ? m.normals[k] : m.normal;
			float point_depth = m.depths.size() > k ? m.depths[k] : m.penetration;
			pt.separation = -point_depth;
			// Keep one anchor on each surface instead of two copies of the
			// midpoint. The position solver can then measure the current
			// overlap again after every correction pass, including motion
			// caused by neighbouring contacts in the same pass.
			pt.local_a = PhysRotateInverse(ba.orientation,
				pt.position + pt.normal * (point_depth * 0.5f) - ba.position);
			pt.local_b = PhysRotateInverse(bb.orientation,
				pt.position - pt.normal * (point_depth * 0.5f) - bb.position);
			pt.feature_id = m.feature_ids[k];
			if (oldp !is null && PhysDot(oldp.normal, pt.normal) > 0.85f)
			{
				int match = -1;
				float closest = 0.0025f;
				for (uint q = 0; q < oldp.points.size(); q++)
				{
					if ((old_point_used & (1 << q)) != 0) continue;
					PhysicsContactPoint@ op = oldp.points[q];
					if (PhysDot(op.normal, pt.normal) < 0.85f) continue;
					Vec3f oa = ba.position + PhysRotate(ba.orientation, op.local_a);
					Vec3f ob = bb.position + PhysRotate(bb.orientation, op.local_b);
					float distance = ((oa + ob) * 0.5f - pt.position).SquaredLength();
					if (op.feature_id == pt.feature_id) distance -= 0.01f;
					if (distance < closest)
					{
						closest = distance;
						match = int(q);
					}
				}
				if (match >= 0)
				{
					old_point_used |= 1 << match;
					PhysicsContactPoint@ op = oldp.points[match];
					pt.warm_impulse = op.normal * op.normal_impulse
						+ op.tangent1 * op.tangent_impulse_1
						+ op.tangent2 * op.tangent_impulse_2;
					pt.warm = op.normal_impulse > 0.0f;
					if (pt.warm) p.fresh = false;
				}
			}
			p.points.insertLast(pt);
		}
		contacts_.insertLast(p);
	}

	void RebuildContacts()
	{
		PhysicsContactPair@[] old = contacts_;
		contacts_.resize(0);
		int[] candidates;
		for (uint i = 0; i < colliders_.size(); i++)
		{
			PhysicsColliderData@ c = colliders_[i];
			if (!c.alive || !c.enabled) continue;
			PhysicsBodyData@ b = bodies_[c.body_index];
			// Only pairs with a dynamic participant can ever produce a contact.
			// Avoid querying the tree and narrowphase on the static level hulls.
			if (!b.enabled || b.type != PHYS_BODY_DYNAMIC || shapes_[c.shape_index].kind == PHYS_SHAPE_PLANE) continue;
			tree_.QueryBox(c.proxy, candidates);
			for (uint k = 0; k < candidates.size(); k++)
			{
				int j = candidates[k];
				if (j == int(i)) continue;
				if (j < 0 || j >= int(colliders_.size())) continue;
				PhysicsColliderData@ other = colliders_[j];
				if (!other.alive || !other.enabled) continue;
				PhysicsBodyData@ ob = bodies_[other.body_index];
				if (!ob.enabled) continue;
				// A dynamic-dynamic pair is emitted once, by the lower index.
				if (ob.type == PHYS_BODY_DYNAMIC && j < int(i)) continue;
				ConsiderContactPair(int(i), j, old, tick);
			}
		}
		// Infinite planes are not in the tree. Pair them only with enabled dynamic
		// colliders; static-static pairs can never produce a contact.
		for (uint p = 0; p < colliders_.size(); p++)
		{
			PhysicsColliderData@ pc = colliders_[p];
			if (!pc.alive || !pc.enabled || shapes_[pc.shape_index].kind != PHYS_SHAPE_PLANE) continue;
			if (!bodies_[pc.body_index].enabled) continue;
			for (uint j = 0; j < colliders_.size(); j++)
			{
				if (p == j) continue;
				PhysicsColliderData@ oc = colliders_[j];
				if (!oc.alive || !oc.enabled || !bodies_[oc.body_index].enabled) continue;
				if (bodies_[oc.body_index].type != PHYS_BODY_DYNAMIC || shapes_[oc.shape_index].kind == PHYS_SHAPE_PLANE) continue;
				ConsiderContactPair(int(p), int(j), old, tick);
			}
		}
	}

	void IntegrateBodies(float dt)
	{
		for (uint i = 0; i < bodies_.size(); i++)
		{
			PhysicsBodyData@ b = bodies_[i];
			b.moved = false;
			if (!b.alive || !b.enabled || b.type != PHYS_BODY_DYNAMIC || !b.awake || b.inv_mass <= 0.0f) continue;
			bool was_grounded = b.grounded;
			b.grounded = false;
			float lin;
			if (b.use_air_sliding_drag)
			{
				float drag = was_grounded ? b.sliding_drag : b.air_drag;
				lin = 1.0f / (1.0f + Maths::Max(0.0f, drag) * dt);
			}
			else lin = Maths::Max(0.0f, 1.0f - b.linear_damping * dt);
			float ang = Maths::Max(0.0f, 1.0f - b.angular_damping * dt);
			b.velocity.x *= lin; b.velocity.y *= lin; b.velocity.z *= lin;
			b.angular_velocity *= ang;
			b.velocity += gravity * (b.gravity_scale * dt);
			if (b.inv_mass > 0.0f) b.velocity += b.force * (b.inv_mass * dt);
			if (!b.rotation_locked)
			{
				Vec3f local_torque = PhysRotateInverse(b.orientation, b.torque);
				b.angular_velocity += PhysRotate(b.orientation, local_torque * b.inv_inertia_local) * dt;
			}
			else b.angular_velocity = Vec3f_ZERO;
			b.force = Vec3f_ZERO;
			b.torque = Vec3f_ZERO;
			b.position += b.velocity * dt;
			if (!b.rotation_locked) b.orientation = PhysIntegrateOrientation(b.orientation, b.angular_velocity, dt);
			b.moved = true;
		}
	}

	void StepSubstep(float dt)
	{
		tick++;
		IntegrateBodies(dt);
		RefreshBroadphase();
		RebuildContacts();
		SolveContacts(dt);
		RefreshBroadphase();
	}

	// Signed overlap measured from the two surface anchors of the contact, not
	// from the depth that was sampled before the solver started moving bodies.
	// Positive means penetrating.
	float CurrentPointPenetration(PhysicsContactPair@ c, PhysicsContactPoint@ pt)
	{
		PhysicsBodyData@ a = bodies_[c.body_a];
		PhysicsBodyData@ b = bodies_[c.body_b];
		Vec3f wa = a.position + PhysRotate(a.orientation, pt.local_a);
		Vec3f wb = b.position + PhysRotate(b.orientation, pt.local_b);
		return -PhysDot(wb - wa, pt.normal);
	}

	float CurrentContactPenetration(PhysicsContactPair@ c)
	{
		float deepest = -1.0e30f;
		for (uint p = 0; p < c.points.size(); p++)
		{
			PhysicsContactPoint@ pt = c.points[p];
			float depth = CurrentPointPenetration(c, pt);
			if (depth > deepest) deepest = depth;
		}
		if (c.points.size() == 0) return -1.0e30f;
		return deepest;
	}

	// Contacts, islands, sleeping, warm-started sequential impulses and
	// positional recovery all operate on PhysicsWorld's own records.
	void SolveContacts(float dt)
	{
		PrepareSolveIslands();
		PrestepContactConstraints(dt);
		ApplyWarmStartImpulses();
		SolveVelocityConstraints();
		SolvePositionConstraints();
		UpdateGroundedContacts();
		if (sleep_enabled) UpdateSleepIslands(dt);
	}

	private void PrepareSolveIslands()
	{
		int nb = int(bodies_.size());
		solve_parent_.resize(nb);
		for (int i = 0; i < nb; i++)
		{
			if (bodies_[i].alive && bodies_[i].enabled && bodies_[i].type == PHYS_BODY_DYNAMIC) solve_parent_[i] = i;
			else solve_parent_[i] = -1;
		}
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			if (solve_parent_[c.body_a] < 0 || solve_parent_[c.body_b] < 0) continue;
			int ra = PhysFindRoot(solve_parent_, c.body_a);
			int rb = PhysFindRoot(solve_parent_, c.body_b);
			if (ra != rb) solve_parent_[rb] = ra;
		}
		solve_root_awake_.resize(nb);
		solve_root_contact_.resize(nb);
		for (int i = 0; i < nb; i++)
		{
			solve_root_awake_[i] = false;
			solve_root_contact_[i] = false;
			if (solve_parent_[i] >= 0)
			{
				int r = PhysFindRoot(solve_parent_, i);
				if (bodies_[i].awake or !sleep_enabled) solve_root_awake_[r] = true;
			}
		}
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			PhysicsBodyData@ a = bodies_[c.body_a];
			PhysicsBodyData@ b = bodies_[c.body_b];
			if (a.type != PHYS_BODY_DYNAMIC && b.type != PHYS_BODY_DYNAMIC) continue;
			// Speculative pairs do not hold an island together.
			if (c.penetration < -0.0001f) continue;
			if (solve_parent_[c.body_a] >= 0) solve_root_contact_[PhysFindRoot(solve_parent_, c.body_a)] = true;
			if (solve_parent_[c.body_b] >= 0) solve_root_contact_[PhysFindRoot(solve_parent_, c.body_b)] = true;
			// A moving awake body wakes every dynamic body it touches.
			if (a.type == PHYS_BODY_DYNAMIC && b.type == PHYS_BODY_DYNAMIC)
			{
				if (a.awake && !b.awake && a.velocity.SquaredLength() + a.angular_velocity.SquaredLength() > 0.000001f)
					{ b.awake = true; b.sleep_time = 0.0f; }
				if (b.awake && !a.awake && b.velocity.SquaredLength() + b.angular_velocity.SquaredLength() > 0.000001f)
					{ a.awake = true; a.sleep_time = 0.0f; }
				int root = PhysFindRoot(solve_parent_, c.body_a);
				if (a.awake || b.awake) solve_root_awake_[root] = true;
			}
			if (a.type == PHYS_BODY_DYNAMIC && a.awake && b.type == PHYS_BODY_STATIC) solve_root_awake_[PhysFindRoot(solve_parent_, c.body_a)] = true;
			if (b.type == PHYS_BODY_DYNAMIC && b.awake && a.type == PHYS_BODY_STATIC) solve_root_awake_[PhysFindRoot(solve_parent_, c.body_b)] = true;
		}
		// Root parent may have changed while marking; resolve again.
		for (int i = 0; i < nb; i++)
		{
			if (solve_parent_[i] < 0) continue;
			int r = PhysFindRoot(solve_parent_, i);
			if (solve_root_awake_[r] && !bodies_[i].awake)
			{
				bodies_[i].awake = true;
				bodies_[i].sleep_time = 0.0f;
			}
		}
	}

	// Tangent bases, effective masses and restitution. Incoming velocities must
	// be measured before any cached impulse from the previous substep is applied.
	private void PrestepContactConstraints(float dt)
	{
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			PhysicsBodyData@ a = bodies_[c.body_a];
			PhysicsBodyData@ b = bodies_[c.body_b];
			bool active = (a.type == PHYS_BODY_DYNAMIC && a.awake) || (b.type == PHYS_BODY_DYNAMIC && b.awake);
			if (!active) continue;
			for (uint p = 0; p < c.points.size(); p++)
			{
				PhysicsContactPoint@ pt = c.points[p];
				Vec3f n = pt.normal;
				Vec3f t1 = n.Cross(Vec3f(0.0f, 1.0f, 0.0f));
				if (t1.SquaredLength() < 0.0001f) t1 = n.Cross(Vec3f(1.0f, 0.0f, 0.0f));
				t1.Normalize();
				Vec3f t2 = n.Cross(t1);
				pt.tangent1 = t1; pt.tangent2 = t2;
				if (pt.warm)
				{
					// Project the cached world-space impulse onto the new basis.
					// Copying tangent scalars across a rotated basis kicks boxes.
					float wn = PhysDot(pt.warm_impulse, n);
					pt.normal_impulse = wn > 0.0f ? wn : 0.0f;
					pt.tangent_impulse_1 = PhysDot(pt.warm_impulse, t1);
					pt.tangent_impulse_2 = PhysDot(pt.warm_impulse, t2);
					// The warm start must apply the same projected, clipped
					// normal that the velocity iteration starts from.
					pt.warm_impulse = n * pt.normal_impulse
						+ t1 * pt.tangent_impulse_1 + t2 * pt.tangent_impulse_2;
				}
				Vec3f rA = PhysRotate(a.orientation, pt.local_a);
				Vec3f rB = PhysRotate(b.orientation, pt.local_b);
				Vec3f vrel = PointVelocity(b, rB) - PointVelocity(a, rA);
				float vn0 = PhysDot(vrel, n);
				float gap = -CurrentPointPenetration(c, pt);
				if (gap > 0.0f)
					// A speculative point may close its gap during this step,
					// but must not receive a touching-contact impulse early.
					pt.restitution_bias = -gap / dt;
				else
					pt.restitution_bias = vn0 < -PHYS_RESTITUTION_THRESHOLD ? -c.restitution * vn0 : 0.0f;
				float kn = ContactMass(a, b, rA, rB, n);
				float k1 = ContactMass(a, b, rA, rB, t1);
				float k2 = ContactMass(a, b, rA, rB, t2);
				pt.normal_mass = kn > 0.00000001f ? 1.0f / kn : 0.0f;
				pt.tangent_mass_1 = k1 > 0.00000001f ? 1.0f / k1 : 0.0f;
				pt.tangent_mass_2 = k2 > 0.00000001f ? 1.0f / k2 : 0.0f;
			}
		}
	}

	private void ApplyWarmStartImpulses()
	{
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			PhysicsBodyData@ a = bodies_[c.body_a];
			PhysicsBodyData@ b = bodies_[c.body_b];
			bool active = (a.type == PHYS_BODY_DYNAMIC && a.awake) || (b.type == PHYS_BODY_DYNAMIC && b.awake);
			if (!active) continue;
			for (uint p = 0; p < c.points.size(); p++)
			{
				PhysicsContactPoint@ pt = c.points[p];
				if (!pt.warm) continue;
				Vec3f rA = PhysRotate(a.orientation, pt.local_a);
				Vec3f rB = PhysRotate(b.orientation, pt.local_b);
				ApplyPairImpulse(a, b, rA, rB, pt.warm_impulse);
			}
		}
	}

	private void SolveVelocityConstraints()
	{
		for (int iteration = 0; iteration < solver_iterations; iteration++)
		{
			for (uint k = 0; k < contacts_.size(); k++)
			{
				PhysicsContactPair@ c = contacts_[k];
				PhysicsBodyData@ a = bodies_[c.body_a];
				PhysicsBodyData@ b = bodies_[c.body_b];
				bool active = (a.type == PHYS_BODY_DYNAMIC && a.awake) || (b.type == PHYS_BODY_DYNAMIC && b.awake);
				if (!active) continue;
				for (uint p = 0; p < c.points.size(); p++)
				{
					PhysicsContactPoint@ pt = c.points[p];
					Vec3f n = pt.normal; Vec3f t1 = pt.tangent1; Vec3f t2 = pt.tangent2;
					Vec3f rA = PhysRotate(a.orientation, pt.local_a);
					Vec3f rB = PhysRotate(b.orientation, pt.local_b);
					Vec3f vrel = PointVelocity(b, rB) - PointVelocity(a, rA);
					float vn = PhysDot(vrel, n);
					// Positive bias is the separating speed an impact should keep.
					float delta_n = -(vn - pt.restitution_bias) * pt.normal_mass;
					float old_n = pt.normal_impulse;
					float new_n = old_n + delta_n;
					if (new_n < 0.0f) new_n = 0.0f;
					float dn = new_n - old_n;
					if (dn != 0.0f) ApplyPairImpulse(a, b, rA, rB, n * dn);
					pt.normal_impulse = new_n;
					// Friction sees the updated normal velocity. Both tangents
					// share one Coulomb circle.
					vrel = PointVelocity(b, rB) - PointVelocity(a, rA);
					float vt1 = PhysDot(vrel, t1);
					float vt2 = PhysDot(vrel, t2);
					float old1 = pt.tangent_impulse_1;
					float old2 = pt.tangent_impulse_2;
					float cand1 = old1 - vt1 * pt.tangent_mass_1;
					float cand2 = old2 - vt2 * pt.tangent_mass_2;
					float max_f = c.friction * new_n;
					float mag = Maths::Sqrt(cand1 * cand1 + cand2 * cand2);
					if (mag > max_f && mag > 0.00000001f)
					{
						float scale = max_f / mag;
						cand1 *= scale; cand2 *= scale;
					}
					float d1 = cand1 - old1;
					float d2 = cand2 - old2;
					if (d1 != 0.0f || d2 != 0.0f) ApplyPairImpulse(a, b, rA, rB, t1 * d1 + t2 * d2);
					pt.tangent_impulse_1 = cand1;
					pt.tangent_impulse_2 = cand2;
				}
			}
		}
	}

	// Nonlinear position recovery. Each pass measures overlap from the current
	// world-space anchors, so lifting a lower box immediately changes the depth
	// seen by the body resting on it. This is separate from the velocity solve:
	// it injects no velocity, and only moves awake dynamic bodies.
	private void SolvePositionConstraints()
	{
		for (int pass = 0; pass < 16; pass++)
		{
			for (uint k = 0; k < contacts_.size(); k++)
			{
				PhysicsContactPair@ c = contacts_[k];
				PhysicsBodyData@ a = bodies_[c.body_a];
				PhysicsBodyData@ b = bodies_[c.body_b];
				bool activeA = a.type == PHYS_BODY_DYNAMIC && a.enabled && a.awake;
				bool activeB = b.type == PHYS_BODY_DYNAMIC && b.enabled && b.awake;
				if (!activeA && !activeB) continue;
				float invA = activeA ? a.inv_mass : 0.0f;
				float invB = activeB ? b.inv_mass : 0.0f;
				if (invA + invB <= 0.0f) continue;
				for (uint p = 0; p < c.points.size(); p++)
				{
					PhysicsContactPoint@ pt = c.points[p];
					float penetration = CurrentPointPenetration(c, pt);
					// Leave room below the sleep/ground tolerance so iterative
					// recovery settles at a supported, non-penetrating depth.
					float target = PHYS_LINEAR_SLOP * 0.5f;
					if (penetration <= target) continue;
					Vec3f n = pt.normal;
					Vec3f rA = PhysRotate(a.orientation, pt.local_a);
					Vec3f rB = PhysRotate(b.orientation, pt.local_b);
					float k = invA + invB;
					if (k <= 0.00000001f) continue;
					float amount = (penetration - target) * PHYS_BAUMGARTE / k;
					if (invA > 0.0f)
					{
						a.position -= n * (amount * invA);
						a.moved = true;
					}
					if (invB > 0.0f)
					{
						b.position += n * (amount * invB);
						b.moved = true;
					}
				}
			}
		}
		for (uint k = 0; k < contacts_.size(); k++)
			contacts_[k].penetration = CurrentContactPenetration(contacts_[k]);
	}

	private void UpdateGroundedContacts()
	{
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			if (c.penetration < -0.0001f) continue;
			PhysicsBodyData@ a = bodies_[c.body_a];
			PhysicsBodyData@ b = bodies_[c.body_b];
			for (uint p = 0; p < c.points.size(); p++)
			{
				if (-CurrentPointPenetration(c, c.points[p]) > 0.0001f) continue;
				Vec3f n = c.points[p].normal;
				if (b.type == PHYS_BODY_DYNAMIC && b.awake && n.y > 0.5f) b.grounded = true;
				if (a.type == PHYS_BODY_DYNAMIC && a.awake && -n.y > 0.5f) a.grounded = true;
			}
		}
	}

	// An island sleeps only as a whole, only while contacting something, and
	// only after every member has been slow for the full interval. Root ready
	// flags make this O(bodies + contacts) instead of rescanning every body for
	// every candidate island member.
	private void UpdateSleepIslands(float dt)
	{
		int nb = int(bodies_.size());
		solve_low_.resize(nb);
		solve_root_penetrating_.resize(nb);
		solve_root_all_ready_.resize(nb);
		for (int i = 0; i < nb; i++)
		{
			solve_root_penetrating_[i] = false;
			solve_root_all_ready_[i] = solve_parent_[i] == i;
		}
		for (uint k = 0; k < contacts_.size(); k++)
		{
			PhysicsContactPair@ c = contacts_[k];
			if (c.penetration <= PHYS_SLEEP_PENETRATION) continue;
			if (solve_parent_[c.body_a] >= 0)
				solve_root_penetrating_[PhysFindRoot(solve_parent_, c.body_a)] = true;
			if (solve_parent_[c.body_b] >= 0)
				solve_root_penetrating_[PhysFindRoot(solve_parent_, c.body_b)] = true;
		}
		for (int i = 0; i < nb; i++)
		{
			solve_low_[i] = false;
			if (solve_parent_[i] < 0) continue;
			PhysicsBodyData@ b = bodies_[i];
			solve_low_[i] = b.velocity.SquaredLength() < PHYS_SLEEP_LINEAR * PHYS_SLEEP_LINEAR
				&& b.angular_velocity.SquaredLength() < PHYS_SLEEP_ANGULAR * PHYS_SLEEP_ANGULAR;
			int r = PhysFindRoot(solve_parent_, i);
			if (!solve_low_[i]) b.sleep_time = 0.0f;
			else if (solve_root_contact_[r] && solve_root_awake_[r]) b.sleep_time += dt;
			if (!solve_low_[i] || b.sleep_time < PHYS_SLEEP_TIME) solve_root_all_ready_[r] = false;
		}
		for (int i = 0; i < nb; i++)
		{
			if (solve_parent_[i] < 0) continue;
			int r = PhysFindRoot(solve_parent_, i);
			if (!solve_root_contact_[r] || !solve_root_awake_[r] || solve_root_penetrating_[r]
				|| !solve_root_all_ready_[r]) continue;
			bodies_[i].awake = false;
			bodies_[i].sleep_time = 0.0f;
		}
	}

	// -- Compatibility constructors ----------------------------------------

	PhysicsBody@ AddBody(Vec3f position, Vec3f half_extents,
		u16 layer = PHYS_LAYER_ACTOR, u16 mask = PHYS_LAYER_WORLD)
	{
		PhysicsBody@ b = CreateBody(position, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), PHYS_BODY_DYNAMIC);
		if (b is null) return null;
		if (AddBoxToBody(b, half_extents, -1.0f, -1.0f, layer, mask) is null)
		{
			DestroyBody(b);
			return null;
		}
		SetBodyMass(b.index, b.generation, 1.0f);
		SetBodyDamping(b.index, b.generation, 0.0f, 0.0f);
		SetBodyRotationLocked(b.index, b.generation, true);
		return b;
	}

	PhysicsRigidBody@ CreateRigidBody(Vec3f position, Quaternion orientation,
		int type = PHYS_BODY_DYNAMIC)
	{
		if (!PhysFiniteVec(position) || !PhysValidQuatForNetwork(orientation)) return null;
		int index = AllocateBody();
		bodies_[index].position = position;
		bodies_[index].orientation = PhysQuatNormalized(orientation);
		bodies_[index].type = type;
		revision++;
		return PhysicsRigidBody(this, index, bodies_[index].generation);
	}

	PhysicsRigidBody@ AddRigidBody(Vec3f position, Vec3f half_extents,
		Quaternion orientation, float mass = 1.0f, u16 layer = PHYS_LAYER_ACTOR,
		u16 mask = PHYS_LAYER_WORLD)
	{
		PhysicsRigidBody@ b = CreateRigidBody(position, orientation, PHYS_BODY_DYNAMIC);
		if (b is null) return null;
		if (AddBoxToBody(b, half_extents, -1.0f, -1.0f, layer, mask) is null)
		{
			DestroyBody(b);
			return null;
		}
		SetBodyMass(b.index, b.generation, Maths::Max(0.01f, mass));
		return b;
	}

	// -- Character controllers ----------------------------------------------

	PhysicsMoveResult MoveActor(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, u16 layer_mask = PHYS_LAYER_ALL,
		bool was_grounded = false, float ground_snap = PHYS_GROUND_SNAP_DOWN)
	{
		return PhysMoveActor(this, position, velocity, half_extents, dt,
			layer_mask, was_grounded, ground_snap);
	}

	PhysicsMoveResult MoveCharacter(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, float step_height,
		u16 layer_mask = PHYS_LAYER_ALL, bool was_grounded = false)
	{
		return PhysMoveCharacter(this, position, velocity, half_extents, dt,
			step_height, layer_mask, was_grounded);
	}
};

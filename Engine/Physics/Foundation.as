// GoldenEngine physics foundation.
//
// Shapes are immutable resources. Bodies and colliders are simulation data
// owned by PhysicsWorld; the small PhysicsBody/PhysicsCollider objects handed
// to game code are generation-checked views, not mutable simulation records.
// Units are metres, seconds and kilograms. +Y is up.

const u16 PHYS_LAYER_WORLD   = 1;
const u16 PHYS_LAYER_ACTOR   = 2;
const u16 PHYS_LAYER_TRIGGER = 4;
const u16 PHYS_LAYER_ALL     = 0xFFFF;

const float PHYS_WALKABLE_SLOPE_DEGREES = 40.0f;
const float PHYS_WALKABLE_SLOPE_COS = 0.76604444f;
const float PHYS_GROUND_SNAP_DOWN = 0.35f;
const float PHYS_TERRAIN_SNAP_DOWN = PHYS_GROUND_SNAP_DOWN;
const float PHYS_TERRAIN_MAX_CLIMB = 0.5f;

// A small, fixed margin gives approaching contacts a chance to act before the
// shapes actually overlap. It is also the separation allowed between resting
// contacts. Keeping it here (rather than in a movement corner case) means all
// body types and all geometry pairs share one tolerance.
const float PHYS_SPECULATIVE_MARGIN = 0.02f;
const float PHYS_LINEAR_SLOP = 0.002f;
const float PHYS_BAUMGARTE = 0.8f;
// A moving box may first touch a plane on a single corner. Its resting support
// patch can be much wider than the speculative margin while it rocks through
// a few degrees. Keep impacts tight, then include nearby support vertices once
// the body is slow enough for its weight to be shared across the patch.
const float PHYS_PLANE_IMPACT_PATCH = 0.003f;
const float PHYS_PLANE_RESTING_PATCH = 0.05f;
const float PHYS_PLANE_RESTING_SPEED_SQ = 1.5f;
const float PHYS_PLANE_RESTING_SPIN_SQ = 1.0f;
const float PHYS_SLEEP_LINEAR = 0.035f;
const float PHYS_SLEEP_ANGULAR = 0.12f;
const float PHYS_SLEEP_TIME = 0.55f;
// A supported island can stay at rest with a stable, sub-centimetre overlap
// left over by iterative recovery. That tiny residual must not keep it awake
// forever; deeper unresolved penetration still blocks sleeping.
const float PHYS_SLEEP_PENETRATION = PHYS_LINEAR_SLOP * 5.0f;
const float PHYS_RESTITUTION_THRESHOLD = 1.0f;
const float PHYS_DEFAULT_FRICTION = 0.65f;
const float PHYS_DEFAULT_RESTITUTION = 0.12f;
const float PHYS_DEFAULT_LINEAR_DAMPING = 0.05f;
const float PHYS_DEFAULT_ANGULAR_DAMPING = 0.15f;
const float PHYS_DEFAULT_GRAVITY = -20.0f;
// Authored hull planes arrive rounded (the level data reaches ~0.006 m
// residual), not re-derived after every normal is normalized. Keep the face
// builder tolerant enough to retain those planes instead of dropping a hull.
const float PHYS_HULL_PLANE_TOLERANCE = 0.01f;

const int PHYS_SHAPE_GENERIC = 0;
const int PHYS_SHAPE_CONVEX = 1;
const int PHYS_SHAPE_BOX = 2;
const int PHYS_SHAPE_HULL = 3;
const int PHYS_SHAPE_MESH = 4;
const int PHYS_SHAPE_PLANE = 5;

const int PHYS_BODY_STATIC = 0;
const int PHYS_BODY_DYNAMIC = 1;

float PhysDot(Vec3f a, Vec3f b)
{
	return a.x * b.x + a.y * b.y + a.z * b.z;
}

Vec3f PhysCross(Vec3f a, Vec3f b)
{
	return Vec3f(a.y * b.z - a.z * b.y,
		a.z * b.x - a.x * b.z,
		a.x * b.y - a.y * b.x);
}

float PhysLength(Vec3f v)
{
	return Maths::Sqrt(PhysDot(v, v));
}

bool PhysFinite(float v)
{
	return v == v && v > -1.0e30f && v < 1.0e30f;
}

bool PhysFiniteVec(Vec3f v)
{
	return PhysFinite(v.x) && PhysFinite(v.y) && PhysFinite(v.z);
}

Quaternion PhysQuatNormalized(Quaternion q)
{
	float len = Maths::Sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
	if (len < 0.000001f)
		return Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
	q.x /= len;
	q.y /= len;
	q.z /= len;
	q.w /= len;
	// One canonical representative for replicated rotations: q and -q are the
	// same orientation, and Game/RigidCubeEntity only sends xyz.
	if (q.w < 0.0f)
	{
		q.x = -q.x;
		q.y = -q.y;
		q.z = -q.z;
		q.w = -q.w;
	}
	return q;
}

Vec3f PhysRotate(Quaternion q, Vec3f v)
{
	Vec3f local = v;
	return q * local;
}

Vec3f PhysRotateInverse(Quaternion q, Vec3f v)
{
	Vec3f local = v;
	return q.Inverse() * local;
}

Vec3f PhysTransformPoint(Vec3f p, Quaternion q, Vec3f t)
{
	return t + PhysRotate(q, p);
}

Vec3f PhysTransformInverse(Vec3f p, Quaternion q, Vec3f t)
{
	return PhysRotateInverse(q, p - t);
}

AABB PhysUnion(AABB a, AABB b)
{
	return AABB(Vec3f(Maths::Min(a.min.x, b.min.x), Maths::Min(a.min.y, b.min.y),
		Maths::Min(a.min.z, b.min.z)),
		Vec3f(Maths::Max(a.max.x, b.max.x), Maths::Max(a.max.y, b.max.y),
		Maths::Max(a.max.z, b.max.z)));
}

AABB PhysExpand(AABB a, float amount)
{
	return AABB(a.min - Vec3f(amount, amount, amount),
		a.max + Vec3f(amount, amount, amount));
}

bool PhysOverlapsAABB(AABB a, AABB b)
{
	return a.max.x >= b.min.x && a.min.x <= b.max.x
		&& a.max.y >= b.min.y && a.min.y <= b.max.y
		&& a.max.z >= b.min.z && a.min.z <= b.max.z;
}

bool PhysContainsPoint(AABB a, Vec3f p)
{
	return p.x >= a.min.x && p.x <= a.max.x && p.y >= a.min.y && p.y <= a.max.y
		&& p.z >= a.min.z && p.z <= a.max.z;
}

// Segment (0..1) against a fattened bounds of an AABB.
bool PhysSegmentAABB(Vec3f start, Vec3f end, AABB box, float padding)
{
	float t0 = 0.0f;
	float t1 = 1.0f;
	Vec3f d = end - start;
	Vec3f lo = box.min - Vec3f(padding, padding, padding);
	Vec3f hi = box.max + Vec3f(padding, padding, padding);
	float[] s = { start.x, start.y, start.z };
	float[] v = { d.x, d.y, d.z };
	float[] loa = { lo.x, lo.y, lo.z };
	float[] hia = { hi.x, hi.y, hi.z };
	for (int i = 0; i < 3; i++)
	{
		if (Maths::Abs(v[i]) < 0.00000001f)
		{
			if (s[i] < loa[i] || s[i] > hia[i]) return false;
			continue;
		}
		float inv = 1.0f / v[i];
		float a = (loa[i] - s[i]) * inv;
		float b = (hia[i] - s[i]) * inv;
		if (a > b) { float tmp = a; a = b; b = tmp; }
		if (a > t0) t0 = a;
		if (b < t1) t1 = b;
		if (t0 > t1) return false;
	}
	return true;
}

bool PhysValidQuatForNetwork(Quaternion q)
{
	return PhysFinite(q.x) && PhysFinite(q.y) && PhysFinite(q.z) && PhysFinite(q.w)
		&& q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w > 0.000001f;
}

int PhysFindRoot(int[]& parent, int x)
{
	int root = x;
	while (parent[root] != root) root = parent[root];
	while (parent[x] != x)
	{
		int next = parent[x];
		parent[x] = root;
		x = next;
	}
	return root;
}

// Quaternion derivative qdot = 0.5 * (omega, 0) * q. Integrating with the
// exponential map keeps orientations well behaved even at low tick rates.
Quaternion PhysIntegrateOrientation(Quaternion q, Vec3f omega, float dt)
{
	float angle = PhysLength(omega) * dt;
	if (angle < 0.00000001f) return q;
	Vec3f axis = omega * (dt / angle);
	float s = Maths::Sin(angle * 0.5f);
	Quaternion dq(axis.x * s, axis.y * s, axis.z * s, Maths::Cos(angle * 0.5f));
	return PhysQuatNormalized(dq * q);
}

// ---------------------------------------------------------------------------
// Shape resources.

class PhysicsShape
{
	int id = -1;
	int kind = PHYS_SHAPE_GENERIC;
	Vec3f local_min;
	Vec3f local_max;
	float bounding_radius = 0.0f;

	void GetSupportLocal(Vec3f direction, Vec3f&out point) const
	{
		point = Vec3f(0.0f, 0.0f, 0.0f);
	}
};

class PhysicsConvexShape : PhysicsShape
{
	Vec3f[] vertices;
	Vec3f[] face_normals;
	int[] face_first;
	int[] face_vertices;
	int[] edge_a;
	int[] edge_b;

	void CommonBounds()
	{
		kind = PHYS_SHAPE_CONVEX;
		if (vertices.size() == 0)
		{
			local_min = Vec3f_ZERO;
			local_max = Vec3f_ZERO;
			bounding_radius = 0.0f;
			return;
		}
		Vec3f lo = vertices[0];
		Vec3f hi = vertices[0];
		for (uint i = 1; i < vertices.size(); i++)
		{
			lo.x = Maths::Min(lo.x, vertices[i].x);
			lo.y = Maths::Min(lo.y, vertices[i].y);
			lo.z = Maths::Min(lo.z, vertices[i].z);
			hi.x = Maths::Max(hi.x, vertices[i].x);
			hi.y = Maths::Max(hi.y, vertices[i].y);
			hi.z = Maths::Max(hi.z, vertices[i].z);
		}
		local_min = lo;
		local_max = hi;
		float r2 = 0.0f;
		for (uint i = 0; i < vertices.size(); i++)
		{
			float d2 = vertices[i].SquaredLength();
			if (d2 > r2) r2 = d2;
		}
		bounding_radius = Maths::Sqrt(r2);
	}

	void BuildEdgesFromFaces()
	{
		edge_a.resize(0);
		edge_b.resize(0);
		int face_count = int(face_first.size()) - 1;
		for (int f = 0; f < face_count; f++)
		{
			int first = face_first[f];
			int count = face_first[f + 1] - first;
			for (int i = 0; i < count; i++)
			{
				int a = face_vertices[first + i];
				int b = face_vertices[first + (i + 1) % count];
				if (a > b) { int tmp = a; a = b; b = tmp; }
				bool exists = false;
				for (uint e = 0; e < edge_a.size(); e++)
				{
					if (edge_a[e] == a && edge_b[e] == b) { exists = true; break; }
				}
				if (!exists)
				{
					edge_a.insertLast(a);
					edge_b.insertLast(b);
				}
			}
		}
	}

	void GetSupportLocal(Vec3f direction, Vec3f&out point) const
	{
		if (vertices.size() == 0) { point = Vec3f_ZERO; return; }
		point = vertices[0];
		float best = PhysDot(point, direction);
		for (uint i = 1; i < vertices.size(); i++)
		{
			float d = PhysDot(vertices[i], direction);
			if (d > best) { best = d; point = vertices[i]; }
		}
	}
};

class PhysicsBoxShape : PhysicsConvexShape
{
	Vec3f half_extents;

	void Build(Vec3f half)
	{
		half_extents = half;
		vertices.resize(0);
		float xs = half.x; float ys = half.y; float zs = half.z;
		vertices.insertLast(Vec3f(-xs, -ys, -zs));
		vertices.insertLast(Vec3f( xs, -ys, -zs));
		vertices.insertLast(Vec3f( xs,  ys, -zs));
		vertices.insertLast(Vec3f(-xs,  ys, -zs));
		vertices.insertLast(Vec3f(-xs, -ys,  zs));
		vertices.insertLast(Vec3f( xs, -ys,  zs));
		vertices.insertLast(Vec3f( xs,  ys,  zs));
		vertices.insertLast(Vec3f(-xs,  ys,  zs));

		face_normals.resize(0);
		face_first.resize(0);
		face_vertices.resize(0);
		face_first.insertLast(0);
		int[] ids;
		ids = { 0, 4, 7, 3 }; AddFace(Vec3f(-1, 0, 0), ids);
		ids = { 1, 2, 6, 5 }; AddFace(Vec3f(1, 0, 0), ids);
		ids = { 0, 1, 5, 4 }; AddFace(Vec3f(0, -1, 0), ids);
		ids = { 3, 7, 6, 2 }; AddFace(Vec3f(0, 1, 0), ids);
		ids = { 0, 3, 2, 1 }; AddFace(Vec3f(0, 0, -1), ids);
		ids = { 4, 5, 6, 7 }; AddFace(Vec3f(0, 0, 1), ids);
		BuildEdgesFromFaces();
		CommonBounds();
		// CommonBounds marks convex shapes; a box keeps its more specific kind
		// so the facade can report its local half extents.
		kind = PHYS_SHAPE_BOX;
	}

	void AddFace(Vec3f normal, int[] ids)
	{
		face_normals.insertLast(normal);
		for (uint i = 0; i < ids.size(); i++) face_vertices.insertLast(ids[i]);
		face_first.insertLast(int(face_vertices.size()));
	}
};

class PhysicsHullShape : PhysicsConvexShape
{
	bool Build(Vec3f[] in_vertices, Vec3f[] in_normals, float[] in_offsets)
	{
		kind = PHYS_SHAPE_HULL;
		vertices.resize(0);
		for (uint i = 0; i < in_vertices.size(); i++)
		{
			if (!PhysFiniteVec(in_vertices[i])) return false;
			vertices.insertLast(in_vertices[i]);
		}
		if (vertices.size() < 4 || in_normals.size() < 4 || in_offsets.size() < in_normals.size())
			return false;

		face_normals.resize(0);
		face_first.resize(0);
		face_vertices.resize(0);
		face_first.insertLast(0);
		for (uint p = 0; p < in_normals.size(); p++)
		{
			float len = in_normals[p].Length();
			if (len < 0.00001f || !PhysFinite(len) || !PhysFinite(in_offsets[p])) return false;
			Vec3f n = in_normals[p] * (1.0f / len);
			float off = in_offsets[p] / len;
			int[] on_plane;
			on_plane.resize(0);
			for (uint v = 0; v < vertices.size(); v++)
			{
				if (Maths::Abs(PhysDot(n, vertices[v]) - off) < PHYS_HULL_PLANE_TOLERANCE)
					on_plane.insertLast(int(v));
			}
			if (on_plane.size() < 3) return false;

			// Order the face polygon around its normal. The hull is convex, so
			// angular ordering around the centroid is its real boundary loop.
			Vec3f center = Vec3f_ZERO;
			for (uint i = 0; i < on_plane.size(); i++) center += vertices[on_plane[i]];
			center *= 1.0f / float(on_plane.size());
			Vec3f tangent = n.Cross(Vec3f(0.0f, 1.0f, 0.0f));
			if (tangent.SquaredLength() < 0.01f) tangent = n.Cross(Vec3f(1.0f, 0.0f, 0.0f));
			tangent.Normalize();
			Vec3f bitangent = n.Cross(tangent);
			float[] angle;
			angle.resize(on_plane.size());
			for (uint i = 0; i < on_plane.size(); i++)
			{
				Vec3f d = vertices[on_plane[i]] - center;
				angle[i] = Maths::ATan2(PhysDot(d, bitangent), PhysDot(d, tangent));
			}
			for (uint i = 1; i < on_plane.size(); i++)
			{
				int key = on_plane[i]; float ka = angle[i];
				int j = int(i) - 1;
				while (j >= 0 && angle[j] > ka)
				{
					on_plane[j + 1] = on_plane[j];
					angle[j + 1] = angle[j];
					j--;
				}
				on_plane[j + 1] = key;
				angle[j + 1] = ka;
			}
			face_normals.insertLast(n);
			for (uint i = 0; i < on_plane.size(); i++) face_vertices.insertLast(on_plane[i]);
			face_first.insertLast(int(face_vertices.size()));
		}
		BuildEdgesFromFaces();
		CommonBounds();
		return true;
	}

	bool BuildTriangle(Vec3f a, Vec3f b, Vec3f c)
	{
		Vec3f n = PhysCross(b - a, c - a);
		if (n.SquaredLength() < 0.00000001f) return false;
		n.Normalize();
		vertices.resize(0);
		vertices.insertLast(a); vertices.insertLast(b); vertices.insertLast(c);
		face_normals.resize(0); face_first.resize(0); face_vertices.resize(0);
		face_normals.insertLast(n); face_first.insertLast(0);
		face_vertices.insertLast(0); face_vertices.insertLast(1); face_vertices.insertLast(2);
		face_first.insertLast(3);
		face_normals.insertLast(n * -1.0f); face_first.insertLast(3);
		face_vertices.insertLast(0); face_vertices.insertLast(2); face_vertices.insertLast(1);
		face_first.insertLast(6);
		BuildEdgesFromFaces();
		CommonBounds();
		return true;
	}
};

class PhysicsMeshNode
{
	AABB bounds;
	int left = -1;
	int right = -1;
	int start = 0;
	int count = 0;
};

// A triangle mesh is an actual surface, not a heightfield. The tree is built
// once over triangle order; it never changes while the shape is alive.
class PhysicsMeshShape : PhysicsShape
{
	Vec3f[] vertices;
	uint[] indices;
	int[] tri_order;
	PhysicsMeshNode@[] nodes;
	int root = -1;
	int triangle_count = 0;

	bool Build(Vec3f[] in_vertices, uint[] in_indices)
	{
		kind = PHYS_SHAPE_MESH;
		vertices.resize(0);
		for (uint i = 0; i < in_vertices.size(); i++)
		{
			if (!PhysFiniteVec(in_vertices[i])) return false;
			vertices.insertLast(in_vertices[i]);
		}
		indices.resize(0);
		for (uint i = 0; i < in_indices.size(); i++) indices.insertLast(in_indices[i]);
		if (indices.size() < 3 || indices.size() % 3 != 0) return false;
		triangle_count = int(indices.size() / 3);
		for (uint i = 0; i < indices.size(); i++)
			if (indices[i] >= vertices.size()) return false;
		tri_order.resize(triangle_count);
		for (int i = 0; i < triangle_count; i++) tri_order[i] = i;
		nodes.resize(0);
		root = BuildNode(0, triangle_count);
		CommonBoundsFromVertices();
		return root >= 0;
	}

	void CommonBoundsFromVertices()
	{
		if (vertices.size() == 0) { local_min = Vec3f_ZERO; local_max = Vec3f_ZERO; return; }
		Vec3f lo = vertices[0]; Vec3f hi = vertices[0];
		for (uint i = 1; i < vertices.size(); i++)
		{
			lo.x = Maths::Min(lo.x, vertices[i].x); lo.y = Maths::Min(lo.y, vertices[i].y); lo.z = Maths::Min(lo.z, vertices[i].z);
			hi.x = Maths::Max(hi.x, vertices[i].x); hi.y = Maths::Max(hi.y, vertices[i].y); hi.z = Maths::Max(hi.z, vertices[i].z);
		}
		local_min = lo; local_max = hi;
		bounding_radius = (hi - lo).Length() * 0.5f;
	}

	float TriangleCenterAxis(int tri, int axis)
	{
		Vec3f a = vertices[int(indices[tri * 3])];
		Vec3f b = vertices[int(indices[tri * 3 + 1])];
		Vec3f c = vertices[int(indices[tri * 3 + 2])];
		if (axis == 0) return (a.x + b.x + c.x) / 3.0f;
		if (axis == 1) return (a.y + b.y + c.y) / 3.0f;
		return (a.z + b.z + c.z) / 3.0f;
	}

	int BuildNode(int start, int count)
	{
		int index = int(nodes.size());
		nodes.insertLast(PhysicsMeshNode());
		Vec3f lo = Vec3f(1.0e30f, 1.0e30f, 1.0e30f);
		Vec3f hi = Vec3f(-1.0e30f, -1.0e30f, -1.0e30f);
		for (int i = start; i < start + count; i++)
		{
			int tri = tri_order[i];
			for (int k = 0; k < 3; k++)
			{
				Vec3f p = vertices[int(indices[tri * 3 + k])];
				lo.x = Maths::Min(lo.x, p.x); lo.y = Maths::Min(lo.y, p.y); lo.z = Maths::Min(lo.z, p.z);
				hi.x = Maths::Max(hi.x, p.x); hi.y = Maths::Max(hi.y, p.y); hi.z = Maths::Max(hi.z, p.z);
			}
		}
		nodes[index].bounds = AABB(lo, hi);
		nodes[index].start = start;
		nodes[index].count = count;
		if (count <= 4) return index;
		Vec3f ext = hi - lo;
		int axis = 0;
		if (ext.y > ext.x && ext.y >= ext.z) axis = 1;
		else if (ext.z > ext.x && ext.z > ext.y) axis = 2;
		SortTriangles(start, count, axis);
		int left_count = count / 2;
		int left = BuildNode(start, left_count);
		int right = BuildNode(start + left_count, count - left_count);
		nodes[index].left = left;
		nodes[index].right = right;
		return index;
	}

	// In-place heapsort for a node's triangle range. Sorting each bucket by its
	// center on the split axis keeps sibling bounds compact. This has a hard
	// O(n log n) bound with no recursion, replacing the old quadratic insertion
	// sort on the full terrain mesh (tens of millions of visits).
	void SortTriangles(int start, int count, int axis)
	{
		if (count < 2) return;
		int end = start + count - 1;
		for (int i = start + (count >> 1) - 1; i >= start; i--) SiftDown(start, end, i, axis);
		for (int last = end; last > start; last--)
		{
			int tmp = tri_order[start];
			tri_order[start] = tri_order[last];
			tri_order[last] = tmp;
			SiftDown(start, last - 1, start, axis);
		}
	}

	void SiftDown(int start, int end, int root, int axis)
	{
		while (true)
		{
			int child = 2 * (root - start) + 1 + start;
			if (child > end) break;
			float child_key = TriangleCenterAxis(tri_order[child], axis);
			int right_child = child + 1;
			if (right_child <= end)
			{
				float right_key = TriangleCenterAxis(tri_order[right_child], axis);
				if (right_key > child_key) { child = right_child; child_key = right_key; }
			}
			if (TriangleCenterAxis(tri_order[root], axis) >= child_key) break;
			int tmp = tri_order[root];
			tri_order[root] = tri_order[child];
			tri_order[child] = tmp;
			root = child;
		}
	}
};

class PhysicsPlaneShape : PhysicsShape
{
	Vec3f normal = Vec3f(0.0f, 1.0f, 0.0f);
	float offset = 0.0f;
	void Build(Vec3f n, float off)
	{
		kind = PHYS_SHAPE_PLANE;
		normal = n;
		offset = off;
	}
};

// ---------------------------------------------------------------------------
// Plain simulation records. Only PhysicsWorld mutates these.

class PhysicsBodyData
{
	bool alive = false;
	uint generation = 0;
	// Public identity is independent of the recyclable storage slot and its
	// generation token. Hits and persisted references can use this id.
	int id = 0;
	int type = PHYS_BODY_STATIC;
	Vec3f position;
	Quaternion orientation;
	Vec3f velocity;
	Vec3f angular_velocity;
	Vec3f force;
	Vec3f torque;
	float mass = 0.0f;
	float inv_mass = 0.0f;
	Vec3f inv_inertia_local;
	float gravity_scale = 1.0f;
	float linear_damping = PHYS_DEFAULT_LINEAR_DAMPING;
	float angular_damping = PHYS_DEFAULT_ANGULAR_DAMPING;
	// Legacy AABB-body damping is selected from the previous step's contact
	// state. Rigid bodies keep the continuous linear_damping path above.
	float air_drag = 0.0f;
	float sliding_drag = 0.0f;
	bool use_air_sliding_drag = false;
	bool rotation_locked = false;
	bool enabled = true;
	bool awake = true;
	bool bullet = false;
	bool grounded = false;
	float sleep_time = 0.0f;
	bool island_awake = true;
	bool moved = false;
};

class PhysicsColliderData
{
	bool alive = false;
	bool implicit_floor = false;
	uint generation = 0;
	int id = 0;
	int body_index = -1;
	int shape_index = -1;
	Vec3f local_position;
	Quaternion local_orientation;
	float friction = PHYS_DEFAULT_FRICTION;
	float restitution = PHYS_DEFAULT_RESTITUTION;
	u16 layer = PHYS_LAYER_WORLD;
	u16 mask = PHYS_LAYER_WORLD | PHYS_LAYER_ACTOR;
	bool enabled = true;
	AABB bounds;
	AABB proxy;
	int tree_node = -1;
};

// Contact material for one point. The world owns the point objects in a
// persistent array; solver scratch is reused and never serialized.
class PhysicsContactPoint
{
	Vec3f position;
	Vec3f local_a;
	Vec3f local_b;
	Vec3f normal;
	Vec3f tangent1;
	Vec3f tangent2;
	float separation = 0.0f;
	float normal_impulse = 0.0f;
	float tangent_impulse_1 = 0.0f;
	float tangent_impulse_2 = 0.0f;
	float normal_mass = 0.0f;
	float tangent_mass_1 = 0.0f;
	float tangent_mass_2 = 0.0f;
	float restitution_bias = 0.0f;
	Vec3f warm_impulse;
	int feature_id = 0;
	bool warm = false;
	bool mesh_contact = false;
};

class PhysicsContactPair
{
	int collider_a = -1;
	int collider_b = -1;
	int body_a = -1;
	int body_b = -1;
	Vec3f normal;
	float penetration = 0.0f;
	PhysicsContactPoint[] points;
	float friction = 0.0f;
	float restitution = 0.0f;
	bool fresh = false;
	int last_touched = 0;
};

class PhysicsMoveResult
{
	Vec3f position;
	Vec3f velocity;
	bool grounded = false;
	Vec3f ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
};


// Fixed-step 3D physics primitives: static AABB colliders, collision layers,
// broadphase queries, ray/sweep tests and a small character mover.
//
// Boxes are bucketed in a compact 3D grid. Candidate lists are sorted by the
// original box order so exact tests and collision resolution see the same
// order as before. Hulls stay sorted by minimum X and use prefix maxima to
// skip leading non-reachers; terrain raycasts walk the XZ triangle buckets.
// Exact overlap, sweep and character-resolution tests are unchanged.

const u16 PHYS_LAYER_WORLD   = 1;
const u16 PHYS_LAYER_ACTOR   = 2;
const u16 PHYS_LAYER_TRIGGER = 4;
const u16 PHYS_LAYER_ALL     = 0xFFFF;

// Slopes whose surface normal is at least this vertical are treated as
// walkable: gravity will not make a character slide down them.
const float PHYS_WALKABLE_SLOPE_DEGREES = 40.0f;
const float PHYS_WALKABLE_SLOPE_COS = 0.76604444f; // cos(40 degrees)
// Terrain is continuous, so grounded actors may follow a downhill surface
// even when gravity alone would leave them a few centimetres above it. The
// caller supplies the previous tick's contact state via was_grounded.
const float PHYS_TERRAIN_SNAP_DOWN = 0.35f;
const float PHYS_TERRAIN_MAX_CLIMB = 0.5f;

class PhysicsBox
{
	AABB box;
	u16 layer = PHYS_LAYER_WORLD;
	int id = 0;

	PhysicsBox(AABB _box, u16 _layer, int _id)
	{
		// AABB is a reference type. Copy the values into a new AABB owned by
		// this box; storing _box directly would alias the caller's temporary.
		box = AABB(Vec3f(_box.min.x, _box.min.y, _box.min.z),
			Vec3f(_box.max.x, _box.max.y, _box.max.z));
		layer = _layer;
		id = _id;
	}
};

// Convex brush hull. Normals point outward and offsets are plane distances:
// a point is inside when dot(normal, p) <= offset for every plane. Vertices
// are kept explicitly so AABB-vs-hull SAT and ray clipping stay cheap.
class PhysicsHull
{
	Vec3f[] vertices;
	Vec3f[] normals;
	float[] offsets;
	int[] edge_a;
	int[] edge_b;
	AABB bounds;
	u16 layer = PHYS_LAYER_WORLD;
	int id = 0;

	void Build(Vec3f[]@ in_vertices, Vec3f[]@ in_normals, float[]@ in_offsets,
		u16 _layer, int _id)
	{
		vertices.resize(0);
		for (uint i = 0; i < in_vertices.size(); i++)
			vertices.insertLast(in_vertices[i]);
		normals.resize(0);
		for (uint i = 0; i < in_normals.size(); i++)
			normals.insertLast(in_normals[i]);
		offsets.resize(0);
		for (uint i = 0; i < in_offsets.size(); i++)
			offsets.insertLast(in_offsets[i]);

		if (vertices.size() > 0)
		{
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
			bounds = AABB(lo, hi);
		}
		else
		{
			bounds = AABB(Vec3f(0.0f, 0.0f, 0.0f), Vec3f(0.0f, 0.0f, 0.0f));
		}

		layer = _layer;
		id = _id;
		edge_a.resize(0);
		edge_b.resize(0);
		for (uint i = 0; i < vertices.size(); i++)
		{
			for (uint j = i + 1; j < vertices.size(); j++)
			{
				int shared = 0;
				for (uint k = 0; k < normals.size(); k++)
				{
					float di = PhysDot(normals[k], vertices[i]) - offsets[k];
					float dj = PhysDot(normals[k], vertices[j]) - offsets[k];
					if (Maths::Abs(di) < 0.01f && Maths::Abs(dj) < 0.01f)
						shared++;
				}
				if (shared >= 2)
				{
					edge_a.insertLast(int(i));
					edge_b.insertLast(int(j));
				}
			}
		}
	}
};

// Static terrain surface, stored as a thin indexed triangle mesh and bucketed
// in XZ cells. It is a surface, not a filled heightfield: the space below a
// displacement can be a tunnel. Vertical queries describe one column, while
// volume queries test the actual triangles.
class PhysicsTerrain
{
	Vec3f[] vertices;
	uint[] triangles;
	int[] cell_start;
	int[] cell_triangles;
	Vec3f bounds_min;
	Vec3f bounds_max;
	float inv_cell = 1.0f / 4.0f;
	int cells_x = 0;
	int cells_z = 0;
	uint[] ray_stamp;
	int[] ray_candidates;
	uint ray_generation = 0;
	u16 layer = PHYS_LAYER_WORLD;
	int id = 0;

	bool Build(Vec3f[]@ in_vertices, uint16[]@ in_indices, u16 _layer, int _id)
	{
		vertices.resize(0);
		for (uint i = 0; i < in_vertices.size(); i++)
			vertices.insertLast(in_vertices[i]);
		triangles.resize(0);
		for (uint i = 0; i + 2 < in_indices.size(); i += 3)
		{
			uint a = in_indices[i];
			uint b = in_indices[i + 1];
			uint c = in_indices[i + 2];
			if (a >= vertices.size() || b >= vertices.size()
				|| c >= vertices.size())
				continue;
			triangles.insertLast(a);
			triangles.insertLast(b);
			triangles.insertLast(c);
		}
		layer = _layer;
		id = _id;
		ray_stamp.resize(0);
		ray_candidates.resize(0);
		ray_generation = 0;
		uint tri_count = triangles.size() / 3;
		if (vertices.size() == 0 || tri_count == 0) return false;

		bounds_min = vertices[0];
		bounds_max = vertices[0];
		for (uint i = 1; i < vertices.size(); i++)
		{
			bounds_min.x = Maths::Min(bounds_min.x, vertices[i].x);
			bounds_min.y = Maths::Min(bounds_min.y, vertices[i].y);
			bounds_min.z = Maths::Min(bounds_min.z, vertices[i].z);
			bounds_max.x = Maths::Max(bounds_max.x, vertices[i].x);
			bounds_max.y = Maths::Max(bounds_max.y, vertices[i].y);
			bounds_max.z = Maths::Max(bounds_max.z, vertices[i].z);
		}
		cells_x = int((bounds_max.x - bounds_min.x) * inv_cell) + 1;
		cells_z = int((bounds_max.z - bounds_min.z) * inv_cell) + 1;
		if (cells_x < 1) cells_x = 1;
		if (cells_z < 1) cells_z = 1;
		int cell_count = cells_x * cells_z;
		cell_start.resize(cell_count + 1);
		for (int i = 0; i <= cell_count; i++) cell_start[i] = 0;

		// Count triangle references per cell, then prefix-sum into an offset
		// table. The second pass fills the compact reference array.
		for (uint t = 0; t < tri_count; t++)
		{
			int a = int(triangles[t * 3]);
			int b = int(triangles[t * 3 + 1]);
			int c = int(triangles[t * 3 + 2]);
			Vec3f va = vertices[a], vb = vertices[b], vc = vertices[c];
			int x0 = int((Maths::Min(va.x, Maths::Min(vb.x, vc.x))
				- bounds_min.x) * inv_cell);
			int x1 = int((Maths::Max(va.x, Maths::Max(vb.x, vc.x))
				- bounds_min.x) * inv_cell);
			int z0 = int((Maths::Min(va.z, Maths::Min(vb.z, vc.z))
				- bounds_min.z) * inv_cell);
			int z1 = int((Maths::Max(va.z, Maths::Max(vb.z, vc.z))
				- bounds_min.z) * inv_cell);
			if (x0 < 0) x0 = 0;
			if (z0 < 0) z0 = 0;
			if (x1 >= cells_x) x1 = cells_x - 1;
			if (z1 >= cells_z) z1 = cells_z - 1;
			for (int z = z0; z <= z1; z++)
				for (int x = x0; x <= x1; x++)
					cell_start[z * cells_x + x + 1]++;
		}
		for (int i = 0; i < cell_count; i++)
			cell_start[i + 1] += cell_start[i];
		cell_triangles.resize(cell_start[cell_count]);
		int[] cursor;
		cursor.resize(cell_count);
		for (int i = 0; i < cell_count; i++) cursor[i] = cell_start[i];
		for (uint t = 0; t < tri_count; t++)
		{
			int a = int(triangles[t * 3]);
			int b = int(triangles[t * 3 + 1]);
			int c = int(triangles[t * 3 + 2]);
			Vec3f va = vertices[a], vb = vertices[b], vc = vertices[c];
			int x0 = int((Maths::Min(va.x, Maths::Min(vb.x, vc.x))
				- bounds_min.x) * inv_cell);
			int x1 = int((Maths::Max(va.x, Maths::Max(vb.x, vc.x))
				- bounds_min.x) * inv_cell);
			int z0 = int((Maths::Min(va.z, Maths::Min(vb.z, vc.z))
				- bounds_min.z) * inv_cell);
			int z1 = int((Maths::Max(va.z, Maths::Max(vb.z, vc.z))
				- bounds_min.z) * inv_cell);
			if (x0 < 0) x0 = 0;
			if (z0 < 0) z0 = 0;
			if (x1 >= cells_x) x1 = cells_x - 1;
			if (z1 >= cells_z) z1 = cells_z - 1;
			for (int z = z0; z <= z1; z++)
				for (int x = x0; x <= x1; x++)
				{
					int cell = z * cells_x + x;
					cell_triangles[cursor[cell]] = int(t);
					cursor[cell]++;
				}
		}
		return true;
	}

	// Highest terrain surface in the column containing (x,z), regardless of
	// the Y being queried. Returns false outside the footprint or in a hole.
	// Callers deciding whether an actor is supported must compare the result
	// with the actor's feet so a roof does not pull the actor up from below.
	bool TopHeight(float x, float z, float&out height, Vec3f&out normal) const
	{
		if (cells_x <= 0 || cells_z <= 0
			|| x < bounds_min.x || x > bounds_max.x
			|| z < bounds_min.z || z > bounds_max.z)
			return false;
		int ix = int((x - bounds_min.x) * inv_cell);
		int iz = int((z - bounds_min.z) * inv_cell);
		if (ix < 0) ix = 0;
		if (iz < 0) iz = 0;
		if (ix >= cells_x) ix = cells_x - 1;
		if (iz >= cells_z) iz = cells_z - 1;
		int cell = iz * cells_x + ix;
		bool found = false;
		float best_y = -1000000000.0f;
		Vec3f best_normal(0.0f, 1.0f, 0.0f);
		for (int p = cell_start[cell]; p < cell_start[cell + 1]; p++)
		{
			int t = cell_triangles[p] * 3;
			Vec3f a = vertices[int(triangles[t])];
			Vec3f b = vertices[int(triangles[t + 1])];
			Vec3f c = vertices[int(triangles[t + 2])];
			float den = (b.z - c.z) * (a.x - c.x)
				+ (c.x - b.x) * (a.z - c.z);
			if (Maths::Abs(den) < 0.000001f) continue;
			float wa = ((b.z - c.z) * (x - c.x)
				+ (c.x - b.x) * (z - c.z)) / den;
			float wb = ((c.z - a.z) * (x - c.x)
				+ (a.x - c.x) * (z - c.z)) / den;
			float wc = 1.0f - wa - wb;
			if (wa < -0.0001f || wb < -0.0001f || wc < -0.0001f)
				continue;
			float y = wa * a.y + wb * b.y + wc * c.y;
			if (y <= best_y) continue;
			Vec3f n = PhysCross(b - a, c - a);
			if (n.y < 0.0f) n = n * -1.0f;
			if (n.Length() < 0.000001f) continue;
			n.Normalize();
			best_y = y;
			best_normal = n;
			found = true;
		}
		if (!found) return false;
		height = best_y;
		normal = best_normal;
		return true;
	}

	bool OnSurface(Vec3f point, float tolerance = 0.0005f) const
	{
		float height = 0.0f;
		Vec3f normal;
		if (!TopHeight(point.x, point.z, height, normal)) return false;
		return Maths::Abs(point.y - height) <= tolerance;
	}

	// True when any terrain triangle intersects the query volume. This is a
	// solid-vs-surface test, not a fill-below-the-roof test, so points in a
	// tunnel underneath a displacement do not count as overlapping it.
	bool IntersectsAABB(AABB query, float inflate = 0.0f) const
	{
		if (cells_x <= 0 || cells_z <= 0) return false;
		Vec3f qmin(query.min.x - inflate, query.min.y - inflate,
			query.min.z - inflate);
		Vec3f qmax(query.max.x + inflate, query.max.y + inflate,
			query.max.z + inflate);
		if (qmin.x > bounds_max.x || qmax.x < bounds_min.x
			|| qmin.y > bounds_max.y || qmax.y < bounds_min.y
			|| qmin.z > bounds_max.z || qmax.z < bounds_min.z)
			return false;
		int ix0 = int((qmin.x - bounds_min.x) * inv_cell);
		int ix1 = int((qmax.x - bounds_min.x) * inv_cell);
		int iz0 = int((qmin.z - bounds_min.z) * inv_cell);
		int iz1 = int((qmax.z - bounds_min.z) * inv_cell);
		if (ix0 < 0) ix0 = 0;
		if (iz0 < 0) iz0 = 0;
		if (ix1 >= cells_x) ix1 = cells_x - 1;
		if (iz1 >= cells_z) iz1 = cells_z - 1;
		Vec3f center = (qmin + qmax) * 0.5f;
		Vec3f half = (qmax - qmin) * 0.5f;
		for (int iz = iz0; iz <= iz1; iz++)
		{
			for (int ix = ix0; ix <= ix1; ix++)
			{
				int cell = iz * cells_x + ix;
				for (int p = cell_start[cell]; p < cell_start[cell + 1]; p++)
				{
					int t = cell_triangles[p] * 3;
					Vec3f a = vertices[int(triangles[t])];
					Vec3f b = vertices[int(triangles[t + 1])];
					Vec3f c = vertices[int(triangles[t + 2])];
					if (PhysTriangleIntersectsBox(a, b, c, center, half))
						return true;
				}
			}
		}
		return false;
	}

	// Nearest triangle intersection along a segment. Segment direction is
	// intentionally two-sided because terrain is also visible from below.
	private void SortTerrainRayCandidates()
	{
		int n = int(ray_candidates.size());
		for (int gap = n / 2; gap > 0; gap /= 2)
		{
			for (int i = gap; i < n; i++)
			{
				int value = ray_candidates[i];
				int j = i;
				while (j >= gap && ray_candidates[j - gap] > value)
				{
					ray_candidates[j] = ray_candidates[j - gap];
					j -= gap;
				}
				ray_candidates[j] = value;
			}
		}
	}

	// Walk the terrain's XZ buckets along the projected segment. Triangle
	// indices are de-duplicated and sorted so the public raycast still tests
	// them in the same order as the former all-triangles loop.
	private void CollectTerrainRayCandidates(Vec3f start, Vec3f end)
	{
		ray_candidates.resize(0);
		uint tri_count = triangles.size() / 3;
		if (tri_count == 0 || cells_x <= 0 || cells_z <= 0) return;
		if (ray_stamp.size() != tri_count)
		{
			ray_stamp.resize(tri_count);
			for (uint i = 0; i < tri_count; i++) ray_stamp[i] = 0;
			ray_generation = 0;
		}
		ray_generation++;
		if (ray_generation == 0)
		{
			for (uint i = 0; i < tri_count; i++) ray_stamp[i] = 0;
			ray_generation = 1;
		}
		uint generation = ray_generation;

		Vec3f delta = end - start;
		float t_enter = 0.0f;
		float t_exit = 1.0f;
		if (delta.x == 0.0f)
		{
			if (start.x < bounds_min.x || start.x > bounds_max.x) return;
		}
		else
		{
			float tx0 = (bounds_min.x - start.x) / delta.x;
			float tx1 = (bounds_max.x - start.x) / delta.x;
			if (tx0 > tx1)
			{
				float swap = tx0;
				tx0 = tx1;
				tx1 = swap;
			}
			if (tx0 > t_enter) t_enter = tx0;
			if (tx1 < t_exit) t_exit = tx1;
			if (t_enter > t_exit) return;
		}
		if (delta.z == 0.0f)
		{
			if (start.z < bounds_min.z || start.z > bounds_max.z) return;
		}
		else
		{
			float tz0 = (bounds_min.z - start.z) / delta.z;
			float tz1 = (bounds_max.z - start.z) / delta.z;
			if (tz0 > tz1)
			{
				float swap = tz0;
				tz0 = tz1;
				tz1 = swap;
			}
			if (tz0 > t_enter) t_enter = tz0;
			if (tz1 < t_exit) t_exit = tz1;
			if (t_enter > t_exit) return;
		}

		float sx = start.x + delta.x * t_enter;
		float sz = start.z + delta.z * t_enter;
		sx = Maths::Max(bounds_min.x, Maths::Min(bounds_max.x, sx));
		sz = Maths::Max(bounds_min.z, Maths::Min(bounds_max.z, sz));
		int ix = int((sx - bounds_min.x) * inv_cell);
		int iz = int((sz - bounds_min.z) * inv_cell);
		if (ix < 0) ix = 0;
		if (iz < 0) iz = 0;
		if (ix >= cells_x) ix = cells_x - 1;
		if (iz >= cells_z) iz = cells_z - 1;

		int step_x = delta.x > 0.0f ? 1 : (delta.x < 0.0f ? -1 : 0);
		int step_z = delta.z > 0.0f ? 1 : (delta.z < 0.0f ? -1 : 0);
		float cell_width = 1.0f / inv_cell;
		float tmax_x = 1000000000.0f;
		float tmax_z = 1000000000.0f;
		float tdelta_x = 1000000000.0f;
		float tdelta_z = 1000000000.0f;
		if (step_x > 0)
		{
			tmax_x = (bounds_min.x + float(ix + 1) * cell_width - start.x)
				/ delta.x;
			tdelta_x = cell_width / delta.x;
		}
		else if (step_x < 0)
		{
			tmax_x = (bounds_min.x + float(ix) * cell_width - start.x)
				/ delta.x;
			tdelta_x = -cell_width / delta.x;
		}
		if (step_z > 0)
		{
			tmax_z = (bounds_min.z + float(iz + 1) * cell_width - start.z)
				/ delta.z;
			tdelta_z = cell_width / delta.z;
		}
		else if (step_z < 0)
		{
			tmax_z = (bounds_min.z + float(iz) * cell_width - start.z)
				/ delta.z;
			tdelta_z = -cell_width / delta.z;
		}

		while (ix >= 0 && ix < cells_x && iz >= 0 && iz < cells_z)
		{
			int cell = iz * cells_x + ix;
			for (int p = cell_start[cell]; p < cell_start[cell + 1]; p++)
			{
				int triangle = cell_triangles[p];
				if (ray_stamp[triangle] == generation) continue;
				ray_stamp[triangle] = generation;
				ray_candidates.insertLast(triangle);
			}
			if (step_x == 0 && step_z == 0) break;
			if (tmax_x < tmax_z)
			{
				if (tmax_x > t_exit + 0.00001f) break;
				ix += step_x;
				tmax_x += tdelta_x;
			}
			else if (tmax_z < tmax_x)
			{
				if (tmax_z > t_exit + 0.00001f) break;
				iz += step_z;
				tmax_z += tdelta_z;
			}
			else
			{
				if (tmax_x > t_exit + 0.00001f) break;
				ix += step_x;
				iz += step_z;
				tmax_x += tdelta_x;
				tmax_z += tdelta_z;
			}
		}
		SortTerrainRayCandidates();
	}

	bool Raycast(Vec3f start, Vec3f end, float&out hit_t,
		Vec3f&out hit_normal)
	{
		CollectTerrainRayCandidates(start, end);
		Vec3f delta = end - start;
		float best = 1.0f;
		bool found = false;
		float dminx = Maths::Min(start.x, end.x);
		float dmaxx = Maths::Max(start.x, end.x);
		float dminy = Maths::Min(start.y, end.y);
		float dmaxy = Maths::Max(start.y, end.y);
		float dminz = Maths::Min(start.z, end.z);
		float dmaxz = Maths::Max(start.z, end.z);
		for (uint ci = 0; ci < ray_candidates.size(); ci++)
		{
			uint i = uint(ray_candidates[ci]);
			Vec3f a = vertices[int(triangles[i * 3])];
			Vec3f b = vertices[int(triangles[i * 3 + 1])];
			Vec3f c = vertices[int(triangles[i * 3 + 2])];
			if (Maths::Max(a.x, Maths::Max(b.x, c.x)) < dminx
				|| Maths::Min(a.x, Maths::Min(b.x, c.x)) > dmaxx
				|| Maths::Max(a.y, Maths::Max(b.y, c.y)) < dminy
				|| Maths::Min(a.y, Maths::Min(b.y, c.y)) > dmaxy
				|| Maths::Max(a.z, Maths::Max(b.z, c.z)) < dminz
				|| Maths::Min(a.z, Maths::Min(b.z, c.z)) > dmaxz)
				continue;
			Vec3f edge1 = b - a;
			Vec3f edge2 = c - a;
			Vec3f pvec = PhysCross(delta, edge2);
			float det = PhysDot(edge1, pvec);
			if (Maths::Abs(det) < 0.0000001f) continue;
			float inv = 1.0f / det;
			Vec3f tvec = start - a;
			float u = PhysDot(tvec, pvec) * inv;
			if (u < -0.0001f || u > 1.0001f) continue;
			Vec3f qvec = PhysCross(tvec, edge1);
			float v = PhysDot(delta, qvec) * inv;
			if (v < -0.0001f || u + v > 1.0001f) continue;
			float tt = PhysDot(edge2, qvec) * inv;
			if (tt < -0.0001f || tt > best) continue;
			if (tt < 0.0f) tt = 0.0f;
			Vec3f n = PhysCross(edge1, edge2);
			if (n.Length() < 0.000001f) continue;
			n.Normalize();
			if (PhysDot(n, delta) > 0.0f) n = n * -1.0f;
			best = tt;
			hit_normal = n;
			found = true;
		}
		if (!found) return false;
		hit_t = best;
		return true;
	}
};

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

// Separating-axis helper for a zero-thickness triangle against an AABB.
// Vertices are already relative to the box centre; half extents describe the
// box around that centre.
bool PhysTriangleSeparated(Vec3f axis, Vec3f v0, Vec3f v1, Vec3f v2,
	Vec3f half)
{
	if (PhysDot(axis, axis) < 0.000000000001f) return false;
	float p0 = PhysDot(axis, v0);
	float p1 = PhysDot(axis, v1);
	float p2 = PhysDot(axis, v2);
	float lo = Maths::Min(p0, Maths::Min(p1, p2));
	float hi = Maths::Max(p0, Maths::Max(p1, p2));
	float radius = half.x * Maths::Abs(axis.x)
		+ half.y * Maths::Abs(axis.y)
		+ half.z * Maths::Abs(axis.z);
	return lo > radius || hi < -radius;
}

// Exact 3D SAT test used by terrain volume queries. The three AABB axes, the
// triangle normal and the nine edge × box-axis cross products are complete for
// a triangle and a convex box.
bool PhysTriangleIntersectsBox(Vec3f a, Vec3f b, Vec3f c,
	Vec3f center, Vec3f half)
{
	Vec3f v0 = a - center;
	Vec3f v1 = b - center;
	Vec3f v2 = c - center;
	Vec3f e0 = b - a;
	Vec3f e1 = c - b;
	Vec3f e2 = a - c;
	if (PhysTriangleSeparated(Vec3f(1.0f, 0.0f, 0.0f), v0, v1, v2, half)
		|| PhysTriangleSeparated(Vec3f(0.0f, 1.0f, 0.0f), v0, v1, v2, half)
		|| PhysTriangleSeparated(Vec3f(0.0f, 0.0f, 1.0f), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e0, c - a), v0, v1, v2, half))
		return false;
	Vec3f xAxis(1.0f, 0.0f, 0.0f);
	Vec3f yAxis(0.0f, 1.0f, 0.0f);
	Vec3f zAxis(0.0f, 0.0f, 1.0f);
	if (PhysTriangleSeparated(PhysCross(e0, xAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e0, yAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e0, zAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e1, xAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e1, yAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e1, zAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e2, xAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e2, yAxis), v0, v1, v2, half)
		|| PhysTriangleSeparated(PhysCross(e2, zAxis), v0, v1, v2, half))
		return false;
	return true;
}

bool PhysHullContains(PhysicsHull@ hull, Vec3f point, float epsilon = 0.001f)
{
	for (uint i = 0; i < hull.normals.size(); i++)
	{
		if (PhysDot(hull.normals[i], point) > hull.offsets[i] + epsilon)
			return false;
	}
	return true;
}

// Segment vs convex hull: clip the ray interval against every half-space.
bool RayHull(Vec3f start, Vec3f end, PhysicsHull@ hull, float&out hit_t,
	Vec3f&out normal)
{
	Vec3f delta = end - start;
	float tmin = 0.0f;
	float tmax = 1.0f;
	int hit_plane = -1;

	for (uint i = 0; i < hull.normals.size(); i++)
	{
		float dn = PhysDot(hull.normals[i], delta);
		float dist = PhysDot(hull.normals[i], start) - hull.offsets[i];
		if (dn > -0.00001f && dn < 0.00001f)
		{
			if (dist > 0.0f) return false;
			continue;
		}
		float t = -dist / dn;
		if (dn > 0.0f)
		{
			if (t < tmax) tmax = t;
		}
		else
		{
			if (t > tmin)
			{
				tmin = t;
				hit_plane = int(i);
			}
		}
		if (tmin > tmax) return false;
	}

	if (hit_plane < 0 || tmin < 0.0f || tmin > 1.0f) return false;
	hit_t = tmin;
	normal = hull.normals[hit_plane];
	return true;
}

// AABB-vs-convex-hull SAT. Axes are the box axes, the hull face normals and
// the hull-edge × box-axis cross products. Returns the minimum translation
// normal (from hull toward the box) and depth.
bool PhysicsHullSAT(Vec3f center, Vec3f half_extents, PhysicsHull@ hull,
	Vec3f&out normal, float&out depth)
{
	Vec3f[] axes;
	axes.insertLast(Vec3f(1.0f, 0.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 1.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 0.0f, 1.0f));
	for (uint i = 0; i < hull.normals.size(); i++)
		axes.insertLast(hull.normals[i]);

	Vec3f[] box_axes;
	box_axes.insertLast(Vec3f(1.0f, 0.0f, 0.0f));
	box_axes.insertLast(Vec3f(0.0f, 1.0f, 0.0f));
	box_axes.insertLast(Vec3f(0.0f, 0.0f, 1.0f));

	for (uint e = 0; e < hull.edge_a.size(); e++)
	{
		Vec3f edge = hull.vertices[hull.edge_b[e]] - hull.vertices[hull.edge_a[e]];
		for (uint b = 0; b < box_axes.size(); b++)
		{
			Vec3f axis = PhysCross(edge, box_axes[b]);
			if (PhysDot(axis, axis) > 0.0000001f)
				axes.insertLast(axis);
		}
	}

	float best_depth = 1.0e30f;
	Vec3f best_axis;
	bool found = false;
	for (uint i = 0; i < axes.size(); i++)
	{
		Vec3f axis = axes[i];
		float length = axis.Length();
		if (length < 0.00001f) continue;
		axis /= length;

		float hmin = 1.0e30f;
		float hmax = -1.0e30f;
		for (uint v = 0; v < hull.vertices.size(); v++)
		{
			float p = PhysDot(axis, hull.vertices[v]);
			if (p < hmin) hmin = p;
			if (p > hmax) hmax = p;
		}

		float c = PhysDot(axis, center);
		float r = half_extents.x * Maths::Abs(axis.x)
			+ half_extents.y * Maths::Abs(axis.y)
			+ half_extents.z * Maths::Abs(axis.z);
		float bmin = c - r;
		float bmax = c + r;
		// The overlap length is not the distance needed to separate the shapes.
		// When one projection lies inside the other, the shorter of these two
		// exits is the actual penetration depth. For example, a falling AABB
		// can be fully inside the hull's horizontal projection on the contact
		// tick; treating intersection length as depth would let a thin hull
		// push it sideways instead of resolving the landing.
		float positive_depth = hmax - bmin;
		float negative_depth = bmax - hmin;
		if (positive_depth <= 0.0f || negative_depth <= 0.0f) return false;
		// Ties go to the positive axis, matching the old orientation choice.
		bool positive_side = positive_depth <= negative_depth;
		float overlap = positive_side ? positive_depth : negative_depth;

		if (overlap < best_depth)
		{
			best_depth = overlap;
			if (!positive_side) axis = -axis;
			best_axis = axis;
			found = true;
		}
	}

	if (!found) return false;
	normal = best_axis;
	depth = best_depth;
	return true;
}

class PhysicsHit
{
	bool hit = false;
	float t = 0.0f;       // fraction of the segment, 0..1
	float distance = 0.0f;
	Vec3f point;
	Vec3f normal;
	int box_id = -1;
};

class PhysicsMoveResult
{
	Vec3f position;
	Vec3f velocity;
	bool grounded = false;
	Vec3f ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
};

// Simple dynamic AABB body. PhysicsWorld::Step applies gravity and resolves it
// against static boxes using MoveActor, then does basic body-vs-body pushing.
// It has no rotation and no restitution; it is a foundation, not a full rigid
// body solver.
class PhysicsBody
{
	Vec3f position;
	Vec3f velocity;
	Vec3f half_extents;
	float gravity_scale = 1.0f;
	u16 layer = PHYS_LAYER_ACTOR;
	u16 mask = PHYS_LAYER_WORLD;
	bool dynamic = true;
	bool active = true;
	bool grounded = false;

	AABB GetBounds() const
	{
		return AABB(position - half_extents, position + half_extents);
	}
};

// Exact segment-vs-AABB slab test. Shared by physics queries and gameplay
// code that sweeps a segment against a dynamic target box.
bool RayAABB(Vec3f start, Vec3f end, AABB box, float&out hit_t,
	Vec3f&out normal)
{
	Vec3f delta = end - start;
	float[] s = { start.x, start.y, start.z };
	float[] d = { delta.x, delta.y, delta.z };
	float[] lo = { box.min.x, box.min.y, box.min.z };
	float[] hi = { box.max.x, box.max.y, box.max.z };

	float tmin = 0.0f;
	float tmax = 1.0f;
	int hit_axis = -1;
	float hit_sign = 0.0f;

	for (uint axis = 0; axis < 3; axis++)
	{
		if (d[axis] > -0.00001f && d[axis] < 0.00001f)
		{
			if (s[axis] < lo[axis] || s[axis] > hi[axis])
				return false;
			continue;
		}

		float a = (lo[axis] - s[axis]) / d[axis];
		float b = (hi[axis] - s[axis]) / d[axis];
		if (a > b)
		{
			float swap = a;
			a = b;
			b = swap;
		}
		if (a > tmin)
		{
			tmin = a;
			hit_axis = int(axis);
			hit_sign = d[axis] > 0.0f ? -1.0f : 1.0f;
		}
		if (b < tmax) tmax = b;
		if (tmin > tmax) return false;
	}

	hit_t = tmin;
	normal = Vec3f(0.0f, 0.0f, 0.0f);
	if (hit_axis == 0) normal.x = hit_sign;
	else if (hit_axis == 1) normal.y = hit_sign;
	else if (hit_axis == 2) normal.z = hit_sign;
	return true;
}

class PhysicsWorld
{
	private PhysicsBox@[] boxes;
	private PhysicsHull@[] hulls;
	private PhysicsTerrain@[] terrains;
	private PhysicsBody@[] bodies;
	private int next_id = 1;
	private uint geometry_revision = 0;
	private float[] hull_prefix_max_x;
	private uint hull_prefix_revision = 0;
	private int[] box_grid_start;
	private int[] box_grid_items;
	private int[] box_grid_stamp;
	private int box_grid_generation = 0;
	private int box_grid_nx = 0;
	private int box_grid_ny = 0;
	private int box_grid_nz = 0;
	private Vec3f box_grid_min;
	private Vec3f box_grid_max;
	private float box_grid_inv = 0.25f;
	private bool box_grid_valid = false;
	private uint box_grid_revision = 0;
	private int[] box_candidates;
	Vec3f gravity = Vec3f(0.0f, -25.0f, 0.0f);

	void Clear()
	{
		boxes.resize(0);
		hulls.resize(0);
		terrains.resize(0);
		bodies.resize(0);
		next_id = 1;
		geometry_revision++;
	}

	// Static boxes can also be used as trigger volumes: give them
	// PHYS_LAYER_TRIGGER and query them with QueryAABB/OverlapAABB. They are
	// ignored by actors whose mask only includes PHYS_LAYER_WORLD.
	PhysicsBody@ AddBody(Vec3f position, Vec3f half_extents,
		u16 layer = PHYS_LAYER_ACTOR, u16 mask = PHYS_LAYER_WORLD)
	{
		PhysicsBody@ body = PhysicsBody();
		body.position = position;
		body.half_extents = half_extents;
		body.layer = layer;
		body.mask = mask;
		bodies.insertLast(body);
		return body;
	}

	void RemoveBody(PhysicsBody@ body)
	{
		for (uint i = 0; i < bodies.size(); i++)
		{
			if (bodies[i] is body)
			{
				bodies.removeAt(i);
				return;
			}
		}
	}

	void Step(float dt)
	{
		for (uint i = 0; i < bodies.size(); i++)
		{
			PhysicsBody@ body = bodies[i];
			if (body is null || !body.active || !body.dynamic) continue;

			body.velocity.y += gravity.y * body.gravity_scale * dt;
			PhysicsMoveResult result = MoveActor(body.position, body.velocity,
				body.half_extents, dt, body.mask, body.grounded);
			body.position = result.position;
			body.velocity = result.velocity;
			body.grounded = result.grounded;
		}

		// Basic dynamic-body pushing. Boxes are separated along the smallest
		// overlap axis and share the average velocity on that axis.
		for (uint i = 0; i < bodies.size(); i++)
		{
			PhysicsBody@ a = bodies[i];
			if (a is null || !a.active || !a.dynamic) continue;
			for (uint j = i + 1; j < bodies.size(); j++)
			{
				PhysicsBody@ b = bodies[j];
				if (b is null || !b.active || !b.dynamic) continue;
				if ((a.layer & b.mask) == 0 || (b.layer & a.mask) == 0) continue;

				AABB ba = a.GetBounds();
				AABB bb = b.GetBounds();
				float ox = Maths::Min(ba.max.x, bb.max.x)
					- Maths::Max(ba.min.x, bb.min.x);
				if (ox <= 0.0f) continue;
				float oy = Maths::Min(ba.max.y, bb.max.y)
					- Maths::Max(ba.min.y, bb.min.y);
				if (oy <= 0.0f) continue;
				float oz = Maths::Min(ba.max.z, bb.max.z)
					- Maths::Max(ba.min.z, bb.min.z);
				if (oz <= 0.0f) continue;

				if (ox <= oy && ox <= oz)
				{
					float dir = a.position.x < b.position.x ? -1.0f : 1.0f;
					a.position.x += dir * ox * 0.5f;
					b.position.x -= dir * ox * 0.5f;
					float avg = (a.velocity.x + b.velocity.x) * 0.5f;
					a.velocity.x = avg;
					b.velocity.x = avg;
				}
				else if (oy <= oz)
				{
					float dir = a.position.y < b.position.y ? -1.0f : 1.0f;
					a.position.y += dir * oy * 0.5f;
					b.position.y -= dir * oy * 0.5f;
					float avg = (a.velocity.y + b.velocity.y) * 0.5f;
					a.velocity.y = avg;
					b.velocity.y = avg;
				}
				else
				{
					float dir = a.position.z < b.position.z ? -1.0f : 1.0f;
					a.position.z += dir * oz * 0.5f;
					b.position.z -= dir * oz * 0.5f;
					float avg = (a.velocity.z + b.velocity.z) * 0.5f;
					a.velocity.z = avg;
					b.velocity.z = avg;
				}
			}
		}
	}

	// Adds a static box and returns its stable id. Layer is a bit flag; a
	// query matches a box when (box.layer & query_mask) != 0.
	int AddBox(AABB box, u16 layer = PHYS_LAYER_WORLD)
	{
		PhysicsBox@ entry = PhysicsBox(box, layer, next_id);
		next_id++;
		boxes.insertLast(entry);
		SortBoxes();
		geometry_revision++;
		return entry.id;
	}

	bool RemoveBox(int id)
	{
		for (uint i = 0; i < boxes.size(); i++)
		{
			if (boxes[i].id == id)
			{
				boxes.removeAt(i);
				geometry_revision++;
				return true;
			}
		}
		return false;
	}

	uint BoxCount() const { return boxes.size(); }
	uint HullCount() const { return hulls.size(); }
	uint TerrainCount() const { return terrains.size(); }
	uint BodyCount() const { return bodies.size(); }
	uint Revision() const { return geometry_revision; }
	PhysicsBox@ GetBox(uint index) const
	{
		if (index >= boxes.size()) return null;
		return @boxes[index];
	}
	PhysicsHull@ GetHull(uint index) const
	{
		if (index >= hulls.size()) return null;
		return @hulls[index];
	}
	PhysicsTerrain@ GetTerrain(uint index) const
	{
		if (index >= terrains.size()) return null;
		return @terrains[index];
	}
	PhysicsBody@ GetBody(uint index) const
	{
		if (index >= bodies.size()) return null;
		return @bodies[index];
	}

	// Adds a convex brush hull. Vertices and planes are copied; the caller's
	// temporary arrays can be released immediately.
	int AddHull(Vec3f[]@ vertices, Vec3f[]@ normals, float[]@ offsets,
		u16 layer = PHYS_LAYER_WORLD)
	{
		PhysicsHull@ entry = PhysicsHull();
		entry.Build(vertices, normals, offsets, layer, next_id);
		next_id++;
		hulls.insertLast(entry);
		SortHulls();
		geometry_revision++;
		return entry.id;
	}

	// Adds a static indexed terrain surface. The arrays are copied into the
	// collider and bucketed in XZ cells for constant-time column sampling.
	int AddTerrain(Vec3f[]@ vertices, uint16[]@ indices,
		u16 layer = PHYS_LAYER_WORLD)
	{
		if (vertices.size() == 0 || indices.size() < 3) return 0;
		PhysicsTerrain@ entry = PhysicsTerrain();
		if (!entry.Build(vertices, indices, layer, next_id)) return 0;
		next_id++;
		terrains.insertLast(entry);
		geometry_revision++;
		return entry.id;
	}

	// Sweep-and-prune on the X axis. Boxes stay sorted by min.x so queries can
	// stop as soon as a box starts to the right of the query. Build a fresh
	// array: KAG's script VM makes a local handle alias an array slot, so
	// in-place shifts/swaps of handle arrays duplicate entries and drop boxes.
	private void SortBoxes()
	{
		PhysicsBox@[] sorted;
		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ item = boxes[i];
			uint pos = sorted.size();
			while (pos > 0 && sorted[pos - 1].box.min.x > item.box.min.x)
				pos--;
			sorted.insertAt(pos, item);
		}
		boxes = sorted;
	}

	private void SortHulls()
	{
		PhysicsHull@[] sorted;
		for (uint i = 0; i < hulls.size(); i++)
		{
			PhysicsHull@ item = hulls[i];
			uint pos = sorted.size();
			while (pos > 0 && sorted[pos - 1].bounds.min.x > item.bounds.min.x)
				pos--;
			sorted.insertAt(pos, item);
		}
		hulls = sorted;
	}

	private bool LayerMatches(const PhysicsBox@ entry, u16 mask) const
	{
		return (entry.layer & mask) != 0;
	}

	private bool LayerMatchesHull(const PhysicsHull@ entry, u16 mask) const
	{
		return (entry.layer & mask) != 0;
	}

	private bool LayerMatchesTerrain(const PhysicsTerrain@ entry, u16 mask) const
	{
		return (entry.layer & mask) != 0;
	}

	private bool BoundsOverlap(AABB a, AABB b) const
	{
		return a.min.x <= b.max.x && a.max.x >= b.min.x
			&& a.min.y <= b.max.y && a.max.y >= b.min.y
			&& a.min.z <= b.max.z && a.max.z >= b.min.z;
	}

	// Hulls stay sorted by min.x, but a long hull can start far to the left and
	// still reach the query. Prefix maxima skip the leading hulls that cannot
	// reach its left edge while retaining the original sorted iteration order.
	private void EnsureHullPrefix()
	{
		if (hull_prefix_revision == geometry_revision
			&& hull_prefix_max_x.size() == hulls.size())
			return;
		hull_prefix_max_x.resize(hulls.size());
		float running = -1.0e30f;
		for (uint i = 0; i < hulls.size(); i++)
		{
			if (hulls[i].bounds.max.x > running)
				running = hulls[i].bounds.max.x;
			hull_prefix_max_x[i] = running;
		}
		hull_prefix_revision = geometry_revision;
	}

	private int FirstHullReaching(float min_x)
	{
		EnsureHullPrefix();
		uint lo = 0;
		uint hi = hull_prefix_max_x.size();
		while (lo < hi)
		{
			uint mid = lo + (hi - lo) / 2;
			if (hull_prefix_max_x[mid] < min_x)
				lo = mid + 1;
			else
				hi = mid;
		}
		return int(lo);
	}

	// A compact uniform grid over the static boxes. Cell lists are built in
	// sorted-box order; query candidates are then de-duplicated and sorted so
	// callers see exactly the same collider order as the original loops.
	private void EnsureBoxGrid()
	{
		if (box_grid_valid && box_grid_revision == geometry_revision)
			return;
		box_grid_valid = true;
		box_grid_revision = geometry_revision;
		box_grid_start.resize(0);
		box_grid_items.resize(0);
		box_candidates.resize(0);
		box_grid_nx = 0;
		box_grid_ny = 0;
		box_grid_nz = 0;
		if (boxes.size() == 0)
		{
			box_grid_stamp.resize(0);
			box_grid_generation = 0;
			return;
		}

		Vec3f lo = boxes[0].box.min;
		Vec3f hi = boxes[0].box.max;
		for (uint i = 1; i < boxes.size(); i++)
		{
			lo.x = Maths::Min(lo.x, boxes[i].box.min.x);
			lo.y = Maths::Min(lo.y, boxes[i].box.min.y);
			lo.z = Maths::Min(lo.z, boxes[i].box.min.z);
			hi.x = Maths::Max(hi.x, boxes[i].box.max.x);
			hi.y = Maths::Max(hi.y, boxes[i].box.max.y);
			hi.z = Maths::Max(hi.z, boxes[i].box.max.z);
		}
		box_grid_min = lo;
		box_grid_max = hi;
		Vec3f ext = hi - lo;
		float inv = 0.25f;
		float max_ext = Maths::Max(ext.x, Maths::Max(ext.y, ext.z));
		if (max_ext * inv > 512.0f) inv = 512.0f / max_ext;
		int nx = 1, ny = 1, nz = 1;
		while (true)
		{
			nx = int(ext.x * inv) + 1;
			ny = int(ext.y * inv) + 1;
			nz = int(ext.z * inv) + 1;
			if (float(nx) * float(ny) * float(nz) <= 131072.0f)
				break;
			inv *= 1.25f;
		}
		box_grid_inv = inv;
		box_grid_nx = nx;
		box_grid_ny = ny;
		box_grid_nz = nz;
		int cells = nx * ny * nz;
		int[] counts;
		counts.resize(cells);
		for (int c = 0; c < cells; c++) counts[c] = 0;

		for (uint bi = 0; bi < boxes.size(); bi++)
		{
			AABB b = boxes[bi].box;
			int x0 = int((b.min.x - lo.x) * inv);
			int x1 = int((b.max.x - lo.x) * inv);
			int y0 = int((b.min.y - lo.y) * inv);
			int y1 = int((b.max.y - lo.y) * inv);
			int z0 = int((b.min.z - lo.z) * inv);
			int z1 = int((b.max.z - lo.z) * inv);
			if (x0 < 0) x0 = 0;
			if (y0 < 0) y0 = 0;
			if (z0 < 0) z0 = 0;
			if (x1 >= nx) x1 = nx - 1;
			if (y1 >= ny) y1 = ny - 1;
			if (z1 >= nz) z1 = nz - 1;
			for (int z = z0; z <= z1; z++)
				for (int y = y0; y <= y1; y++)
					for (int x = x0; x <= x1; x++)
						counts[(z * ny + y) * nx + x]++;
		}

		box_grid_start.resize(cells + 1);
		box_grid_start[0] = 0;
		for (int c = 0; c < cells; c++)
			box_grid_start[c + 1] = box_grid_start[c] + counts[c];
		box_grid_items.resize(box_grid_start[cells]);
		int[] cursor;
		cursor.resize(cells);
		for (int c = 0; c < cells; c++) cursor[c] = box_grid_start[c];
		for (uint bi = 0; bi < boxes.size(); bi++)
		{
			AABB b = boxes[bi].box;
			int x0 = int((b.min.x - lo.x) * inv);
			int x1 = int((b.max.x - lo.x) * inv);
			int y0 = int((b.min.y - lo.y) * inv);
			int y1 = int((b.max.y - lo.y) * inv);
			int z0 = int((b.min.z - lo.z) * inv);
			int z1 = int((b.max.z - lo.z) * inv);
			if (x0 < 0) x0 = 0;
			if (y0 < 0) y0 = 0;
			if (z0 < 0) z0 = 0;
			if (x1 >= nx) x1 = nx - 1;
			if (y1 >= ny) y1 = ny - 1;
			if (z1 >= nz) z1 = nz - 1;
			for (int z = z0; z <= z1; z++)
				for (int y = y0; y <= y1; y++)
					for (int x = x0; x <= x1; x++)
					{
						int c = (z * ny + y) * nx + x;
						box_grid_items[cursor[c]] = int(bi);
						cursor[c]++;
					}
		}
		box_grid_stamp.resize(boxes.size());
		for (uint i = 0; i < boxes.size(); i++) box_grid_stamp[i] = 0;
		box_grid_generation = 0;
	}

	private void SortBoxCandidates()
	{
		int n = int(box_candidates.size());
		for (int gap = n / 2; gap > 0; gap /= 2)
		{
			for (int i = gap; i < n; i++)
			{
				int value = box_candidates[i];
				int j = i;
				while (j >= gap && box_candidates[j - gap] > value)
				{
					box_candidates[j] = box_candidates[j - gap];
					j -= gap;
				}
				box_candidates[j] = value;
			}
		}
	}

	// Fills box_candidates with the boxes whose cells meet query, filtered by
	// layer and sorted by their original index. The caller still performs the
	// exact pre-existing overlap tests.
	private void GatherBoxes(AABB query, u16 layer_mask)
	{
		box_candidates.resize(0);
		EnsureBoxGrid();
		if (box_grid_nx <= 0) return;
		if (query.max.x < box_grid_min.x || query.min.x > box_grid_max.x
			|| query.max.y < box_grid_min.y || query.min.y > box_grid_max.y
			|| query.max.z < box_grid_min.z || query.min.z > box_grid_max.z)
			return;
		float qminx = Maths::Max(query.min.x, box_grid_min.x);
		float qminy = Maths::Max(query.min.y, box_grid_min.y);
		float qminz = Maths::Max(query.min.z, box_grid_min.z);
		float qmaxx = Maths::Min(query.max.x, box_grid_max.x);
		float qmaxy = Maths::Min(query.max.y, box_grid_max.y);
		float qmaxz = Maths::Min(query.max.z, box_grid_max.z);
		int x0 = int((qminx - box_grid_min.x) * box_grid_inv);
		int x1 = int((qmaxx - box_grid_min.x) * box_grid_inv);
		int y0 = int((qminy - box_grid_min.y) * box_grid_inv);
		int y1 = int((qmaxy - box_grid_min.y) * box_grid_inv);
		int z0 = int((qminz - box_grid_min.z) * box_grid_inv);
		int z1 = int((qmaxz - box_grid_min.z) * box_grid_inv);
		if (x0 < 0) x0 = 0;
		if (y0 < 0) y0 = 0;
		if (z0 < 0) z0 = 0;
		if (x1 >= box_grid_nx) x1 = box_grid_nx - 1;
		if (y1 >= box_grid_ny) y1 = box_grid_ny - 1;
		if (z1 >= box_grid_nz) z1 = box_grid_nz - 1;
		box_grid_generation++;
		if (box_grid_generation >= 1000000000)
		{
			for (uint i = 0; i < box_grid_stamp.size(); i++)
				box_grid_stamp[i] = 0;
			box_grid_generation = 1;
		}
		int generation = box_grid_generation;
		for (int z = z0; z <= z1; z++)
		{
			for (int y = y0; y <= y1; y++)
			{
				for (int x = x0; x <= x1; x++)
				{
					int c = (z * box_grid_ny + y) * box_grid_nx + x;
					for (int p = box_grid_start[c];
						p < box_grid_start[c + 1]; p++)
					{
						int bi = box_grid_items[p];
						if (box_grid_stamp[bi] == generation) continue;
						box_grid_stamp[bi] = generation;
						if (!LayerMatches(boxes[bi], layer_mask)) continue;
						box_candidates.insertLast(bi);
					}
				}
			}
		}
		SortBoxCandidates();
	}

	// Terrain is a thin surface. Test the actual triangles so reaching into a
	// tunnel below a displacement does not look like overlapping solid ground.
	private bool TerrainOverlapsAABB(const PhysicsTerrain@ entry, AABB query,
		float eps) const
	{
		return entry.IntersectsAABB(query, eps);
	}

	// Cheap point test for hitscan/projectile collision against the same world
	// the character controller uses.
	bool PointBlocked(Vec3f point, u16 layer_mask = PHYS_LAYER_ALL)
	{
		if (point.y <= 0.0f && (layer_mask & PHYS_LAYER_WORLD) != 0)
			return true;

		GatherBoxes(AABB(point, point), layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (!LayerMatches(entry, layer_mask)) continue;
			if (entry.box.min.x > point.x) break;
			AABB box = entry.box;
			if (point.x >= box.min.x && point.x <= box.max.x
				&& point.y >= box.min.y && point.y <= box.max.y
				&& point.z >= box.min.z && point.z <= box.max.z)
				return true;
		}
		int hull_first = FirstHullReaching(point.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (entry.bounds.min.x > point.x) break;
			if (point.x < entry.bounds.min.x || point.x > entry.bounds.max.x
				|| point.y < entry.bounds.min.y || point.y > entry.bounds.max.y
				|| point.z < entry.bounds.min.z || point.z > entry.bounds.max.z)
				continue;
			if (PhysHullContains(entry, point)) return true;
		}
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			if (entry.OnSurface(point)) return true;
		}
		return false;
	}

	// Returns a hit result (never null). Check result.hit.
	PhysicsHit@ Raycast(Vec3f start, Vec3f end, u16 layer_mask = PHYS_LAYER_ALL)
	{
		PhysicsHit@ best = PhysicsHit();
		Vec3f delta = end - start;
		float length = delta.Length();
		best.distance = length;

		Vec3f qmin(Maths::Min(start.x, end.x), Maths::Min(start.y, end.y),
			Maths::Min(start.z, end.z));
		Vec3f qmax(Maths::Max(start.x, end.x), Maths::Max(start.y, end.y),
			Maths::Max(start.z, end.z));
		AABB query(qmin, qmax);

		GatherBoxes(query, layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > qmax.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			if (!BoundsOverlap(entry.box, query)) continue;

			float t = 0.0f;
			Vec3f normal;
			if (!RayAABB(start, end, entry.box, t, normal)) continue;
			if (best.hit && t >= best.t) continue;

			best.hit = true;
			best.t = t;
			best.distance = length * t;
			best.point = start + delta * t;
			best.normal = normal;
			best.box_id = entry.id;
		}

		int hull_first = FirstHullReaching(qmin.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (entry.bounds.min.x > qmax.x) break;
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (!BoundsOverlap(entry.bounds, query)) continue;

			float t = 0.0f;
			Vec3f normal;
			if (!RayHull(start, end, entry, t, normal)) continue;
			if (best.hit && t >= best.t) continue;

			best.hit = true;
			best.t = t;
			best.distance = length * t;
			best.point = start + delta * t;
			best.normal = normal;
			best.box_id = entry.id;
		}

		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			float t = 0.0f;
			Vec3f normal;
			if (!entry.Raycast(start, end, t, normal)) continue;
			if (best.hit && t >= best.t) continue;
			best.hit = true;
			best.t = t;
			best.distance = length * t;
			best.point = start + delta * t;
			best.normal = normal;
			best.box_id = entry.id;
		}

		// The y <= 0 floor is an implicit world plane even though it has no
		// PhysicsBox. Include it for hitscan/projectile rays.
		if ((layer_mask & PHYS_LAYER_WORLD) != 0)
		{
			if (start.y <= 0.0f)
			{
				if (!best.hit || best.t > 0.0f)
				{
					best.hit = true;
					best.t = 0.0f;
					best.distance = 0.0f;
					best.point = start;
					best.normal = Vec3f(0.0f, 1.0f, 0.0f);
					best.box_id = 0;
				}
			}
			else if (end.y <= 0.0f)
			{
				float t = start.y / (start.y - end.y);
				if (!best.hit || t < best.t)
				{
					best.hit = true;
					best.t = t;
					best.distance = length * t;
					best.point = start + delta * t;
					best.normal = Vec3f(0.0f, 1.0f, 0.0f);
					best.box_id = 0;
				}
			}
		}
		return best;
	}

	// Sweeps an AABB from start to end against static boxes. Implemented as a
	// ray against boxes expanded by half_extents.
	PhysicsHit@ SweepAABB(Vec3f start, Vec3f end, Vec3f half_extents,
		u16 layer_mask = PHYS_LAYER_ALL)
	{
		PhysicsHit@ best = PhysicsHit();
		Vec3f delta = end - start;
		float length = delta.Length();
		best.distance = length;

		Vec3f qmin(Maths::Min(start.x, end.x), Maths::Min(start.y, end.y),
			Maths::Min(start.z, end.z));
		Vec3f qmax(Maths::Max(start.x, end.x), Maths::Max(start.y, end.y),
			Maths::Max(start.z, end.z));
		qmin -= half_extents;
		qmax += half_extents;

		GatherBoxes(AABB(qmin, qmax), layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > qmax.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			AABB expanded(entry.box.min - half_extents,
				entry.box.max + half_extents);
			if (!BoundsOverlap(expanded, AABB(qmin, qmax))) continue;

			float t = 0.0f;
			Vec3f normal;
			if (!RayAABB(start, end, expanded, t, normal)) continue;
			if (best.hit && t >= best.t) continue;

			best.hit = true;
			best.t = t;
			best.distance = length * t;
			best.point = start + delta * t;
			best.normal = normal;
			best.box_id = entry.id;
		}
		return best;
	}

	// All boxes overlapping a query volume, using the broadphase first.
	int[]@ QueryAABB(AABB bounds, u16 layer_mask = PHYS_LAYER_ALL)
	{
		int[] results;
		GatherBoxes(bounds, layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > bounds.max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			if (BoundsOverlap(entry.box, bounds))
				results.insertLast(entry.id);
		}
		int hull_first = FirstHullReaching(bounds.min.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (entry.bounds.min.x > bounds.max.x) break;
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (BoundsOverlap(entry.bounds, bounds))
				results.insertLast(entry.id);
		}
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			if (TerrainOverlapsAABB(entry, bounds, 0.0005f))
				results.insertLast(entry.id);
		}
		return results;
	}

	bool OverlapAABB(AABB bounds, int&out box_id,
		u16 layer_mask = PHYS_LAYER_ALL)
	{
		GatherBoxes(bounds, layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > bounds.max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			if (BoundsOverlap(entry.box, bounds))
			{
				box_id = entry.id;
				return true;
			}
		}
		Vec3f center = (bounds.min + bounds.max) * 0.5f;
		Vec3f half = (bounds.max - bounds.min) * 0.5f;
		int hull_first = FirstHullReaching(bounds.min.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (entry.bounds.min.x > bounds.max.x) break;
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (!BoundsOverlap(entry.bounds, bounds)) continue;
			Vec3f normal;
			float depth;
			if (PhysicsHullSAT(center, half, entry, normal, depth))
			{
				box_id = entry.id;
				return true;
			}
		}
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			if (TerrainOverlapsAABB(entry, bounds, 0.0005f))
			{
				box_id = entry.id;
				return true;
			}
		}
		box_id = -1;
		return false;
	}

	// True when an AABB volume touches any static collider. Used by character
	// step-up and by game code that needs to probe a placement.
	bool OverlapsWorld(Vec3f position, Vec3f half_extents,
		u16 layer_mask = PHYS_LAYER_ALL)
	{
		if (position.y - half_extents.y < 0.0f
			&& (layer_mask & PHYS_LAYER_WORLD) != 0)
			return true;

		AABB query(position - half_extents, position + half_extents);
		GatherBoxes(query, layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > query.max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			// Touching a wall or standing on a floor is contact, not overlap.
			// A strict overlap threshold keeps the raised step probe valid while
			// the actor is hugging an AABB wall.
			const float overlap_eps = 0.001f;
			float ox = Maths::Min(entry.box.max.x, query.max.x)
				- Maths::Max(entry.box.min.x, query.min.x);
			if (ox <= overlap_eps) continue;
			float oy = Maths::Min(entry.box.max.y, query.max.y)
				- Maths::Max(entry.box.min.y, query.min.y);
			if (oy <= overlap_eps) continue;
			float oz = Maths::Min(entry.box.max.z, query.max.z)
				- Maths::Max(entry.box.min.z, query.min.z);
			if (oz > overlap_eps) return true;
		}
		int hull_first = FirstHullReaching(query.min.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (entry.bounds.min.x > query.max.x) break;
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (!BoundsOverlap(entry.bounds, query)) continue;
			Vec3f normal;
			float depth;
			if (PhysicsHullSAT(position, half_extents, entry, normal, depth)
				&& depth > 0.001f)
				return true;
		}
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			if (entry.IntersectsAABB(query, -0.001f)) return true;
		}
		return false;
	}

	// Integrates velocity and resolves against static boxes in two phases:
	// vertical first, then horizontal. Resolving the axes separately keeps a
	// character standing on one box from being pushed inside a neighbouring
	// box when the two boxes share an edge. was_grounded is the previous
	// tick's contact state; it allows terrain adhesion without snapping an
	// airborne actor onto a surface it has not reached yet.
	PhysicsMoveResult MoveActor(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, u16 layer_mask = PHYS_LAYER_ALL,
		bool was_grounded = false)
	{
		PhysicsMoveResult result;
		result.position = position;
		result.velocity = velocity;
		result.grounded = false;
		result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);

		// ---- vertical ------------------------------------------------------
		float start_y = position.y;
		result.position.y = start_y + velocity.y * dt;

		if (result.position.y - half_extents.y < 0.0f
			&& (layer_mask & PHYS_LAYER_WORLD) != 0)
		{
			result.position.y = half_extents.y;
			if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
			result.grounded = true;
			result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
		}

		Vec3f probe_min = result.position - half_extents;
		Vec3f probe_max = result.position + half_extents;

		GatherBoxes(AABB(Vec3f(probe_min.x, -1000000000.0f, probe_min.z),
			Vec3f(probe_max.x, 1000000000.0f, probe_max.z)), layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > probe_max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			AABB box = entry.box;
			if (box.max.x < probe_min.x) continue;

			Vec3f pmin = result.position - half_extents;
			Vec3f pmax = result.position + half_extents;

			float ox = Maths::Min(pmax.x, box.max.x) - Maths::Max(pmin.x, box.min.x);
			if (ox <= 0.0f) continue;
			float oz = Maths::Min(pmax.z, box.max.z) - Maths::Max(pmin.z, box.min.z);
			if (oz <= 0.0f) continue;

			// Only resolve a vertical contact if the actor crossed the box's
			// top or bottom plane this tick.
			float start_bottom = start_y - half_extents.y;
			float start_top = start_y + half_extents.y;
			float end_bottom = result.position.y - half_extents.y;
			float end_top = result.position.y + half_extents.y;

			if (velocity.y <= 0.0f
				&& start_bottom >= box.max.y - 0.001f
				&& end_bottom <= box.max.y + 0.001f)
			{
				result.position.y = box.max.y + half_extents.y;
				if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
				result.grounded = true;
				result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
			}
			else if (velocity.y > 0.0f
				&& start_top <= box.min.y + 0.001f
				&& end_top >= box.min.y - 0.001f)
			{
				result.position.y = box.min.y - half_extents.y;
				result.velocity.y = 0.0f;
			}
		}

		// ---- horizontal ----------------------------------------------------
		result.position.x += velocity.x * dt;
		result.position.z += velocity.z * dt;

		probe_min = result.position - half_extents;
		probe_max = result.position + half_extents;

		int box_cursor = 0; // next original box index to consider
		// Set when a candidate top turned out to be buried under another
		// collider, so the retry resolves the same box as a side collision.
		int blocked_box_top = -1;
		while (true)
		{
			GatherBoxes(AABB(result.position - half_extents,
				result.position + half_extents), layer_mask);
			int box_index = -1;
			for (uint c = 0; c < box_candidates.size(); c++)
			{
				if (box_candidates[c] >= box_cursor)
				{
					box_index = box_candidates[c];
					break;
				}
			}
			if (box_index < 0) break;
			box_cursor = box_index + 1;
			PhysicsBox@ entry = boxes[box_index];
			if (entry.box.min.x > probe_max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			AABB box = entry.box;
			if (box.max.x < probe_min.x) continue;

			Vec3f pmin = result.position - half_extents;
			Vec3f pmax = result.position + half_extents;

			float oy = Maths::Min(pmax.y, box.max.y) - Maths::Max(pmin.y, box.min.y);
			float ox = Maths::Min(pmax.x, box.max.x) - Maths::Max(pmin.x, box.min.x);
			if (ox <= 0.0f) continue;
			float oz = Maths::Min(pmax.z, box.max.z) - Maths::Max(pmin.z, box.min.z);
			if (oz <= 0.0f) continue;
			// The horizontal move can carry the actor over a top that was not
			// under its starting footprint. Resolve that landing here; doing
			// it on the next tick would classify the small vertical overlap as
			// a side penetration and push the actor by its full overlap.
			if (velocity.y <= 0.0f
				&& start_y - half_extents.y >= box.max.y - 0.001f
				&& pmin.y <= box.max.y + 0.001f
				&& box_index != blocked_box_top)
			{
				if (result.grounded)
				{
					result.position.y = box.max.y + half_extents.y;
					if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
					result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
					continue;
				}
				// A lower box in a stack can have a top at this height even
				// though another solid fills the space above it. Such a top
				// is an internal seam; treat it as a wall, not as ground.
				Vec3f landing = result.position;
				landing.y = box.max.y + half_extents.y;
				if (!OverlapsWorld(landing, half_extents, layer_mask))
				{
					result.position = landing;
					if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
					result.grounded = true;
					result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
					continue;
				}
				blocked_box_top = box_index;
				box_cursor = box_index;
				continue;
			}
			// A body resting exactly on top of a box can produce a tiny
			// floating-point overlap; never treat that as a side collision.
			if (oy <= 0.001f) continue;

			Vec3f box_center = (box.min + box.max) * 0.5f;
			if (ox <= oz)
			{
				if (result.position.x < box_center.x)
				{
					result.position.x -= ox;
					if (result.velocity.x > 0.0f) result.velocity.x = 0.0f;
				}
				else
				{
					result.position.x += ox;
					if (result.velocity.x < 0.0f) result.velocity.x = 0.0f;
				}
			}
			else
			{
				if (result.position.z < box_center.z)
				{
					result.position.z -= oz;
					if (result.velocity.z > 0.0f) result.velocity.z = 0.0f;
				}
				else
				{
					result.position.z += oz;
					if (result.velocity.z < 0.0f) result.velocity.z = 0.0f;
				}
			}
		}

		// ---- convex brush hulls -------------------------------------------
		// Boxes above resolve axis-aligned geometry cheaply. Convex hulls are
		// resolved by minimum translation; iterate so a corner touching two
		// brushes settles instead of oscillating between them.
		Vec3f horizontal_before_hull = Vec3f(result.velocity.x, 0.0f,
			result.velocity.z);
		for (int iter = 0; iter < 4; iter++)
		{
			bool touched = false;
			probe_min = result.position - half_extents;
			probe_max = result.position + half_extents;
			AABB query(probe_min, probe_max);
			int hull_first = FirstHullReaching(probe_min.x);
			for (uint i = uint(hull_first); i < hulls.size(); i++)
			{
				PhysicsHull@ entry = hulls[i];
				if (entry.bounds.min.x > probe_max.x) break;
				if (!LayerMatchesHull(entry, layer_mask)) continue;
				if (!BoundsOverlap(entry.bounds, query)) continue;

				Vec3f normal;
				float depth;
				if (!PhysicsHullSAT(result.position, half_extents, entry,
					normal, depth))
					continue;

				if (normal.y >= PHYS_WALKABLE_SLOPE_COS)
				{
					// Only accept a walkable face if lifting to it does not
					// push the actor into another collider. This rejects the
					// covered top face at a seam between stacked hulls.
					Vec3f lifted(result.position.x,
						result.position.y + (depth + 0.0005f) / normal.y,
						result.position.z);
					if (OverlapsWorld(lifted, half_extents, layer_mask))
						continue;
					// Walkable slope: lift vertically so gravity does not push
					// the character sideways, and kill the gravity-induced
					// tangential velocity while preserving movement input.
					result.position.y = lifted.y;
					result.velocity.x = horizontal_before_hull.x;
					result.velocity.z = horizontal_before_hull.z;
					result.velocity.y = 0.0f;
					result.grounded = true;
					if (normal.y > result.ground_normal.y)
						result.ground_normal = normal;
				}
				else
				{
					float horizontal_sq = normal.x * normal.x
						+ normal.z * normal.z;
					if (normal.y > 0.0f && horizontal_sq > 0.000001f)
					{
						// A steep face is a wall, not a lift. Push the actor
						// out horizontally so following a slope upward cannot
						// make the head pass through it.
						float push = (depth + 0.0005f) / horizontal_sq;
						result.position.x += normal.x * push;
						result.position.z += normal.z * push;
					}
					else
					{
						result.position += normal * (depth + 0.0005f);
					}
					float vn = PhysDot(result.velocity, normal);
					if (vn < 0.0f) result.velocity -= normal * vn;
					if (normal.y > 0.0f && result.velocity.y > 0.0f)
					{
						// Projecting a horizontal walk into a steep face used
						// to turn it into upward velocity. Remove the uphill
						// tangent while keeping any downhill slide component.
						Vec3f uphill(-normal.x * normal.y,
							1.0f - normal.y * normal.y,
							-normal.z * normal.y);
						float uphill_sq = PhysDot(uphill, uphill);
						float vu = PhysDot(result.velocity, uphill);
						if (vu > 0.0f && uphill_sq > 0.000001f)
							result.velocity -= uphill * (vu / uphill_sq);
					}
				}
				touched = true;
				probe_min = result.position - half_extents;
				probe_max = result.position + half_extents;
				query = AABB(probe_min, probe_max);
			}
			if (!touched) break;
		}

		// ---- displaced terrain -------------------------------------------
		// Terrain is a thin surface. A surface overhead can be the roof of a
		// tunnel, so it must never pull the actor upward as if it were solid
		// ground. Only land on or climb surfaces reachable from the starting
		// feet. Crossing a higher surface while rising hits its underside.
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			float ground_y = 0.0f;
			Vec3f normal;
			if (!entry.TopHeight(result.position.x, result.position.z,
				ground_y, normal))
				continue;
			float start_foot_y = start_y - half_extents.y;
			float start_top_y = start_y + half_extents.y;
			float end_top_y = result.position.y + half_extents.y;
			float ground_reach = start_foot_y + PHYS_TERRAIN_MAX_CLIMB
				+ 0.0005f;
			if (ground_y > ground_reach)
			{
				if (end_top_y > ground_y - 0.0005f)
				{
					if (result.velocity.y > 0.0f
						&& start_top_y <= ground_y + 0.0005f)
					{
						// Rising through a roof: stop just below its underside.
						result.position.y = ground_y - half_extents.y - 0.0005f;
						result.velocity.y = 0.0f;
					}
					else
					{
						// A tall ledge or overhang the actor cannot step onto
						// or pass beneath: block the horizontal move. Never
						// resolve this by lifting toward the surface.
						result.position.x = position.x;
						result.position.z = position.z;
						result.velocity.x = 0.0f;
						result.velocity.z = 0.0f;
					}
				}
				continue;
			}
			float foot_y = result.position.y - half_extents.y;
			if (foot_y < ground_y - 0.0005f)
			{
				float penetration = ground_y - foot_y;
				float climbed = ground_y - start_foot_y;
				if (normal.y >= PHYS_WALKABLE_SLOPE_COS
					&& climbed <= PHYS_TERRAIN_MAX_CLIMB)
				{
					result.position.y = ground_y + half_extents.y;
					if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
					result.grounded = true;
					if (normal.y > result.ground_normal.y)
						result.ground_normal = normal;
				}
				else if (normal.y > 0.05f)
				{
					float horizontal_sq = normal.x * normal.x
						+ normal.z * normal.z;
					if (horizontal_sq > 0.000001f)
					{
						float push = (penetration + 0.0005f) / horizontal_sq;
						result.position.x += normal.x * push;
						result.position.z += normal.z * push;
					}
					else
					{
						result.position.y += penetration + 0.0005f;
					}
					float vn = PhysDot(result.velocity, normal);
					if (vn < 0.0f) result.velocity -= normal * vn;
					if (result.velocity.y > 0.0f)
					{
						Vec3f uphill(-normal.x * normal.y,
							1.0f - normal.y * normal.y,
							-normal.z * normal.y);
						float uphill_sq = PhysDot(uphill, uphill);
						float vu = PhysDot(result.velocity, uphill);
						if (vu > 0.0f && uphill_sq > 0.000001f)
							result.velocity -= uphill * (vu / uphill_sq);
					}
				}
				else
				{
					// A near-vertical face too tall to step: undo the
					// horizontal move rather than teleporting up the cliff.
					result.position.x = position.x;
					result.position.z = position.z;
					result.velocity.x = 0.0f;
					result.velocity.z = 0.0f;
				}
			}
			else if (was_grounded && !result.grounded && result.velocity.y <= 0.0f
				&& foot_y - ground_y <= PHYS_TERRAIN_SNAP_DOWN)
			{
				result.position.y = ground_y + half_extents.y;
				result.velocity.y = 0.0f;
				result.grounded = true;
				if (normal.y > result.ground_normal.y)
					result.ground_normal = normal;
			}
		}

		return result;
	}

	// Character mover with optional stair stepping. If horizontal movement is
	// blocked while grounded, try the same move raised by step_height, then
	// drop onto the step and keep the result if it made more progress.
	PhysicsMoveResult MoveCharacter(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, float step_height,
		u16 layer_mask = PHYS_LAYER_ALL, bool was_grounded = false)
	{
		PhysicsMoveResult result = MoveActor(position, velocity, half_extents,
			dt, layer_mask, was_grounded);
		if (step_height <= 0.0f || !result.grounded) return result;

		float requested = Vec3f(velocity.x * dt, 0.0f, velocity.z * dt).Length();
		if (requested < 0.0001f) return result;
		float moved = Vec3f(result.position.x - position.x, 0.0f,
			result.position.z - position.z).Length();
		// Do not require a large speed loss: moving diagonally into a step
		// slides along its face for a while, and must still climb it.
		if (moved >= requested - 0.00001f) return result;

		Vec3f raised = position + Vec3f(0.0f, step_height, 0.0f);
		if (OverlapsWorld(raised, half_extents, layer_mask)) return result;

		PhysicsMoveResult step = MoveActor(raised,
			Vec3f(velocity.x, 0.0f, velocity.z), half_extents, dt, layer_mask);

		// Find the highest surface under the raised footprint. Sampling corners
		// and the centre works for both boxes and convex slope hulls and avoids
		// SAT choosing a horizontal escape axis for a shallow landing.
		float ray_start_y = step.position.y - half_extents.y + 0.02f;
		float ray_end_y = step.position.y - half_extents.y - step_height - 0.05f;
		float landing_y = -1000000.0f;
		// Inset the probes slightly: a corner ray exactly on the face of an
		// adjacent wall counts as a hit at t=0, which would look like a ledge
		// above the step and reject an otherwise valid step-up.
		float probe_x = half_extents.x - 0.02f;
		float probe_z = half_extents.z - 0.02f;
		if (probe_x < 0.0f) probe_x = 0.0f;
		if (probe_z < 0.0f) probe_z = 0.0f;
		Vec3f[] samples = {
			Vec3f(-probe_x, 0.0f, -probe_z),
			Vec3f(probe_x, 0.0f, -probe_z),
			Vec3f(-probe_x, 0.0f, probe_z),
			Vec3f(probe_x, 0.0f, probe_z),
			Vec3f(0.0f, 0.0f, 0.0f)
		};
		for (uint s = 0; s < samples.size(); s++)
		{
			float px = step.position.x + samples[s].x;
			float pz = step.position.z + samples[s].z;
			PhysicsHit@ hit = Raycast(Vec3f(px, ray_start_y, pz),
				Vec3f(px, ray_end_y, pz), layer_mask);
			// Stepping is only for walkable surfaces. Treating a steep face
			// hit by a downward probe as a step would let the raised retry
			// climb slopes that the mover itself is meant to reject.
			if (hit.hit && hit.normal.y >= PHYS_WALKABLE_SLOPE_COS
				&& hit.point.y > landing_y)
				landing_y = hit.point.y;
		}
		if (landing_y < -100000.0f) return result;
		// Allow a level landing: hull support keeps the actor a fraction above
		// the surface, so crossing onto an equal-height box would otherwise be
		// rejected as "not a step" and snag at the seam.
		if (landing_y + half_extents.y < position.y - 0.02f) return result;
		if (landing_y + half_extents.y > raised.y + 0.01f) return result;

		PhysicsMoveResult drop;
		drop.position = Vec3f(step.position.x,
			landing_y + half_extents.y + 0.001f, step.position.z);
		if (OverlapsWorld(drop.position, half_extents, layer_mask)) return result;
		drop.velocity = step.velocity;
		drop.velocity.y = 0.0f;
		drop.grounded = true;

		float step_moved = Vec3f(drop.position.x - position.x, 0.0f,
			drop.position.z - position.z).Length();
		Vec3f requested_dir = Vec3f(velocity.x, 0.0f, velocity.z);
		if (requested_dir.Length() > 0.0001f)
			requested_dir.Normalize();
		Vec3f moved_dir = Vec3f(result.position.x - position.x, 0.0f,
			result.position.z - position.z);
		Vec3f step_dir = Vec3f(drop.position.x - position.x, 0.0f,
			drop.position.z - position.z);
		float moved_along = PhysDot(moved_dir, requested_dir);
		float step_along = PhysDot(step_dir, requested_dir);
		if (step_moved <= moved + 0.0001f
			&& step_along <= moved_along + 0.0001f)
			return result;

		return drop;
	}
};

PhysicsWorld@ g_physics;

PhysicsWorld@ GetPhysics()
{
	if (g_physics is null) @g_physics = PhysicsWorld();
	return g_physics;
}

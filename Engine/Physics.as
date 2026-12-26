
// Fixed-step 3D physics primitives: static AABB colliders, collision layers,
// broadphase queries, ray/sweep tests and a small character mover.
//
// Boxes are bucketed in a compact 3D grid and candidate lists retain insertion
// order. Hulls stay sorted by minimum X and use prefix maxima to skip leading
// non-reachers; terrain queries walk the XZ triangle buckets. The character
// mover resolves a whole tick with swept SAT tests, then slides along the
// earliest contact instead of resolving each axis against unswept positions.

const u16 PHYS_LAYER_WORLD   = 1;
const u16 PHYS_LAYER_ACTOR   = 2;
const u16 PHYS_LAYER_TRIGGER = 4;
const u16 PHYS_LAYER_ALL     = 0xFFFF;

// Slopes whose surface normal is at least this vertical are treated as
// walkable: gravity will not make a character slide down them.
const float PHYS_WALKABLE_SLOPE_DEGREES = 40.0f;
const float PHYS_WALKABLE_SLOPE_COS = 0.76604444f; // cos(40 degrees)
// A grounded actor should follow a downhill surface instead of briefly going
// airborne whenever gravity's free-fall step is shallower than the slope.
// The caller supplies the previous tick's contact state via was_grounded.
// Character movement also uses its step height as the follow distance so
// descending stairs keep the same contact.
const float PHYS_GROUND_SNAP_DOWN = 0.35f;
// Kept for source compatibility with callers that used the terrain-only name.
const float PHYS_TERRAIN_SNAP_DOWN = PHYS_GROUND_SNAP_DOWN;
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
	int[] sweep_stamp;
	int[] sweep_candidates;
	uint sweep_generation = 0;
	bool[] shared_edges;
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
		sweep_stamp.resize(0);
		sweep_candidates.resize(0);
		sweep_generation = 0;
		shared_edges.resize(0);
		uint tri_count = triangles.size() / 3;
		if (vertices.size() == 0 || tri_count == 0) return false;

		// Index shared triangle edges once. Swept AABB tests treat triangle
		// edges and corners as solid, which is correct at a mesh boundary but
		// spuriously catches the box on the internal diagonal between two
		// coplanar triangles. Adjacent faces already provide that contact.
		// A shared crease is not an internal diagonal: both sides of it are
		// real collision geometry and must not be suppressed.
		Vec3f[] face_normals;
		face_normals.resize(tri_count);
		for (uint t = 0; t < tri_count; t++)
		{
			Vec3f a = vertices[triangles[t * 3]];
			Vec3f b = vertices[triangles[t * 3 + 1]];
			Vec3f c = vertices[triangles[t * 3 + 2]];
			Vec3f n = PhysCross(b - a, c - a);
			float length = n.Length();
			if (length > 0.000001f) n /= length;
			face_normals[t] = n;
		}
		int[] vertex_head;
		int[] triangle_next;
		vertex_head.resize(vertices.size());
		triangle_next.resize(triangles.size());
		for (uint i = 0; i < vertex_head.size(); i++) vertex_head[i] = -1;
		for (uint t = 0; t < tri_count; t++)
		{
			for (uint k = 0; k < 3; k++)
			{
				uint vertex = triangles[t * 3 + k];
				triangle_next[t * 3 + k] = vertex_head[vertex];
				vertex_head[vertex] = int(t * 3 + k);
			}
		}
		shared_edges.resize(triangles.size());
		for (uint i = 0; i < shared_edges.size(); i++) shared_edges[i] = false;
		for (uint t = 0; t < tri_count; t++)
		{
			for (uint e = 0; e < 3; e++)
			{
				uint vertex_a = triangles[t * 3 + e];
				uint vertex_b = triangles[t * 3 + (e + 1) % 3];
				int link = vertex_head[vertex_a];
				while (link >= 0)
				{
					int other = link / 3;
					if (uint(other) != t)
					{
						bool shares_edge = false;
						for (uint k = 0; k < 3; k++)
						{
							if (triangles[uint(other) * 3 + k] == vertex_b)
							{
								shares_edge = true;
								break;
							}
						}
						if (shares_edge
							&& Maths::Abs(PhysDot(face_normals[t],
								face_normals[uint(other)])) >= 0.999f)
						{
							shared_edges[t * 3 + e] = true;
							break;
						}
					}
					link = triangle_next[link];
				}
			}
		}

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

	// Collect every triangle whose XZ bucket can meet the swept AABB. The
	// footprint, not just the centre line, matters for a volume sweep.
	void GatherSweepCandidates(Vec3f start, Vec3f delta, Vec3f half_extents)
	{
		sweep_candidates.resize(0);
		uint tri_count = triangles.size() / 3;
		if (tri_count == 0 || cells_x <= 0 || cells_z <= 0) return;
		if (sweep_stamp.size() != tri_count)
		{
			sweep_stamp.resize(tri_count);
			for (uint i = 0; i < tri_count; i++) sweep_stamp[i] = 0;
			sweep_generation = 0;
		}
		sweep_generation++;
		if (sweep_generation == 0)
		{
			for (uint i = 0; i < tri_count; i++) sweep_stamp[i] = 0;
			sweep_generation = 1;
		}
		Vec3f end = start + delta;
		float qminx = Maths::Min(start.x, end.x) - half_extents.x;
		float qminz = Maths::Min(start.z, end.z) - half_extents.z;
		float qmaxx = Maths::Max(start.x, end.x) + half_extents.x;
		float qmaxz = Maths::Max(start.z, end.z) + half_extents.z;
		float qminy = Maths::Min(start.y, end.y) - half_extents.y;
		float qmaxy = Maths::Max(start.y, end.y) + half_extents.y;
		if (qminx > bounds_max.x || qmaxx < bounds_min.x
			|| qminz > bounds_max.z || qmaxz < bounds_min.z)
			return;
		int ix0 = int((qminx - bounds_min.x) * inv_cell);
		int ix1 = int((qmaxx - bounds_min.x) * inv_cell);
		int iz0 = int((qminz - bounds_min.z) * inv_cell);
		int iz1 = int((qmaxz - bounds_min.z) * inv_cell);
		if (ix0 < 0) ix0 = 0;
		if (iz0 < 0) iz0 = 0;
		if (ix1 >= cells_x) ix1 = cells_x - 1;
		if (iz1 >= cells_z) iz1 = cells_z - 1;
		uint generation = sweep_generation;
		for (int iz = iz0; iz <= iz1; iz++)
		{
			for (int ix = ix0; ix <= ix1; ix++)
			{
				int cell = iz * cells_x + ix;
				for (int p = cell_start[cell]; p < cell_start[cell + 1]; p++)
				{
					int triangle = cell_triangles[p];
					if (sweep_stamp[triangle] == generation) continue;
					sweep_stamp[triangle] = generation;
					Vec3f ta = vertices[triangles[triangle * 3 + 0]];
					Vec3f tb = vertices[triangles[triangle * 3 + 1]];
					Vec3f tc = vertices[triangles[triangle * 3 + 2]];
					if (Maths::Max(ta.y, Maths::Max(tb.y, tc.y)) < qminy
						|| Maths::Min(ta.y, Maths::Min(tb.y, tc.y)) > qmaxy)
						continue;
					sweep_candidates.insertLast(triangle);
				}
			}
		}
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

// Simple dynamic AABB body. PhysicsWorld::Step applies air/sliding drag and gravity
// and resolves it against static boxes using MoveActor, then does basic
// body-vs-body pushing. It has no rotation and no restitution; it is a
// foundation, not a full rigid body solver.
class PhysicsBody
{
	Vec3f position;
	Vec3f velocity;
	Vec3f half_extents;
	float gravity_scale = 1.0f;
	float air_drag = 0.0f; // per-second velocity decay while airborne
	float sliding_drag = 0.0f; // per-second velocity decay while grounded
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

// A quaternion-oriented box solved against the static world. Unlike the
// AABB PhysicsBody above, its orientation is part of the state: gravity can
// create torque through off-centre contacts, and angular momentum carries
// through collisions. PhysicsWorld::Step advances these bodies alongside the
// existing AABB bodies.
class PhysicsRigidBody
{
	Vec3f position;
	Quaternion orientation;
	Vec3f velocity;
	Vec3f angular_velocity;
	Vec3f half_extents;
	float mass = 1.0f;
	float inv_mass = 1.0f;
	Vec3f inv_inertia_local = Vec3f(8.0f, 8.0f, 8.0f);
	float restitution = 0.12f;
	float friction = 0.65f;
	float linear_drag = 0.05f;
	float angular_drag = 0.15f;
	float gravity_scale = 1.0f;
	u16 layer = PHYS_LAYER_ACTOR;
	u16 mask = PHYS_LAYER_WORLD;
	bool dynamic = true;
	bool active = true;
	bool grounded = false;

	void SetMass(float new_mass)
	{
		mass = Maths::Max(0.01f, new_mass);
		inv_mass = 1.0f / mass;
		// Solid box: I_x = m/3 * (hy^2 + hz^2), likewise for y and z.
		float ix = mass / 3.0f
			* (half_extents.y * half_extents.y
				+ half_extents.z * half_extents.z);
		float iy = mass / 3.0f
			* (half_extents.x * half_extents.x
				+ half_extents.z * half_extents.z);
		float iz = mass / 3.0f
			* (half_extents.x * half_extents.x
				+ half_extents.y * half_extents.y);
		inv_inertia_local = Vec3f(
			ix > 0.000001f ? 1.0f / ix : 0.0f,
			iy > 0.000001f ? 1.0f / iy : 0.0f,
			iz > 0.000001f ? 1.0f / iz : 0.0f);
	}
};

class PhysicsRigidContact
{
	Vec3f point;
	Vec3f normal;
	float depth = 0.0f;
};

// One persistent (for a substep) point constraint for the sequential-impulse
// solver. body_b is null for contacts against the static world.
class PhysicsRigidConstraint
{
	PhysicsRigidBody@ body_a;
	PhysicsRigidBody@ body_b;
	// A dynamic AABB has no rotation, but otherwise participates in the same
	// sequential-impulse solve as a rigid body. box_b_fixed marks the case
	// where static geometry beneath it makes it an immovable support.
	PhysicsBody@ box_b;
	bool box_b_fixed = false;
	Vec3f point;
	Vec3f normal;
	Vec3f tangent_1;
	Vec3f tangent_2;
	Vec3f offset_a;
	Vec3f offset_b;
	float depth = 0.0f;
	float normal_mass = 0.0f;
	float tangent_mass_1 = 0.0f;
	float tangent_mass_2 = 0.0f;
	float normal_impulse = 0.0f;
	float tangent_impulse_1 = 0.0f;
	float tangent_impulse_2 = 0.0f;
	float target_normal_velocity = 0.0f;
	float friction = 0.0f;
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

// Segment against the AABB expanded by the mover's extents. This is kept
// separate from RayAABB so a box resting exactly on a plane still reports the
// contact (the ray version only records the axis that *increased* tmin).
bool PhysicsSweepBox(Vec3f start, Vec3f delta, Vec3f half_extents, AABB box,
	float&out hit_t, Vec3f&out hit_normal, bool&out from_overlap)
{
	Vec3f lo = box.min - half_extents;
	Vec3f hi = box.max + half_extents;
	float latest_entry = -1000000000.0f;
	float t_exit = 1.0f;
	Vec3f entry_normal;
	bool found = false;
	float overlap_depth = 1000000000.0f;
	Vec3f overlap_normal;
	from_overlap = false;

	// Test Y first. When a descending box reaches a top edge and a side at
	// the same instant, the top is the support contact, matching the old
	// vertical-first mover instead of making the edge behave like a wall.
	for (uint ai = 0; ai < 3; ai++)
	{
		uint axis = ai == 0 ? 1 : (ai == 1 ? 0 : 2);
		float p = axis == 0 ? start.x : (axis == 1 ? start.y : start.z);
		float d = axis == 0 ? delta.x : (axis == 1 ? delta.y : delta.z);
		float lower = axis == 0 ? lo.x : (axis == 1 ? lo.y : lo.z);
		float upper = axis == 0 ? hi.x : (axis == 1 ? hi.y : hi.z);
		Vec3f axis_normal;
		if (axis == 0) axis_normal = Vec3f(1.0f, 0.0f, 0.0f);
		else if (axis == 1) axis_normal = Vec3f(0.0f, 1.0f, 0.0f);
		else axis_normal = Vec3f(0.0f, 0.0f, 1.0f);

		if (d > -0.0000001f && d < 0.0000001f)
		{
			if (p < lower - 0.000001f || p > upper + 0.000001f)
				return false;
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness < 0.0f || farness < 0.0f) return false;
			float pen = closeness < farness ? closeness : farness;
			Vec3f candidate_normal = closeness <= farness
				? -axis_normal : axis_normal;
			if (pen < overlap_depth)
			{
				overlap_depth = pen;
				overlap_normal = candidate_normal;
			}
			continue;
		}
		float t1 = (lower - p) / d;
		float t2 = (upper - p) / d;
		Vec3f n1 = -axis_normal;
		Vec3f n2 = axis_normal;
		if (t1 > t2)
		{
			float swap_t = t1;
			t1 = t2;
			t2 = swap_t;
			Vec3f swap_n = n1;
			n1 = n2;
			n2 = swap_n;
		}
		if (t1 <= 0.0f)
		{
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness >= 0.0f && farness >= 0.0f)
			{
				float pen = closeness < farness ? closeness : farness;
				Vec3f candidate_normal = closeness <= farness
					? -axis_normal : axis_normal;
				if (pen < overlap_depth)
				{
					overlap_depth = pen;
					overlap_normal = candidate_normal;
				}
			}
		}
		if (t1 > latest_entry + 0.000001f
			|| (Maths::Abs(t1 - latest_entry) <= 0.000001f
				&& Maths::Abs(n1.y) > Maths::Abs(entry_normal.y)))
		{
			latest_entry = t1;
			entry_normal = n1;
			found = true;
		}
		if (t2 < t_exit) t_exit = t2;
		if (latest_entry > t_exit + 0.000001f) return false;
	}
	if (!found || latest_entry > 1.0f || t_exit <= 0.0000001f) return false;
	if (latest_entry <= 0.0f && overlap_depth < 1000000000.0f)
	{
		hit_t = 0.0f;
		hit_normal = overlap_normal;
		from_overlap = true;
	}
	else
	{
		hit_t = latest_entry;
		hit_normal = entry_normal;
	}
	return true;
}

// Swept AABB against a convex hull. The SAT axes are the same ones used by
// PhysicsHullSAT, but each axis contributes the interval of time during which
// its projections overlap. The intersection of those intervals gives the
// first contact time and its separating normal.
bool PhysicsSweepHull(Vec3f start, Vec3f delta, Vec3f half_extents,
	PhysicsHull@ hull, float&out hit_t, Vec3f&out hit_normal,
	bool&out from_overlap)
{
	Vec3f[] axes;
	for (uint i = 0; i < hull.normals.size(); i++)
		axes.insertLast(hull.normals[i]);
	axes.insertLast(Vec3f(1.0f, 0.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 1.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 0.0f, 1.0f));
	for (uint e = 0; e < hull.edge_a.size(); e++)
	{
		Vec3f edge = hull.vertices[hull.edge_b[e]]
			- hull.vertices[hull.edge_a[e]];
		axes.insertLast(PhysCross(edge, Vec3f(1.0f, 0.0f, 0.0f)));
		axes.insertLast(PhysCross(edge, Vec3f(0.0f, 1.0f, 0.0f)));
		axes.insertLast(PhysCross(edge, Vec3f(0.0f, 0.0f, 1.0f)));
	}

	float latest_entry = -1000000000.0f;
	float t_exit = 1.0f;
	Vec3f entry_normal;
	bool found = false;
	float overlap_depth = 1000000000.0f;
	Vec3f overlap_normal;
	from_overlap = false;
	for (uint i = 0; i < axes.size(); i++)
	{
		Vec3f axis = axes[i];
		float length = axis.Length();
		if (length < 0.00001f) continue;
		axis /= length;
		float hmin = 1000000000.0f;
		float hmax = -1000000000.0f;
		for (uint v = 0; v < hull.vertices.size(); v++)
		{
			float p = PhysDot(axis, hull.vertices[v]);
			if (p < hmin) hmin = p;
			if (p > hmax) hmax = p;
		}
		float extent = half_extents.x * Maths::Abs(axis.x)
			+ half_extents.y * Maths::Abs(axis.y)
			+ half_extents.z * Maths::Abs(axis.z);
		float lower = hmin - extent;
		float upper = hmax + extent;
		float p = PhysDot(axis, start);
		float d = PhysDot(axis, delta);
		if (d > -0.0000001f && d < 0.0000001f)
		{
			if (p < lower - 0.000001f || p > upper + 0.000001f)
				return false;
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness < 0.0f || farness < 0.0f) return false;
			float pen = closeness < farness ? closeness : farness;
			Vec3f candidate_normal = closeness <= farness
				? -axis : axis;
			if (pen < overlap_depth)
			{
				overlap_depth = pen;
				overlap_normal = candidate_normal;
			}
			continue;
		}
		float t1 = (lower - p) / d;
		float t2 = (upper - p) / d;
		Vec3f n1 = -axis;
		Vec3f n2 = axis;
		if (t1 > t2)
		{
			float swap_t = t1;
			t1 = t2;
			t2 = swap_t;
			Vec3f swap_n = n1;
			n1 = n2;
			n2 = swap_n;
		}
		if (t1 <= 0.0f)
		{
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness >= 0.0f && farness >= 0.0f)
			{
				float pen = closeness < farness ? closeness : farness;
				Vec3f candidate_normal = closeness <= farness ? -axis : axis;
				if (pen < overlap_depth)
				{
					overlap_depth = pen;
					overlap_normal = candidate_normal;
				}
			}
		}
		if (t1 > latest_entry + 0.000001f
			|| (Maths::Abs(t1 - latest_entry) <= 0.000001f
				&& Maths::Abs(n1.y) > Maths::Abs(entry_normal.y)))
		{
			latest_entry = t1;
			entry_normal = n1;
			found = true;
		}
		if (t2 < t_exit) t_exit = t2;
		if (latest_entry > t_exit + 0.000001f) return false;
	}
	if (!found || latest_entry > 1.0f || t_exit <= 0.0000001f) return false;
	if (latest_entry <= 0.0f && overlap_depth < 1000000000.0f)
	{
		hit_t = 0.0f;
		hit_normal = overlap_normal;
		from_overlap = true;
	}
	else
	{
		hit_t = latest_entry;
		hit_normal = entry_normal;
	}
	return true;
}

// Swept AABB against a triangle (the thin terrain primitive). Projection on
// the triangle normal makes this a two-sided slab; the nine edge cross axes
// cover contacts at triangle edges and corners.
bool PhysicsSweepTriangle(Vec3f start, Vec3f delta, Vec3f half_extents,
	Vec3f a, Vec3f b, Vec3f c, float&out hit_t, Vec3f&out hit_normal,
	int&out hit_edge, bool&out from_overlap)
{
	Vec3f[] axes;
	Vec3f ab = b - a;
	Vec3f bc = c - b;
	Vec3f ca = a - c;
	axes.insertLast(PhysCross(ab, c - a));
	// Prefer the face normal over the box's up axis on a corner tie.
	axes.insertLast(Vec3f(1.0f, 0.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 1.0f, 0.0f));
	axes.insertLast(Vec3f(0.0f, 0.0f, 1.0f));
	for (uint e = 0; e < 3; e++)
	{
		Vec3f edge = e == 0 ? ab : (e == 1 ? bc : ca);
		axes.insertLast(PhysCross(edge, Vec3f(1.0f, 0.0f, 0.0f)));
		axes.insertLast(PhysCross(edge, Vec3f(0.0f, 1.0f, 0.0f)));
		axes.insertLast(PhysCross(edge, Vec3f(0.0f, 0.0f, 1.0f)));
	}

	float latest_entry = -1000000000.0f;
	float t_exit = 1.0f;
	Vec3f entry_normal;
	bool found = false;
	float overlap_depth = 1000000000.0f;
	Vec3f overlap_normal;
	int entry_edge = -1;
	int overlap_edge = -1;
	from_overlap = false;
	for (uint i = 0; i < axes.size(); i++)
	{
		Vec3f axis = axes[i];
		float length = axis.Length();
		if (length < 0.00001f) continue;
		axis /= length;
		float p = PhysDot(axis, start);
		float d = PhysDot(axis, delta);
		float ta = PhysDot(axis, a);
		float tb = PhysDot(axis, b);
		float tc = PhysDot(axis, c);
		float hmin = Maths::Min(ta, Maths::Min(tb, tc));
		float hmax = Maths::Max(ta, Maths::Max(tb, tc));
		float extent = half_extents.x * Maths::Abs(axis.x)
			+ half_extents.y * Maths::Abs(axis.y)
			+ half_extents.z * Maths::Abs(axis.z);
		float lower = hmin - extent;
		float upper = hmax + extent;
		int axis_edge = i >= 4 ? int((i - 4) / 3) : -1;
		if (d > -0.0000001f && d < 0.0000001f)
		{
			if (p < lower - 0.000001f || p > upper + 0.000001f)
				return false;
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness < 0.0f || farness < 0.0f) return false;
			float pen = closeness < farness ? closeness : farness;
			Vec3f candidate_normal = closeness <= farness
				? -axis : axis;
			if (pen < overlap_depth)
			{
				overlap_depth = pen;
				overlap_normal = candidate_normal;
				overlap_edge = axis_edge;
			}
			continue;
		}
		float t1 = (lower - p) / d;
		float t2 = (upper - p) / d;
		Vec3f n1 = -axis;
		Vec3f n2 = axis;
		if (t1 > t2)
		{
			float swap_t = t1;
			t1 = t2;
			t2 = swap_t;
			Vec3f swap_n = n1;
			n1 = n2;
			n2 = swap_n;
		}
		if (t1 <= 0.0f)
		{
			float closeness = p - lower;
			float farness = upper - p;
			if (closeness >= 0.0f && farness >= 0.0f)
			{
				float pen = closeness < farness ? closeness : farness;
				Vec3f candidate_normal = closeness <= farness ? -axis : axis;
				if (pen < overlap_depth)
				{
					overlap_depth = pen;
					overlap_normal = candidate_normal;
					overlap_edge = axis_edge;
				}
			}
		}
		if (t1 > latest_entry + 0.000001f
			|| (Maths::Abs(t1 - latest_entry) <= 0.000001f
				&& Maths::Abs(n1.y) > Maths::Abs(entry_normal.y)))
		{
			latest_entry = t1;
			entry_normal = n1;
			entry_edge = axis_edge;
			found = true;
		}
		if (t2 < t_exit) t_exit = t2;
		if (latest_entry > t_exit + 0.000001f) return false;
	}
	if (!found || latest_entry > 1.0f || t_exit <= 0.0000001f) return false;
	if (latest_entry <= 0.0f && overlap_depth < 1000000000.0f)
	{
		hit_t = 0.0f;
		hit_normal = overlap_normal;
		hit_edge = overlap_edge;
		from_overlap = true;
	}
	else
	{
		hit_t = latest_entry;
		hit_normal = entry_normal;
		hit_edge = entry_edge;
	}
	return true;
}

class PhysicsWorld
{
	private PhysicsBox@[] boxes;
	private PhysicsHull@[] hulls;
	private PhysicsTerrain@[] terrains;
	private PhysicsBody@[] bodies;
	private PhysicsRigidBody@[] rigid_bodies;
	// Solved contact impulses from the previous rigid substep. Reapplying
	// matching contacts removes the need to rebuild the weight of a resting
	// stack from zero on every substep.
	private PhysicsRigidConstraint@[] rigid_constraint_cache;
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
	private int[] hull_grid_start;
	private int[] hull_grid_items;
	private int[] hull_grid_stamp;
	private int hull_grid_generation = 0;
	private int hull_grid_nx = 0;
	private int hull_grid_ny = 0;
	private int hull_grid_nz = 0;
	private Vec3f hull_grid_min;
	private Vec3f hull_grid_max;
	private float hull_grid_inv = 0.25f;
	private bool hull_grid_valid = false;
	private uint hull_grid_revision = 0;
	private int[] hull_candidates;
	Vec3f gravity = Vec3f(0.0f, -25.0f, 0.0f);

	void Clear()
	{
		boxes.resize(0);
		hulls.resize(0);
		terrains.resize(0);
		bodies.resize(0);
		rigid_bodies.resize(0);
		rigid_constraint_cache.resize(0);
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

	PhysicsRigidBody@ AddRigidBody(Vec3f position, Vec3f half_extents,
		Quaternion orientation, float mass = 1.0f,
		u16 layer = PHYS_LAYER_ACTOR, u16 mask = PHYS_LAYER_WORLD)
	{
		PhysicsRigidBody@ body = PhysicsRigidBody();
		body.position = position;
		body.orientation = RigidNormalizeQuat(orientation);
		body.half_extents = half_extents;
		body.layer = layer;
		body.mask = mask;
		body.SetMass(mass);
		rigid_bodies.insertLast(body);
		return body;
	}

	uint RigidBodyCount() const
	{
		return rigid_bodies.size();
	}

	PhysicsRigidBody@ GetRigidBody(uint index)
	{
		if (index >= rigid_bodies.size()) return null;
		return rigid_bodies[index];
	}

	void RemoveRigidBody(PhysicsRigidBody@ body)
	{
		for (uint i = 0; i < rigid_bodies.size(); i++)
		{
			if (rigid_bodies[i] is body)
			{
				rigid_bodies.removeAt(i);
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

			float drag = body.grounded ? body.sliding_drag : body.air_drag;
			if (drag > 0.0f)
			{
				float drag_scale = 1.0f / (1.0f + drag * dt);
				body.velocity.x *= drag_scale;
				body.velocity.y *= drag_scale;
				body.velocity.z *= drag_scale;
			}
			body.velocity.y += gravity.y * body.gravity_scale * dt;
			PhysicsMoveResult result = MoveActor(body.position, body.velocity,
				body.half_extents, dt, body.mask, body.grounded);
			body.position = result.position;
			body.velocity = result.velocity;
			body.grounded = result.grounded;
		}

		// Resolve dynamic-body overlap with a stable, world-aware projection.
		// Vertical contacts move the positive-side body upward first, letting
		// a stack keep its base on the floor and propagate corrections upward.
		// Horizontal contacts instead push the slower body out of the way, so
		// velocity transfers symmetrically from all four sides. A few passes
		// settle chains created by one correction.
		for (int pass = 0; pass < 8; pass++)
		{
			bool overlap_found = false;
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

					overlap_found = true;
					if (ox <= oy && ox <= oz)
						ResolveBodyAxis(a, b, 0, ox);
					else if (oy <= oz)
						ResolveBodyAxis(a, b, 1, oy);
					else
						ResolveBodyAxis(a, b, 2, oz);
				}
			}
			if (!overlap_found) break;
		}

		StepRigidBodies(dt);
	}

	private void StepRigidBodies(float dt)
	{
		if (dt <= 0.0f) return;
		// Small substeps keep resting contacts and fast falls accurate. Each
		// substep solves all rigid contacts together so support propagates
		// through a stack before the bodies move.
		const int substeps = 4;
		float h = dt / float(substeps);
		const int iterations = 8;
		for (int s = 0; s < substeps; s++)
		{
			for (uint i = 0; i < rigid_bodies.size(); i++)
			{
				PhysicsRigidBody@ body = rigid_bodies[i];
				if (body is null || !body.active || !body.dynamic) continue;
				body.velocity += gravity * (body.gravity_scale * h);
				body.velocity *= 1.0f / (1.0f + body.linear_drag * h);
				body.angular_velocity *= 1.0f
					/ (1.0f + body.angular_drag * h);
				body.grounded = false;
			}

			PhysicsRigidConstraint@[] constraints =
				RigidCollectConstraints(this);
			// Gauss-Seidel propagates support most quickly when low contacts
			// are solved first; creation order must not decide stack stability.
			int[] order(constraints.size());
			for (uint i = 0; i < order.size(); i++) order[i] = int(i);
			for (uint i = 1; i < order.size(); i++)
			{
				int key = order[i];
				int j = int(i) - 1;
				while (j >= 0
					&& constraints[order[j]].point.y
						> constraints[key].point.y)
				{
					order[j + 1] = order[j];
					j--;
				}
				order[j + 1] = key;
			}
			for (uint i = 0; i < constraints.size(); i++)
				RigidPrepareConstraint(constraints[order[i]], h);
			// Positional projection is only needed when a contact is already
			// deep or a body can move far enough this substep to create one.
			// Resting stacks should not pay for four broadphase contact
			// collections per substep.
			bool needs_separation = false;
			for (uint i = 0; i < constraints.size(); i++)
			{
				if (constraints[i].depth > 0.01f)
				{
					needs_separation = true;
					break;
				}
			}
			if (!needs_separation)
			{
				for (uint i = 0; i < rigid_bodies.size(); i++)
				{
					PhysicsRigidBody@ body = rigid_bodies[i];
					if (body is null || !body.active || !body.dynamic)
						continue;
					float travel = (body.velocity.Length()
						+ body.angular_velocity.Length() * 0.9f) * h;
					if (travel > 0.002f)
					{
						needs_separation = true;
						break;
					}
				}
			}
			for (uint i = 0; i < constraints.size(); i++)
				RigidWarmStartConstraint(constraints[order[i]],
					rigid_constraint_cache);
			for (int iteration = 0; iteration < iterations; iteration++)
			{
				bool changed = false;
				for (uint i = 0; i < constraints.size(); i++)
					if (RigidSolveConstraint(constraints[order[i]]))
						changed = true;
				// Warm-started resting stacks are already close to their
				// solution after a substep or two.
				if (!changed) break;
			}
			rigid_constraint_cache.resize(0);
			for (uint i = 0; i < constraints.size(); i++)
				rigid_constraint_cache.insertLast(constraints[order[i]]);

			for (uint i = 0; i < rigid_bodies.size(); i++)
			{
				PhysicsRigidBody@ body = rigid_bodies[i];
				if (body is null || !body.active || !body.dynamic) continue;
				Vec3f omega = body.angular_velocity;
				float omega_len = omega.Length();
				if (omega_len > 0.000001f)
				{
					Vec3f axis = omega * (1.0f / omega_len);
					Quaternion turn = QuatFromAngleAxis(omega_len * h, axis);
					body.orientation =
						RigidNormalizeQuat(turn.opMul(body.orientation));
				}
				body.position += body.velocity * h;
			}
			if (needs_separation) RigidSeparateDeepPenetrations(this);
			RigidSeparateBodyContacts(this);
		}
	}

	private void ResolveBodyAxis(PhysicsBody@ a, PhysicsBody@ b, int axis,
		float overlap)
	{
		float ax;
		float bx;
		if (axis == 0) { ax = a.position.x; bx = b.position.x; }
		else if (axis == 1) { ax = a.position.y; bx = b.position.y; }
		else { ax = a.position.z; bx = b.position.z; }

		PhysicsBody@ upper = a;
		PhysicsBody@ lower = b;
		if (ax < bx)
		{
			@upper = b;
			@lower = a;
		}

		Vec3f shift;
		if (axis == 0) shift = Vec3f(overlap, 0.0f, 0.0f);
		else if (axis == 1) shift = Vec3f(0.0f, overlap, 0.0f);
		else shift = Vec3f(0.0f, 0.0f, overlap);

		float uv;
		float lv;
		if (axis == 0) { uv = upper.velocity.x; lv = lower.velocity.x; }
		else if (axis == 1) { uv = upper.velocity.y; lv = lower.velocity.y; }
		else { uv = upper.velocity.z; lv = lower.velocity.z; }

		// The body moving faster along this axis carries the momentum; try to
		// move the other one out of its way first. This makes pushing work from
		// either side.
		float upper_speed = Maths::Abs(uv);
		float lower_speed = Maths::Abs(lv);
		// Keep the original positive-side-first rule vertically so stacks stay
		// stable; only horizontal contacts use the velocity comparison.
		bool prefer_lower = axis != 1
			&& upper_speed > lower_speed + 0.0001f;

		bool moved_upper = false;
		bool moved_lower = false;
		if (prefer_lower && !OverlapsWorld(lower.position - shift,
			lower.half_extents, lower.mask))
		{
			lower.position -= shift;
			moved_lower = true;
		}
		else if (!OverlapsWorld(upper.position + shift, upper.half_extents,
			upper.mask))
		{
			upper.position += shift;
			moved_upper = true;
		}
		else if (!OverlapsWorld(lower.position - shift, lower.half_extents,
			lower.mask))
		{
			lower.position -= shift;
			moved_lower = true;
		}
		else
		{
			upper.position += shift * 0.5f;
			lower.position -= shift * 0.5f;
			moved_upper = true;
			moved_lower = true;
		}

		if (uv < lv)
		{
			// Remove only the approaching component. If one body was held by
			// the world, keep it still and absorb the motion in the other.
			float final_upper;
			float final_lower;
			if (moved_upper && !moved_lower)
			{
				final_upper = lv;
				final_lower = lv;
			}
			else if (moved_lower && !moved_upper)
			{
				final_upper = uv;
				final_lower = uv;
			}
			else
			{
				float avg = (uv + lv) * 0.5f;
				final_upper = avg;
				final_lower = avg;
			}
			if (axis == 0)
			{
				upper.velocity.x = final_upper;
				lower.velocity.x = final_lower;
			}
			else if (axis == 1)
			{
				upper.velocity.y = final_upper;
				lower.velocity.y = final_lower;
			}
			else
			{
				upper.velocity.z = final_upper;
				lower.velocity.z = final_lower;
			}
		}

		if (axis == 1)
		{
			if (upper.velocity.y <= lower.velocity.y + 0.0001f)
				upper.grounded = true;
			if (moved_lower)
				lower.grounded = false;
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
			// Larger cells mean fewer cells. The clamped initial inverse scale
			// can still exceed the cell budget when the box layout is wide.
			inv *= 0.8f;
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

	// Convex hulls use the same cached uniform grid as static boxes. Hull
	// queries previously scanned every hull whose x interval reached the
	// query, even when the rigid solver found no hull anywhere near it.
	private void EnsureHullGrid()
	{
		if (hull_grid_valid && hull_grid_revision == geometry_revision)
			return;
		hull_grid_valid = true;
		hull_grid_revision = geometry_revision;
		hull_grid_start.resize(0);
		hull_grid_items.resize(0);
		hull_candidates.resize(0);
		hull_grid_nx = 0;
		hull_grid_ny = 0;
		hull_grid_nz = 0;
		if (hulls.size() == 0)
		{
			hull_grid_stamp.resize(0);
			hull_grid_generation = 0;
			return;
		}

		Vec3f lo = hulls[0].bounds.min;
		Vec3f hi = hulls[0].bounds.max;
		for (uint i = 1; i < hulls.size(); i++)
		{
			lo.x = Maths::Min(lo.x, hulls[i].bounds.min.x);
			lo.y = Maths::Min(lo.y, hulls[i].bounds.min.y);
			lo.z = Maths::Min(lo.z, hulls[i].bounds.min.z);
			hi.x = Maths::Max(hi.x, hulls[i].bounds.max.x);
			hi.y = Maths::Max(hi.y, hulls[i].bounds.max.y);
			hi.z = Maths::Max(hi.z, hulls[i].bounds.max.z);
		}
		hull_grid_min = lo;
		hull_grid_max = hi;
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
			inv *= 0.8f;
		}
		hull_grid_inv = inv;
		hull_grid_nx = nx;
		hull_grid_ny = ny;
		hull_grid_nz = nz;
		int cells = nx * ny * nz;
		int[] counts;
		counts.resize(cells);
		for (int c = 0; c < cells; c++) counts[c] = 0;

		for (uint hi_index = 0; hi_index < hulls.size(); hi_index++)
		{
			AABB b = hulls[hi_index].bounds;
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

		hull_grid_start.resize(cells + 1);
		hull_grid_start[0] = 0;
		for (int c = 0; c < cells; c++)
			hull_grid_start[c + 1] = hull_grid_start[c] + counts[c];
		hull_grid_items.resize(hull_grid_start[cells]);
		int[] cursor;
		cursor.resize(cells);
		for (int c = 0; c < cells; c++) cursor[c] = hull_grid_start[c];
		for (uint hi_index = 0; hi_index < hulls.size(); hi_index++)
		{
			AABB b = hulls[hi_index].bounds;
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
						hull_grid_items[cursor[c]] = int(hi_index);
						cursor[c]++;
					}
		}
		hull_grid_stamp.resize(hulls.size());
		for (uint i = 0; i < hulls.size(); i++) hull_grid_stamp[i] = 0;
		hull_grid_generation = 0;
	}

	private void SortHullCandidates()
	{
		int n = int(hull_candidates.size());
		for (int gap = n / 2; gap > 0; gap /= 2)
		{
			for (int i = gap; i < n; i++)
			{
				int value = hull_candidates[i];
				int j = i;
				while (j >= gap && hull_candidates[j - gap] > value)
				{
					hull_candidates[j] = hull_candidates[j - gap];
					j -= gap;
				}
				hull_candidates[j] = value;
			}
		}
	}

	// Fills hull_candidates with hull indices whose AABB cells meet query,
	// filtered by layer and sorted by original index to preserve query order.
	private void GatherHulls(AABB query, u16 layer_mask)
	{
		hull_candidates.resize(0);
		EnsureHullGrid();
		if (hull_grid_nx <= 0) return;
		if (query.max.x < hull_grid_min.x || query.min.x > hull_grid_max.x
			|| query.max.y < hull_grid_min.y || query.min.y > hull_grid_max.y
			|| query.max.z < hull_grid_min.z || query.min.z > hull_grid_max.z)
			return;
		float qminx = Maths::Max(query.min.x, hull_grid_min.x);
		float qminy = Maths::Max(query.min.y, hull_grid_min.y);
		float qminz = Maths::Max(query.min.z, hull_grid_min.z);
		float qmaxx = Maths::Min(query.max.x, hull_grid_max.x);
		float qmaxy = Maths::Min(query.max.y, hull_grid_max.y);
		float qmaxz = Maths::Min(query.max.z, hull_grid_max.z);
		int x0 = int((qminx - hull_grid_min.x) * hull_grid_inv);
		int x1 = int((qmaxx - hull_grid_min.x) * hull_grid_inv);
		int y0 = int((qminy - hull_grid_min.y) * hull_grid_inv);
		int y1 = int((qmaxy - hull_grid_min.y) * hull_grid_inv);
		int z0 = int((qminz - hull_grid_min.z) * hull_grid_inv);
		int z1 = int((qmaxz - hull_grid_min.z) * hull_grid_inv);
		if (x0 < 0) x0 = 0;
		if (y0 < 0) y0 = 0;
		if (z0 < 0) z0 = 0;
		if (x1 >= hull_grid_nx) x1 = hull_grid_nx - 1;
		if (y1 >= hull_grid_ny) y1 = hull_grid_ny - 1;
		if (z1 >= hull_grid_nz) z1 = hull_grid_nz - 1;
		hull_grid_generation++;
		if (hull_grid_generation >= 1000000000)
		{
			for (uint i = 0; i < hull_grid_stamp.size(); i++)
				hull_grid_stamp[i] = 0;
			hull_grid_generation = 1;
		}
		int generation = hull_grid_generation;
		for (int z = z0; z <= z1; z++)
		{
			for (int y = y0; y <= y1; y++)
			{
				for (int x = x0; x <= x1; x++)
				{
					int c = (z * hull_grid_ny + y) * hull_grid_nx + x;
					for (int p = hull_grid_start[c];
						p < hull_grid_start[c + 1]; p++)
					{
						int hi_index = hull_grid_items[p];
						if (hull_grid_stamp[hi_index] == generation) continue;
						hull_grid_stamp[hi_index] = generation;
						if (!LayerMatchesHull(hulls[hi_index], layer_mask))
							continue;
						hull_candidates.insertLast(hi_index);
					}
				}
			}
		}
		SortHullCandidates();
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

	// Broadphase-only variants used by the rigid solver. Returning box/hull
	// indices avoids a linear scan of every static collider for each rigid
	// body, while keeping the same sorted candidate order as the existing
	// narrowphase queries.
	int[]@ QueryBoxIndices(AABB bounds, u16 layer_mask = PHYS_LAYER_ALL)
	{
		int[] results;
		GatherBoxes(bounds, layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			PhysicsBox@ entry = boxes[box_candidates[c]];
			if (entry.box.min.x > bounds.max.x) break;
			if (BoundsOverlap(entry.box, bounds))
				results.insertLast(box_candidates[c]);
		}
		return results;
	}

	int[]@ QueryHullIndices(AABB bounds, u16 layer_mask = PHYS_LAYER_ALL)
	{
		int[] results;
		GatherHulls(bounds, layer_mask);
		for (uint c = 0; c < hull_candidates.size(); c++)
		{
			int hi_index = hull_candidates[c];
			PhysicsHull@ entry = hulls[hi_index];
			if (BoundsOverlap(entry.bounds, bounds))
				results.insertLast(hi_index);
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

	// Find the earliest contact of a moving box with any static collider in
	// the layer. Geometry is visited in stable order; a small absolute time
	// tolerance resolves exact corner ties in favor of a more upward normal.
	private bool SweepStatic(Vec3f start, Vec3f delta, Vec3f half_extents,
		u16 layer_mask, float&out hit_t, Vec3f&out hit_normal, int&out hit_kind,
		int&out hit_id)
	{
		bool found = false;
		float best_t = 1.000001f;
		Vec3f best_normal = Vec3f(0.0f, 1.0f, 0.0f);
		int best_kind = 0;
		int best_id = -1;
		Vec3f end = start + delta;
		Vec3f qmin(Maths::Min(start.x, end.x) - half_extents.x,
			Maths::Min(start.y, end.y) - half_extents.y,
			Maths::Min(start.z, end.z) - half_extents.z);
		Vec3f qmax(Maths::Max(start.x, end.x) + half_extents.x,
			Maths::Max(start.y, end.y) + half_extents.y,
			Maths::Max(start.z, end.z) + half_extents.z);

		GatherBoxes(AABB(qmin, qmax), layer_mask);
		for (uint c = 0; c < box_candidates.size(); c++)
		{
			int index = box_candidates[c];
			PhysicsBox@ entry = boxes[index];
			if (entry.box.max.x < qmin.x || entry.box.min.x > qmax.x
				|| entry.box.max.y < qmin.y || entry.box.min.y > qmax.y
				|| entry.box.max.z < qmin.z || entry.box.min.z > qmax.z)
				continue;
			float t;
			Vec3f normal;
			bool from_overlap;
			bool box_hit = PhysicsSweepBox(start, delta, half_extents,
				entry.box, t, normal, from_overlap);
			// Preserve the established ledge rule: when a descending box
			// starts at or above a top and its horizontal footprint crosses
			// that top during the tick, the top supports it. A continuous
			// sweep otherwise clips the corner an instant early and reports
			// the side as a wall. This is the discrete landing rule the old
			// horizontal pass applied after its vertical pass.
			if (delta.y < 0.0f
				&& start.y - half_extents.y >= entry.box.max.y - 0.001f)
			{
				Vec3f end_min = end - half_extents;
				Vec3f end_max = end + half_extents;
				if (end_max.x > entry.box.min.x
					&& end_min.x < entry.box.max.x
					&& end_max.z > entry.box.min.z
					&& end_min.z < entry.box.max.z)
				{
					float landing_t = (entry.box.max.y + half_extents.y
						- start.y) / delta.y;
					if (landing_t < 0.0f) landing_t = 0.0f;
					Vec3f landing_position = end;
					landing_position.y = entry.box.max.y + half_extents.y;
					if (landing_t <= 1.0f
						&& (!box_hit || landing_t < t - 0.0001f)
						&& !OverlapsWorld(landing_position, half_extents,
							layer_mask))
					{
						t = landing_t;
						normal = Vec3f(0.0f, 1.0f, 0.0f);
						box_hit = true;
						from_overlap = true;
					}
				}
			}
			if (!box_hit)
				continue;
			if (t <= 0.0000001f && !from_overlap
				&& PhysDot(delta, normal) >= -0.0000001f)
				continue;
			if (!found || t < best_t - 0.000001f
				|| (Maths::Abs(t - best_t) <= 0.000001f
					&& normal.y > best_normal.y))
			{
				found = true;
				if (t < best_t) best_t = t;
				best_normal = normal;
				best_kind = 1;
				best_id = index;
			}
		}
		int hull_first = FirstHullReaching(qmin.x);
		for (uint i = uint(hull_first); i < hulls.size(); i++)
		{
			PhysicsHull@ entry = hulls[i];
			if (entry.bounds.min.x > qmax.x) break;
			if (!LayerMatchesHull(entry, layer_mask)) continue;
			if (entry.bounds.max.x < qmin.x || entry.bounds.max.y < qmin.y
				|| entry.bounds.min.y > qmax.y || entry.bounds.max.z < qmin.z
				|| entry.bounds.min.z > qmax.z)
				continue;
			float t;
			Vec3f normal;
			bool from_overlap;
			if (!PhysicsSweepHull(start, delta, half_extents, entry, t, normal,
				from_overlap))
				continue;
			if (t <= 0.0000001f && !from_overlap
				&& PhysDot(delta, normal) >= -0.0000001f)
				continue;
			if (!found || t < best_t - 0.000001f
				|| (Maths::Abs(t - best_t) <= 0.000001f
					&& normal.y > best_normal.y))
			{
				found = true;
				if (t < best_t) best_t = t;
				best_normal = normal;
				best_kind = 2;
				best_id = entry.id;
			}
		}
		for (uint i = 0; i < terrains.size(); i++)
		{
			PhysicsTerrain@ entry = terrains[i];
			if (!LayerMatchesTerrain(entry, layer_mask)) continue;
			entry.GatherSweepCandidates(start, delta, half_extents);
			for (uint c = 0; c < entry.sweep_candidates.size(); c++)
			{
				int triangle = entry.sweep_candidates[c];
				Vec3f a = entry.vertices[entry.triangles[triangle * 3 + 0]];
				Vec3f b = entry.vertices[entry.triangles[triangle * 3 + 1]];
				Vec3f d = entry.vertices[entry.triangles[triangle * 3 + 2]];
				float t;
				Vec3f normal;
				int triangle_edge = -1;
				bool from_overlap;
				if (!PhysicsSweepTriangle(start, delta, half_extents,
					a, b, d, t, normal, triangle_edge, from_overlap))
					continue;
				// A shared-edge SAT axis can report the box's own up axis.
				// That is still a valid support contact on a sloped mesh; only
				// discard shared-edge contacts that would block or deflect the
				// mover (the seam artifacts the filter was introduced for).
				if (triangle_edge >= 0
					&& entry.shared_edges[triangle * 3 + triangle_edge]
					&& normal.y < PHYS_WALKABLE_SLOPE_COS)
				{
					// For a continuous sweep, a shared-edge axis is only a
					// seam artifact. At zero time it can instead be the
					// smallest-penetration recovery for a slope; use the
					// triangle's actual normal there so a walkable surface is
					// still recognised as support.
					if (!from_overlap) continue;
					Vec3f face_normal = PhysCross(b - a, d - a);
					float face_length = face_normal.Length();
					if (face_length <= 0.00001f) continue;
					face_normal = face_normal * (1.0f / face_length);
					if (PhysDot(face_normal, start - a) < 0.0f)
						face_normal = face_normal * -1.0f;
					normal = face_normal;
				}
				// A flat terrain top can use the same starting-overlap recovery
				// as boxes and hulls. Test the triangle's own normal: the
				// smallest-penetration SAT axis may be box-Y on a slope, so the
				// returned normal alone cannot tell whether the surface is flat.
				// Slanted terrain keeps the continuous sweep path: an actor's
				// footprint necessarily crosses the plane at its corners, so
				// accepting zero-time fallbacks there would stall slope walking.
				if (t <= 0.0000001f && PhysDot(delta, normal) >= -0.0000001f)
				{
					bool flat_top = false;
					if (from_overlap && normal.y >= 0.999f)
					{
						Vec3f face_normal = PhysCross(b - a, d - a);
						float face_length = face_normal.Length();
						flat_top = face_length > 0.00001f
							&& Maths::Abs(face_normal.y) >= face_length * 0.999f;
					}
					if (!flat_top) continue;
				}
				if (!found || t < best_t - 0.000001f
					|| (Maths::Abs(t - best_t) <= 0.000001f
						&& normal.y > best_normal.y))
				{
					found = true;
					if (t < best_t) best_t = t;
					best_normal = normal;
					best_kind = 3;
					best_id = entry.id;
				}
			}
		}
		if ((layer_mask & PHYS_LAYER_WORLD) != 0 && delta.y < -0.0000001f)
		{
			float floor_t = (half_extents.y - start.y) / delta.y;
			if (start.y < half_extents.y - 0.0001f) floor_t = 0.0f;
			if (floor_t >= 0.0f && floor_t <= 1.0f
				&& (!found || floor_t < best_t))
			{
				found = true;
				best_t = floor_t;
				best_normal = Vec3f(0.0f, 1.0f, 0.0f);
				best_kind = 4;
				best_id = -1;
			}
		}

		if (!found) return false;
		hit_t = best_t;
		hit_normal = best_normal;
		hit_kind = best_kind;
		hit_id = best_id;
		return true;
	}

	// Integrates a moving box with collide-and-slide sweeps. A sweep is made
	// against every static primitive at once, so a single tick has one
	// chronological contact order instead of separate axis phases. Walkable
	// contacts keep the horizontal input velocity; steep faces project it out;
	// the remaining motion slides along the contact plane.
	PhysicsMoveResult MoveActor(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, u16 layer_mask = PHYS_LAYER_ALL,
		bool was_grounded = false, float ground_snap = PHYS_GROUND_SNAP_DOWN)
	{
		PhysicsMoveResult result;
		result.position = position;
		result.velocity = velocity;
		result.grounded = false;
		result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);

		Vec3f remaining = velocity * dt;
		float time_left = 1.0f;
		for (int iter = 0; iter < 10; iter++)
		{
			if (remaining.Length() < 0.0000001f) break;
			float hit_t;
			Vec3f normal;
			int hit_kind;
			int hit_id;
			if (!SweepStatic(result.position, remaining, half_extents, layer_mask,
				hit_t, normal, hit_kind, hit_id))
			{
				result.position += remaining;
				break;
			}
			if (hit_t < 0.0f) hit_t = 0.0f;
			if (hit_t > 1.0f) hit_t = 1.0f;
			result.position += remaining * hit_t;
			result.position += normal * 0.0005f;
			remaining *= (1.0f - hit_t);
			time_left *= (1.0f - hit_t);
			Vec3f incoming = result.velocity;

			if (normal.y >= PHYS_WALKABLE_SLOPE_COS)
			{
				// A walkable contact is support, not a collision that turns
				// gravity into downhill velocity. Preserve the horizontal
				// velocity that existed before the contact and follow the
				// plane's vertical slope for the remaining time.
				result.velocity = Vec3f(incoming.x, 0.0f, incoming.z);
				if (!result.grounded || normal.y >= result.ground_normal.y)
					result.ground_normal = normal;
				result.grounded = true;
				if (time_left > 0.000001f)
				{
					float vx = result.velocity.x;
					float vz = result.velocity.z;
					float vy = -(vx * normal.x + vz * normal.z) / normal.y;
					remaining = Vec3f(vx, vy, vz) * (dt * time_left);
				}
				else remaining = Vec3f(0.0f, 0.0f, 0.0f);
			}
			else
			{
				float vn = PhysDot(result.velocity, normal);
				if (vn < 0.0f) result.velocity -= normal * vn;
				remaining -= normal * PhysDot(remaining, normal);
				if (normal.y > 0.0f)
				{
					// Projecting a horizontal walk into a steep face must not
					// turn it into upward velocity. Remove the uphill tangent
					// while keeping a downhill slide component.
					Vec3f uphill(-normal.x * normal.y,
						1.0f - normal.y * normal.y,
						-normal.z * normal.y);
					float uphill_sq = PhysDot(uphill, uphill);
					float vu = PhysDot(result.velocity, uphill);
					if (vu > 0.0f && uphill_sq > 0.000001f)
						result.velocity -= uphill * (vu / uphill_sq);
					float ru = PhysDot(remaining, uphill);
					if (ru > 0.0f && uphill_sq > 0.000001f)
						remaining -= uphill * (ru / uphill_sq);
				}
			}
		}

		// Ground adhesion is a grounded-only convenience. Do it with the same
		// geometric sweep as everything else: never lift the actor and never
		// use a centre-column height to teleport it horizontally. This applies
		// to boxes, convex hulls, terrain and the world floor alike; limiting
		// it to terrain made walking down steps and multi-hull slopes go
		// briefly airborne between supports.
		// A caller with no velocity can still ask whether it is standing on a
		// surface. Probe a millimetre either side of the resting height; this
		// preserves the previous mover's contact result without moving the box.
		if (remaining.Length() < 0.0000001f && !result.grounded
			&& result.velocity.y <= 0.0000001f)
		{
			const float support_probe = 0.0011f;
			float support_t;
			Vec3f support_normal;
			int support_kind;
			int support_id;
			if (SweepStatic(result.position + Vec3f(0.0f, support_probe, 0.0f),
				Vec3f(0.0f, -support_probe * 2.0f, 0.0f), half_extents,
				layer_mask, support_t, support_normal, support_kind, support_id)
				&& support_normal.y >= PHYS_WALKABLE_SLOPE_COS)
			{
				result.grounded = true;
				result.ground_normal = support_normal;
				result.velocity.y = 0.0f;
			}
		}
		// A walkable hit can occur early in the tick, after which the remaining
		// motion carries the actor off the edge while it is already marked
		// grounded. Recheck that the support still exists under the final
		// position before allowing that stale contact to suppress adhesion.
		// Probe from the final position itself rather than lifting it: a raised
		// probe can touch a low ceiling and mistake that for loss of support.
		if (result.grounded)
		{
			const float support_probe = 0.0011f;
			float support_t;
			Vec3f support_normal;
			int support_kind;
			int support_id;
			if (!SweepStatic(result.position,
				Vec3f(0.0f, -support_probe * 2.0f, 0.0f), half_extents,
				layer_mask, support_t, support_normal, support_kind, support_id)
				|| support_normal.y < PHYS_WALKABLE_SLOPE_COS)
			{
				result.grounded = false;
				result.ground_normal = Vec3f(0.0f, 1.0f, 0.0f);
			}
		}
		if (ground_snap > 0.0f && was_grounded && !result.grounded
			&& result.velocity.y <= 0.0f)
		{
			float snap_t;
			Vec3f snap_normal;
			int snap_kind;
			int snap_id;
			if (SweepStatic(result.position, Vec3f(0.0f, -ground_snap, 0.0f),
				half_extents, layer_mask, snap_t, snap_normal,
				snap_kind, snap_id)
				&& snap_normal.y >= PHYS_WALKABLE_SLOPE_COS)
			{
				result.position += Vec3f(0.0f, -ground_snap * snap_t, 0.0f)
					+ snap_normal * 0.0005f;
				result.velocity.y = 0.0f;
				result.grounded = true;
				// The snap starts from an ungrounded result, so its contact
				// normal is the only support normal for this tick. The default
				// is vertical and would always win a comparison against a
				// sloped normal, leaving callers with the wrong floor tangent.
				result.ground_normal = snap_normal;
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
		float ground_snap = PHYS_GROUND_SNAP_DOWN;
		if (step_height > ground_snap) ground_snap = step_height;
		PhysicsMoveResult result = MoveActor(position, velocity, half_extents,
			dt, layer_mask, was_grounded, ground_snap);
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

// ---------------------------------------------------------------------------
// Quaternion-oriented rigid boxes
// ---------------------------------------------------------------------------

Quaternion RigidNormalizeQuat(Quaternion q)
{
	float len = Maths::Sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
	if (len > 0.000001f)
	{
		q.x /= len;
		q.y /= len;
		q.z /= len;
		q.w /= len;
	}
	else
	{
		q = Quaternion(0.0f, 0.0f, 0.0f, 1.0f);
	}
	// q and -q describe the same orientation. Keeping w non-negative makes the
	// three replicated rotation fields sufficient to reconstruct q.w on clients.
	if (q.w < 0.0f)
	{
		q.x = -q.x;
		q.y = -q.y;
		q.z = -q.z;
		q.w = -q.w;
	}
	return q;
}

Quaternion RigidQuatFromNet(Vec3f rotation)
{
	float vv = rotation.x * rotation.x + rotation.y * rotation.y
		+ rotation.z * rotation.z;
	float ww = 1.0f - vv;
	Quaternion q(rotation.x, rotation.y, rotation.z,
		ww > 0.0f ? Maths::Sqrt(ww) : 0.0f);
	return RigidNormalizeQuat(q);
}

Quaternion RigidQuatLerp(Quaternion a, Quaternion b, float t)
{
	float dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
	if (dot < 0.0f)
	{
		b.x = -b.x;
		b.y = -b.y;
		b.z = -b.z;
		b.w = -b.w;
	}
	Quaternion q(a.x * (1.0f - t) + b.x * t,
		a.y * (1.0f - t) + b.y * t,
		a.z * (1.0f - t) + b.z * t,
		a.w * (1.0f - t) + b.w * t);
	return RigidNormalizeQuat(q);
}

Vec3f[] RigidBodyCorners(PhysicsRigidBody@ body)
{
	Vec3f[] corners;
	corners.resize(8);
	Vec3f h = body.half_extents;
	int n = 0;
	for (int sx = -1; sx <= 1; sx += 2)
	{
		for (int sy = -1; sy <= 1; sy += 2)
		{
			for (int sz = -1; sz <= 1; sz += 2)
			{
				Vec3f local(float(sx) * h.x, float(sy) * h.y,
					float(sz) * h.z);
				corners[n] = body.position
					+ body.orientation.opMul(local);
				n++;
			}
		}
	}
	return corners;
}

Vec3f RigidInverseInertia(PhysicsRigidBody@ body, Vec3f value)
{
	Quaternion q = body.orientation;
	Quaternion inverse = q.Inverse();
	Vec3f local = inverse.opMul(value);
	local.x *= body.inv_inertia_local.x;
	local.y *= body.inv_inertia_local.y;
	local.z *= body.inv_inertia_local.z;
	return body.orientation.opMul(local);
}

void RigidApplyImpulse(PhysicsRigidBody@ body, Vec3f impulse, Vec3f r)
{
	body.velocity += impulse * body.inv_mass;
	body.angular_velocity += RigidInverseInertia(body, PhysCross(r, impulse));
}

bool RigidPointInBox(Vec3f p, AABB box, Vec3f&out normal, float&out depth)
{
	if (p.x < box.min.x - 0.0001f || p.x > box.max.x + 0.0001f
		|| p.y < box.min.y - 0.0001f || p.y > box.max.y + 0.0001f
		|| p.z < box.min.z - 0.0001f || p.z > box.max.z + 0.0001f)
		return false;
	float best = p.x - box.min.x;
	normal = Vec3f(-1.0f, 0.0f, 0.0f);
	float d = box.max.x - p.x;
	if (d < best) { best = d; normal = Vec3f(1.0f, 0.0f, 0.0f); }
	d = p.y - box.min.y;
	if (d < best) { best = d; normal = Vec3f(0.0f, -1.0f, 0.0f); }
	d = box.max.y - p.y;
	if (d < best) { best = d; normal = Vec3f(0.0f, 1.0f, 0.0f); }
	d = p.z - box.min.z;
	if (d < best) { best = d; normal = Vec3f(0.0f, 0.0f, -1.0f); }
	d = box.max.z - p.z;
	if (d < best) { best = d; normal = Vec3f(0.0f, 0.0f, 1.0f); }
	depth = Maths::Max(0.0f, best);
	return best >= -0.0001f;
}

bool RigidPointInHull(Vec3f p, PhysicsHull@ hull, Vec3f&out normal,
	float&out depth)
{
	float best = 1.0e30f;
	Vec3f best_normal;
	for (uint i = 0; i < hull.normals.size(); i++)
	{
		float d = hull.offsets[i] - PhysDot(hull.normals[i], p);
		if (d < -0.0001f) return false;
		if (d < best)
		{
			best = d;
			best_normal = hull.normals[i];
		}
	}
	if (best > 1.0e29f) return false;
	normal = best_normal;
	depth = Maths::Max(0.0f, best);
	return true;
}

bool RigidObbBoxOverlap(PhysicsRigidBody@ body, AABB box,
	Vec3f&out normal, float&out depth)
{
	Vec3f ca = body.position;
	Vec3f cb = (box.min + box.max) * 0.5f;
	Vec3f bh = (box.max - box.min) * 0.5f;
	Vec3f[] axis(3);
	axis[0] = body.orientation.opMul(Vec3f(1.0f, 0.0f, 0.0f));
	axis[1] = body.orientation.opMul(Vec3f(0.0f, 1.0f, 0.0f));
	axis[2] = body.orientation.opMul(Vec3f(0.0f, 0.0f, 1.0f));
	Vec3f[] world(3);
	world[0] = Vec3f(1.0f, 0.0f, 0.0f);
	world[1] = Vec3f(0.0f, 1.0f, 0.0f);
	world[2] = Vec3f(0.0f, 0.0f, 1.0f);
	float[] ae = { body.half_extents.x, body.half_extents.y,
		body.half_extents.z };
	float[] be = { bh.x, bh.y, bh.z };
	float best = 1.0e30f;
	Vec3f delta = ca - cb;

	// 3 OBB axes, 3 world-box axes, and 9 edge cross products: the full SAT
	// axis set for two boxes. This is what detects face/edge catches before
	// any vertex has entered the other solid.
	for (int pass = 0; pass < 3; pass++)
	{
		int count = pass == 2 ? 9 : 3;
		for (int i = 0; i < count; i++)
		{
			Vec3f test;
			if (pass == 0) test = axis[i];
			else if (pass == 1) test = world[i];
			else
			{
				int ai = i / 3;
				int bi = i % 3;
				test = PhysCross(axis[ai], world[bi]);
				float len = test.Length();
				if (len < 0.00001f) continue;
				test *= 1.0f / len;
			}
			float ra = 0.0f;
			float rb = 0.0f;
			for (int j = 0; j < 3; j++)
			{
				ra += ae[j] * Maths::Abs(PhysDot(axis[j], test));
				rb += be[j] * Maths::Abs(PhysDot(world[j], test));
			}
			float center_sep = PhysDot(delta, test);
			float overlap = ra + rb - Maths::Abs(center_sep);
			if (overlap < 0.0f) return false;
			if (overlap < best)
			{
				best = overlap;
				normal = center_sep >= 0.0f ? test : test * -1.0f;
			}
		}
	}
	depth = Maths::Max(0.0f, best);
	return true;
}

// Clip a segment to a (possibly rotated) box and return the interval that
// lies inside it. The edge-clipped vertices below are the vertices of the
// intersection polyhedron, which is what gives a face supported only near a
// ledge edge its contacts at the table edge instead of pretending the support
// is under the cube's own contained corners.
bool RigidClipSegmentToOrientedBox(Vec3f start, Vec3f end, Vec3f center,
	Quaternion inverse_orientation, Vec3f half_extents,
	Vec3f&out clipped_start, Vec3f&out clipped_end)
{
	Vec3f delta = end - start;
	Vec3f local_start = inverse_orientation.opMul(start - center);
	Vec3f local_delta = inverse_orientation.opMul(delta);
	float[] offsets = { local_start.x, local_start.y, local_start.z };
	float[] directions = { local_delta.x, local_delta.y, local_delta.z };
	float[] extents = { half_extents.x, half_extents.y, half_extents.z };
	float enter = 0.0f;
	float leave = 1.0f;
	const float padding = 0.0001f;
	for (int i = 0; i < 3; i++)
	{
		float extent = extents[i] + padding;
		float origin = offsets[i];
		float direction = directions[i];
		if (Maths::Abs(direction) < 0.0000001f)
		{
			if (origin < -extent || origin > extent) return false;
			continue;
		}
		float near = (-extent - origin) / direction;
		float far = (extent - origin) / direction;
		if (near > far)
		{
			float swap = near;
			near = far;
			far = swap;
		}
		if (near > enter) enter = near;
		if (far < leave) leave = far;
		if (enter > leave + 0.000001f) return false;
	}
	clipped_start = start + delta * enter;
	clipped_end = start + delta * leave;
	return true;
}

bool RigidBoxHasPoint(PhysicsRigidContact@[] contacts, Vec3f point,
	Vec3f normal)
{
	for (uint i = 0; i < contacts.size(); i++)
	{
		Vec3f delta = contacts[i].point - point;
		// Contacts separated only along the face normal are the same
		// support locus. Clipping an edge that plunges into the face can
		// otherwise add a duplicate a few millimetres above a contained
		// corner; that duplicate would double-count friction at a second
		// moment arm and destabilize a perfectly symmetric resting stack.
		delta -= normal * PhysDot(delta, normal);
		if (delta.Length() < 0.001f) return true;
	}
	return false;
}

PhysicsRigidContact@[] RigidAppendObbBoxContacts(
	PhysicsRigidBody@ body, AABB box, Vec3f normal, float depth)
{
	PhysicsRigidContact@[] contacts;
	Vec3f[] corners = RigidBodyCorners(body);
	Vec3f box_center = (box.min + box.max) * 0.5f;
	Vec3f box_half = (box.max - box.min) * 0.5f;
	Quaternion identity(0.0f, 0.0f, 0.0f, 1.0f);
	Vec3f[] box_corners(8);
	for (int i = 0; i < 8; i++)
	{
		box_corners[i] = Vec3f((i & 4) != 0 ? box.max.x : box.min.x,
			(i & 2) != 0 ? box.max.y : box.min.y,
			(i & 1) != 0 ? box.max.z : box.min.z);
	}

	// Keep the established contained-vertex contacts first and in their
	// original order. For a flush, fully supported face these are already the
	// whole manifold, so adding the clipped vertices below must not perturb
	// the stable resting stack's solve order.
	for (uint i = 0; i < corners.size(); i++)
	{
		Vec3f ignored;
		float ignored_depth;
		if (!RigidPointInBox(corners[i], box, ignored, ignored_depth))
			continue;
		PhysicsRigidContact@ c = PhysicsRigidContact();
		c.point = corners[i];
		c.normal = normal;
		c.depth = depth;
		contacts.insertLast(c);
	}
	Quaternion inverse = body.orientation.Inverse();
	for (uint i = 0; i < box_corners.size(); i++)
	{
		Vec3f local = inverse.opMul(box_corners[i] - body.position);
		if (Maths::Abs(local.x) > body.half_extents.x + 0.0005f
			|| Maths::Abs(local.y) > body.half_extents.y + 0.0005f
			|| Maths::Abs(local.z) > body.half_extents.z + 0.0005f)
			continue;
		PhysicsRigidContact@ c = PhysicsRigidContact();
		c.point = box_corners[i];
		c.normal = normal;
		c.depth = depth;
		contacts.insertLast(c);
	}

	// Dynamic-box edges entering a static-box face.
	for (int i = 0; i < 8; i++)
	{
		for (int bit = 0; bit < 3; bit++)
		{
			if ((i & (1 << bit)) != 0) continue;
			int j = i | (1 << bit);
			Vec3f clipped_0;
			Vec3f clipped_1;
			if (!RigidClipSegmentToOrientedBox(corners[i], corners[j],
				box_center, identity, box_half, clipped_0, clipped_1))
				continue;
			if (!RigidBoxHasPoint(contacts, clipped_0, normal))
			{
				PhysicsRigidContact@ c = PhysicsRigidContact();
				c.point = clipped_0;
				c.normal = normal;
				c.depth = depth;
				contacts.insertLast(c);
			}
			if (!RigidBoxHasPoint(contacts, clipped_1, normal))
			{
				PhysicsRigidContact@ c = PhysicsRigidContact();
				c.point = clipped_1;
				c.normal = normal;
				c.depth = depth;
				contacts.insertLast(c);
			}
		}
	}

	// A static box edge can also cut through a rotated face while none of the
	// rigid body's corners are inside the static box.
	for (int i = 0; i < 8; i++)
	{
		for (int bit = 0; bit < 3; bit++)
		{
			if ((i & (1 << bit)) != 0) continue;
			int j = i | (1 << bit);
			Vec3f clipped_0;
			Vec3f clipped_1;
			if (!RigidClipSegmentToOrientedBox(box_corners[i],
				box_corners[j], body.position, inverse,
				body.half_extents, clipped_0, clipped_1))
				continue;
			if (!RigidBoxHasPoint(contacts, clipped_0, normal))
			{
				PhysicsRigidContact@ c = PhysicsRigidContact();
				c.point = clipped_0;
				c.normal = normal;
				c.depth = depth;
				contacts.insertLast(c);
			}
			if (!RigidBoxHasPoint(contacts, clipped_1, normal))
			{
				PhysicsRigidContact@ c = PhysicsRigidContact();
				c.point = clipped_1;
				c.normal = normal;
				c.depth = depth;
				contacts.insertLast(c);
			}
		}
	}
	if (contacts.size() == 0)
	{
		// Edge-edge hit with no contained vertex: use the midpoint of the
		// opposing support points as the contact location.
		Vec3f pa = corners[0];
		Vec3f pb = Vec3f(box.min.x, box.max.y, box.min.z);
		for (uint i = 1; i < corners.size(); i++)
			if (PhysDot(corners[i], normal) < PhysDot(pa, normal))
				pa = corners[i];
		float lowest = 1.0e30f;
		for (int bx = 0; bx < 2; bx++) for (int by = 0; by < 2; by++)
		for (int bz = 0; bz < 2; bz++)
		{
			Vec3f p(bx == 0 ? box.min.x : box.max.x,
				by == 0 ? box.min.y : box.max.y,
				bz == 0 ? box.min.z : box.max.z);
			float projection = PhysDot(p, normal);
			if (projection < lowest) { lowest = projection; pb = p; }
		}
		PhysicsRigidContact@ c = PhysicsRigidContact();
		c.point = (pa + pb) * 0.5f;
		c.normal = normal;
		c.depth = depth;
		contacts.insertLast(c);
	}
	return contacts;
}

PhysicsRigidContact@[] RigidCollectContacts(PhysicsWorld@ world,
	PhysicsRigidBody@ body)
{
	PhysicsRigidContact@[] contacts;
	Vec3f[] corners = RigidBodyCorners(body);
	Vec3f lo = corners[0];
	Vec3f hi = corners[0];
	for (uint i = 1; i < corners.size(); i++)
	{
		lo.x = Maths::Min(lo.x, corners[i].x);
		lo.y = Maths::Min(lo.y, corners[i].y);
		lo.z = Maths::Min(lo.z, corners[i].z);
		hi.x = Maths::Max(hi.x, corners[i].x);
		hi.y = Maths::Max(hi.y, corners[i].y);
		hi.z = Maths::Max(hi.z, corners[i].z);
	}
	const float contact_padding = 0.0005f;
	AABB query_bounds(
		Vec3f(lo.x - contact_padding, lo.y - contact_padding,
			lo.z - contact_padding),
		Vec3f(hi.x + contact_padding, hi.y + contact_padding,
			hi.z + contact_padding));

	// Static boxes use a full oriented-box SAT. Probe contacts alone miss a
	// face resting on a face or an edge catch when no corner is inside.
	int[]@ box_indices = world.QueryBoxIndices(query_bounds, body.mask);
	for (uint b = 0; b < box_indices.size(); b++)
	{
		PhysicsBox@ box = world.GetBox(uint(box_indices[b]));
		Vec3f normal;
		float depth;
		if (RigidObbBoxOverlap(body, box.box, normal, depth))
		{
			PhysicsRigidContact@[] box_contacts =
				RigidAppendObbBoxContacts(body, box.box, normal, depth);
			for (uint k = 0; k < box_contacts.size(); k++)
				contacts.insertLast(box_contacts[k]);
		}
	}

	// Convex hulls use their outward plane normals for both containment and
	// the push depth, so the same corner contacts work on ramps and walls.
	int[]@ hull_indices = world.QueryHullIndices(query_bounds, body.mask);
	for (uint h = 0; h < hull_indices.size(); h++)
	{
		PhysicsHull@ hull = world.GetHull(uint(hull_indices[h]));
		for (uint c = 0; c < corners.size(); c++)
		{
			Vec3f normal;
			float depth;
			if (!RigidPointInHull(corners[c], hull, normal, depth))
				continue;
			PhysicsRigidContact@ contact = PhysicsRigidContact();
			contact.point = corners[c];
			contact.normal = normal;
			contact.depth = depth;
			contacts.insertLast(contact);
		}
	}

	// Terrain is a one-sided thicknessless surface. Probe each corner with a
	// short vertical ray so the actual triangle is used (preserving caves and
	// tunnels instead of collapsing to a height field).
	for (uint t = 0; t < world.TerrainCount(); t++)
	{
		PhysicsTerrain@ terrain = world.GetTerrain(t);
		if (terrain is null || (terrain.layer & body.mask) == 0) continue;
		const float reach = 0.6f;
		for (uint c = 0; c < corners.size(); c++)
		{
			Vec3f p = corners[c];
			Vec3f start(p.x, p.y + reach, p.z);
			Vec3f end(p.x, p.y - reach, p.z);
			float hit_t;
			Vec3f normal;
			if (!terrain.Raycast(start, end, hit_t, normal)) continue;
			Vec3f point = start + (end - start) * hit_t;
			if (point.y < p.y - 0.0001f) continue;
			if (normal.y < 0.0f) normal = normal * -1.0f;
			if (normal.y < 0.05f) continue;
			PhysicsRigidContact@ contact = PhysicsRigidContact();
			contact.point = point;
			contact.normal = normal;
			contact.depth = Maths::Max(0.0f, point.y - p.y);
			contacts.insertLast(contact);
		}
	}
	return contacts;
}

Vec3f RigidConstraintRelativeVelocity(PhysicsRigidConstraint@ constraint)
{
	PhysicsRigidBody@ a = constraint.body_a;
	PhysicsRigidBody@ b = constraint.body_b;
	Vec3f relative = a.velocity
		+ PhysCross(a.angular_velocity, constraint.offset_a);
	if (b !is null)
	{
		relative -= b.velocity
			+ PhysCross(b.angular_velocity, constraint.offset_b);
	}
	else
	{
		PhysicsBody@ box = constraint.box_b;
		if (box !is null && !constraint.box_b_fixed)
			relative -= box.velocity;
	}
	return relative;
}

float RigidConstraintMass(PhysicsRigidBody@ a, PhysicsRigidBody@ b,
	PhysicsBody@ box_b, bool box_b_fixed, Vec3f ra, Vec3f rb,
	Vec3f direction)
{
	float k = a.inv_mass + PhysDot(PhysCross(
		RigidInverseInertia(a, PhysCross(ra, direction)), ra), direction);
	if (b !is null)
		k += b.inv_mass + PhysDot(PhysCross(
			RigidInverseInertia(b, PhysCross(rb, direction)), rb), direction);
	else if (box_b !is null && !box_b_fixed)
		k += 1.0f;
	return k > 0.000001f ? 1.0f / k : 0.0f;
}

void RigidConstraintTangents(Vec3f normal, Vec3f&out tangent_1,
	Vec3f&out tangent_2)
{
	Vec3f reference = Vec3f(1.0f, 0.0f, 0.0f);
	if (Maths::Abs(normal.x) > 0.57735f)
		reference = Vec3f(0.0f, 1.0f, 0.0f);
	tangent_1 = PhysCross(normal, reference);
	float length = tangent_1.Length();
	if (length > 0.000001f) tangent_1 *= 1.0f / length;
	else tangent_1 = Vec3f(0.0f, 0.0f, 1.0f);
	tangent_2 = PhysCross(normal, tangent_1);
	length = tangent_2.Length();
	if (length > 0.000001f) tangent_2 *= 1.0f / length;
}

PhysicsRigidConstraint@ RigidMakeConstraint(PhysicsRigidBody@ body_a,
	PhysicsRigidBody@ body_b, PhysicsRigidContact@ contact)
{
	PhysicsRigidConstraint@ constraint = PhysicsRigidConstraint();
	@constraint.body_a = body_a;
	@constraint.body_b = body_b;
	constraint.point = contact.point;
	constraint.normal = contact.normal;
	constraint.offset_a = contact.point - body_a.position;
	if (body_b !is null) constraint.offset_b = contact.point - body_b.position;
	constraint.depth = contact.depth;
	return constraint;
}

PhysicsRigidConstraint@ RigidMakeBoxConstraint(PhysicsRigidBody@ body_a,
	PhysicsBody@ box_b, PhysicsRigidContact@ contact, bool box_b_fixed)
{
	PhysicsRigidConstraint@ constraint = PhysicsRigidConstraint();
	@constraint.body_a = body_a;
	@constraint.box_b = box_b;
	constraint.box_b_fixed = box_b_fixed;
	constraint.point = contact.point;
	constraint.normal = contact.normal;
	constraint.offset_a = contact.point - body_a.position;
	constraint.offset_b = contact.point - box_b.position;
	constraint.depth = contact.depth;
	return constraint;
}

void RigidPrepareConstraint(PhysicsRigidConstraint@ constraint, float h)
{
	PhysicsRigidBody@ a = constraint.body_a;
	PhysicsRigidBody@ b = constraint.body_b;
	PhysicsBody@ box = constraint.box_b;
	Vec3f ra = constraint.offset_a;
	Vec3f rb = constraint.offset_b;
	Vec3f normal = constraint.normal;
	RigidConstraintTangents(normal, constraint.tangent_1,
		constraint.tangent_2);
	constraint.normal_mass = RigidConstraintMass(a, b, box,
		constraint.box_b_fixed, ra, rb, normal);
	constraint.tangent_mass_1 = RigidConstraintMass(a, b, box,
		constraint.box_b_fixed, ra, rb, constraint.tangent_1);
	constraint.tangent_mass_2 = RigidConstraintMass(a, b, box,
		constraint.box_b_fixed, ra, rb, constraint.tangent_2);
	constraint.normal_impulse = 0.0f;
	constraint.tangent_impulse_1 = 0.0f;
	constraint.tangent_impulse_2 = 0.0f;
	if (b !is null)
		constraint.friction = Maths::Sqrt(a.friction * b.friction);
	else if (box !is null)
		constraint.friction = 0.55f;
	else
		constraint.friction = a.friction;

	// Resolve overlap by projecting positions after the velocity solve. A
	// velocity-level Baumgarte bias keeps feeding correction speed back into
	// resting stacks, where it grows into a rocking motion.
	float target = 0.0f;
	float vn = PhysDot(RigidConstraintRelativeVelocity(constraint), normal);
	float restitution = a.restitution;
	if (b !is null)
		restitution = Maths::Max(a.restitution, b.restitution);
	else if (box !is null)
		restitution = 0.08f;
	if (vn < -1.0f)
		target = Maths::Max(target, -restitution * vn);
	constraint.target_normal_velocity = Maths::Min(target, 8.0f);

	if (normal.y > 0.55f)
		a.grounded = true;
	else if (normal.y < -0.55f)
	{
		if (b !is null) b.grounded = true;
		else if (box !is null) box.grounded = true;
	}
}

void RigidApplyConstraintImpulse(PhysicsRigidConstraint@ constraint,
	Vec3f impulse)
{
	PhysicsRigidBody@ a = constraint.body_a;
	a.velocity += impulse * a.inv_mass;
	a.angular_velocity += RigidInverseInertia(a,
		PhysCross(constraint.offset_a, impulse));
	PhysicsRigidBody@ b = constraint.body_b;
	if (b !is null)
	{
		b.velocity -= impulse * b.inv_mass;
		b.angular_velocity -= RigidInverseInertia(b,
			PhysCross(constraint.offset_b, impulse));
	}
	PhysicsBody@ box = constraint.box_b;
	if (box !is null && !constraint.box_b_fixed)
		box.velocity -= impulse;
}

// Reuse the accumulated impulse of the same contact from the preceding
// substep. Matching by body handles and local point keeps different corners
// distinct, including when two boxes have four simultaneous contacts.
void RigidWarmStartConstraint(PhysicsRigidConstraint@ constraint,
	PhysicsRigidConstraint@[] cache)
{
	for (uint i = 0; i < cache.size(); i++)
	{
		PhysicsRigidConstraint@ old = cache[i];
		if (old.body_a !is constraint.body_a
			|| old.body_b !is constraint.body_b
			|| old.box_b !is constraint.box_b
			|| old.box_b_fixed != constraint.box_b_fixed)
			continue;
		Vec3f offset = old.point - constraint.point;
		if (offset.x * offset.x + offset.y * offset.y
			+ offset.z * offset.z > 0.0025f)
			continue;
		if (PhysDot(old.normal, constraint.normal) < 0.95f) continue;

		constraint.normal_impulse = old.normal_impulse;
		constraint.tangent_impulse_1 = old.tangent_impulse_1;
		constraint.tangent_impulse_2 = old.tangent_impulse_2;
		RigidApplyConstraintImpulse(constraint,
			constraint.normal * constraint.normal_impulse
				+ constraint.tangent_1 * constraint.tangent_impulse_1
				+ constraint.tangent_2 * constraint.tangent_impulse_2);
		return;
	}
}

bool RigidSolveConstraint(PhysicsRigidConstraint@ constraint)
{
	if (constraint.normal_mass <= 0.0f) return false;
	Vec3f normal = constraint.normal;
	Vec3f relative = RigidConstraintRelativeVelocity(constraint);
	float vn = PhysDot(relative, normal);
	float normal_impulse = (constraint.target_normal_velocity - vn)
		* constraint.normal_mass;
	float old_normal = constraint.normal_impulse;
	constraint.normal_impulse = Maths::Max(0.0f, old_normal + normal_impulse);
	float normal_delta = constraint.normal_impulse - old_normal;
	bool changed = Maths::Abs(normal_delta) > 0.00001f;
	if (normal_delta != 0.0f)
		RigidApplyConstraintImpulse(constraint, normal * normal_delta);
	if (constraint.normal_impulse <= 0.0f) return changed;

	// Accumulate both tangent impulses and clamp their combined magnitude.
	// Clamping each axis independently makes the effective friction depend on
	// the arbitrary choice of tangent basis.
	relative = RigidConstraintRelativeVelocity(constraint);
	float tangent_1_delta = -PhysDot(relative, constraint.tangent_1)
		* constraint.tangent_mass_1;
	float tangent_2_delta = -PhysDot(relative, constraint.tangent_2)
		* constraint.tangent_mass_2;
	float new_1 = constraint.tangent_impulse_1 + tangent_1_delta;
	float new_2 = constraint.tangent_impulse_2 + tangent_2_delta;
	float max_friction = constraint.friction * constraint.normal_impulse;
	float magnitude = Maths::Sqrt(new_1 * new_1 + new_2 * new_2);
	if (magnitude > max_friction && magnitude > 0.000001f)
	{
		float scale = max_friction / magnitude;
		new_1 *= scale;
		new_2 *= scale;
	}
	float apply_1 = new_1 - constraint.tangent_impulse_1;
	float apply_2 = new_2 - constraint.tangent_impulse_2;
	constraint.tangent_impulse_1 = new_1;
	constraint.tangent_impulse_2 = new_2;
	if (Maths::Abs(apply_1) > 0.00001f
		|| Maths::Abs(apply_2) > 0.00001f)
		changed = true;
	if (apply_1 != 0.0f || apply_2 != 0.0f)
		RigidApplyConstraintImpulse(constraint,
			constraint.tangent_1 * apply_1
				+ constraint.tangent_2 * apply_2);
	return changed;
}

// Keep the velocity solve free of Baumgarte bounce, but do not let boxes
// spawn or arrive deeply inside geometry. Shallow resting penetration is
// handled by the warm-started contact solver; only a clear overlap is
// projected out, without changing velocities. A few passes also settle a
// correction into a neighbouring contact or the floor.
void RigidSeparateDeepPenetrations(PhysicsWorld@ world)
{
	const float trigger = 0.01f;
	const float leave = 0.001f;
	for (int pass = 0; pass < 4; pass++)
	{
		bool changed = false;
		for (uint i = 0; i < world.RigidBodyCount(); i++)
		{
			PhysicsRigidBody@ body = world.GetRigidBody(i);
			if (body is null || !body.active || !body.dynamic) continue;
			PhysicsRigidContact@[] contacts =
				RigidCollectContacts(world, body);
			float deepest = trigger;
			Vec3f deepest_normal;
			for (uint k = 0; k < contacts.size(); k++)
			{
				if (contacts[k].depth > deepest)
				{
					deepest = contacts[k].depth;
					deepest_normal = contacts[k].normal;
				}
			}
			if (deepest > trigger)
			{
				body.position += deepest_normal * (deepest - leave);
				changed = true;
			}
		}
		for (uint i = 0; i < world.RigidBodyCount(); i++)
		{
			PhysicsRigidBody@ a = world.GetRigidBody(i);
			if (a is null || !a.active || !a.dynamic) continue;
			for (uint j = i + 1; j < world.RigidBodyCount(); j++)
			{
				PhysicsRigidBody@ b = world.GetRigidBody(j);
				if (b is null || !b.active || !b.dynamic
					|| (a.layer & b.mask) == 0
					|| (b.layer & a.mask) == 0) continue;
				Vec3f normal;
				float depth;
				if (!RigidObbObbOverlap(a, b, normal, depth)
					|| depth <= trigger)
					continue;
				float total_inverse = a.inv_mass + b.inv_mass;
				if (total_inverse <= 0.0f) continue;
				Vec3f correction = normal * (depth - leave);
				a.position += correction * (a.inv_mass / total_inverse);
				b.position -= correction * (b.inv_mass / total_inverse);
				changed = true;
			}
		}
		if (!changed) break;
	}
}

bool RigidBoxOnStaticSupport(PhysicsWorld@ world,
	PhysicsRigidBody@ rigid, PhysicsBody@ box, Vec3f normal, float depth)
{
	if (normal.y > 0.55f && box.grounded) return true;
	float share = rigid.inv_mass / (rigid.inv_mass + 1.0f);
	float probe = depth * (1.0f - share) + 0.002f;
	return world.OverlapsWorld(box.position - normal * probe,
		box.half_extents, box.mask);
}

// The sequential-impulse solve is velocity-level, so an AABB resting on a
// rigid body needs a position-only pass too. Keep the lower body planted and
// move the upper one out; splitting a vertical correction pushes the support
// into the floor and is what previously made the AABB sink.
void RigidSeparateBodyContacts(PhysicsWorld@ world)
{
	const float leave = 0.00005f;
	for (int pass = 0; pass < 4; pass++)
	{
		bool changed = false;
		for (uint i = 0; i < world.RigidBodyCount(); i++)
		{
			PhysicsRigidBody@ rigid = world.GetRigidBody(i);
			if (rigid is null || !rigid.active || !rigid.dynamic) continue;
			for (uint j = 0; j < world.BodyCount(); j++)
			{
				PhysicsBody@ other = world.GetBody(j);
				if (other is null || !other.active || !other.dynamic
					|| (other.layer & rigid.mask) == 0
					|| (rigid.layer & other.mask) == 0)
					continue;
				Vec3f normal;
				float depth;
				if (!RigidObbBoxOverlap(rigid, other.GetBounds(),
					normal, depth))
					continue;
				if (depth <= leave) continue;
				if (normal.y > 0.55f)
				{
					rigid.position += normal * depth;
					changed = true;
				}
				else if (normal.y < -0.55f)
				{
					Vec3f shift = normal * -depth;
					if (!world.OverlapsWorld(other.position + shift,
						other.half_extents, other.mask))
					{
						other.position += shift;
						changed = true;
					}
				}
				else if (RigidBoxOnStaticSupport(world, rigid, other,
					normal, depth))
				{
					rigid.position += normal * depth;
					changed = true;
				}
				else
				{
					float share = rigid.inv_mass
						/ (rigid.inv_mass + 1.0f);
					rigid.position += normal * (depth * share);
					other.position -= normal
						* (depth * (1.0f - share));
					changed = true;
				}
			}
		}
		if (!changed) break;
	}
}

bool RigidObbObbOverlap(PhysicsRigidBody@ a, PhysicsRigidBody@ b,
	Vec3f&out normal, float&out depth)
{
	Vec3f[] aa(3);
	Vec3f[] ab(3);
	aa[0] = a.orientation.opMul(Vec3f(1.0f, 0.0f, 0.0f));
	aa[1] = a.orientation.opMul(Vec3f(0.0f, 1.0f, 0.0f));
	aa[2] = a.orientation.opMul(Vec3f(0.0f, 0.0f, 1.0f));
	ab[0] = b.orientation.opMul(Vec3f(1.0f, 0.0f, 0.0f));
	ab[1] = b.orientation.opMul(Vec3f(0.0f, 1.0f, 0.0f));
	ab[2] = b.orientation.opMul(Vec3f(0.0f, 0.0f, 1.0f));
	float[] ea = { a.half_extents.x, a.half_extents.y,
		a.half_extents.z };
	float[] eb = { b.half_extents.x, b.half_extents.y,
		b.half_extents.z };
	Vec3f delta = a.position - b.position;
	float best = 1.0e30f;
	for (int pass = 0; pass < 3; pass++)
	{
		int count = pass == 2 ? 9 : 3;
		for (int i = 0; i < count; i++)
		{
			Vec3f test;
			if (pass == 0) test = aa[i];
			else if (pass == 1) test = ab[i];
			else
			{
				test = PhysCross(aa[i / 3], ab[i % 3]);
				float len = test.Length();
				if (len < 0.00001f) continue;
				test *= 1.0f / len;
			}
			float ra = 0.0f;
			float rb = 0.0f;
			for (int j = 0; j < 3; j++)
			{
				ra += ea[j] * Maths::Abs(PhysDot(aa[j], test));
				rb += eb[j] * Maths::Abs(PhysDot(ab[j], test));
			}
			float sep = PhysDot(delta, test);
			float overlap = ra + rb - Maths::Abs(sep);
			if (overlap < 0.0f) return false;
			if (overlap < best)
			{
				best = overlap;
				normal = sep >= 0.0f ? test : test * -1.0f;
			}
		}
	}
	depth = Maths::Max(0.0f, best);
	return true;
}

bool RigidPairHasPoint(PhysicsRigidContact@[] contacts, Vec3f point,
	Vec3f normal)
{
	for (uint i = 0; i < contacts.size(); i++)
	{
		Vec3f delta = contacts[i].point - point;
		delta -= normal * PhysDot(delta, normal);
		if (delta.Length() < 0.001f) return true;
	}
	return false;
}

// Clipping both boxes can leave points in the middle of an already supported
// face edge. They are not support extremes and would over-count that edge in
// the sequential impulse solve, so keep only the contact-polygon corners.
PhysicsRigidContact@[] RigidPrunePairContacts(
	PhysicsRigidContact@[] contacts, Vec3f normal)
{
	if (contacts.size() <= 4) return contacts;
	Vec3f up = Maths::Abs(normal.y) < 0.8f
		? Vec3f(0.0f, 1.0f, 0.0f) : Vec3f(1.0f, 0.0f, 0.0f);
	Vec3f u = PhysCross(normal, up);
	u *= 1.0f / u.Length();
	Vec3f v = PhysCross(normal, u);
	uint n = contacts.size();
	float[] px(n);
	float[] py(n);
	int[] order(n);
	for (uint i = 0; i < n; i++)
	{
		px[i] = PhysDot(contacts[i].point, u);
		py[i] = PhysDot(contacts[i].point, v);
		order[i] = int(i);
	}
	for (int i = 1; i < int(n); i++)
	{
		int value = order[i];
		int j = i - 1;
		while (j >= 0 && (px[order[j]] > px[value]
			|| (px[order[j]] == px[value] && py[order[j]] > py[value])))
		{
			order[j + 1] = order[j];
			j--;
		}
		order[j + 1] = value;
	}
	int[] hull(2 * n + 1);
	int h = 0;
	for (uint i = 0; i < n; i++)
	{
		int id = order[i];
		while (h >= 2)
		{
			int a = hull[h - 2];
			int b = hull[h - 1];
			if ((px[b] - px[a]) * (py[id] - py[a])
				- (py[b] - py[a]) * (px[id] - px[a]) > 1.0e-5f)
				break;
			h--;
		}
		hull[h++] = id;
	}
	int lower = h;
	for (int i = int(n) - 2; i >= 0; i--)
	{
		int id = order[i];
		while (h >= lower + 1)
		{
			int a = hull[h - 2];
			int b = hull[h - 1];
			if ((px[b] - px[a]) * (py[id] - py[a])
				- (py[b] - py[a]) * (px[id] - px[a]) > 1.0e-5f)
				break;
			h--;
		}
		hull[h++] = id;
	}
	if (h > 1) h--;
	bool[] keep(n);
	for (int i = 0; i < h; i++) keep[hull[i]] = true;
	PhysicsRigidContact@[] reduced;
	for (uint i = 0; i < n; i++)
		if (keep[i]) reduced.insertLast(contacts[i]);
	return reduced;
}

PhysicsRigidContact@[] RigidCollectPairContacts(PhysicsRigidBody@ a,
	PhysicsRigidBody@ b, Vec3f normal, float depth)
{
	PhysicsRigidContact@[] contacts;
	Vec3f[] ca = RigidBodyCorners(a);
	Vec3f[] cb = RigidBodyCorners(b);
	Quaternion invb = b.orientation.Inverse();
	for (uint i = 0; i < ca.size(); i++)
	{
		Vec3f local = invb.opMul(ca[i] - b.position);
		if (Maths::Abs(local.x) <= b.half_extents.x + 0.0005f
			&& Maths::Abs(local.y) <= b.half_extents.y + 0.0005f
			&& Maths::Abs(local.z) <= b.half_extents.z + 0.0005f)
		{
			if (RigidPairHasPoint(contacts, ca[i], normal)) continue;
			PhysicsRigidContact@ contact = PhysicsRigidContact();
			contact.point = ca[i];
			contact.normal = normal;
			contact.depth = depth;
			contacts.insertLast(contact);
		}
	}
	Quaternion inva = a.orientation.Inverse();
	for (uint i = 0; i < cb.size(); i++)
	{
		Vec3f local = inva.opMul(cb[i] - a.position);
		if (Maths::Abs(local.x) <= a.half_extents.x + 0.0005f
			&& Maths::Abs(local.y) <= a.half_extents.y + 0.0005f
			&& Maths::Abs(local.z) <= a.half_extents.z + 0.0005f)
		{
			if (RigidPairHasPoint(contacts, cb[i], normal)) continue;
			PhysicsRigidContact@ contact = PhysicsRigidContact();
			contact.point = cb[i];
			contact.normal = normal;
			contact.depth = depth;
			contacts.insertLast(contact);
		}
	}
	// A resting face can be held by a neighbouring box whose corners all lie
	// outside it once the upper box is slightly offset or turned. Clipping the
	// crossing edge intervals supplies those boundary support points, exactly
	// as the static OBB-vs-box path does for a table edge.
	for (int i = 0; i < 8; i++)
	{
		for (int bit = 0; bit < 3; bit++)
		{
			if ((i & (1 << bit)) != 0) continue;
			int j = i | (1 << bit);
			Vec3f clipped_0;
			Vec3f clipped_1;
			if (RigidClipSegmentToOrientedBox(ca[i], ca[j], b.position,
				invb, b.half_extents, clipped_0, clipped_1))
			{
				if (!RigidPairHasPoint(contacts, clipped_0, normal))
				{
					PhysicsRigidContact@ contact = PhysicsRigidContact();
					contact.point = clipped_0;
					contact.normal = normal;
					contact.depth = depth;
					contacts.insertLast(contact);
				}
				if (!RigidPairHasPoint(contacts, clipped_1, normal))
				{
					PhysicsRigidContact@ contact = PhysicsRigidContact();
					contact.point = clipped_1;
					contact.normal = normal;
					contact.depth = depth;
					contacts.insertLast(contact);
				}
			}
			if (RigidClipSegmentToOrientedBox(cb[i], cb[j], a.position,
				inva, a.half_extents, clipped_0, clipped_1))
			{
				if (!RigidPairHasPoint(contacts, clipped_0, normal))
				{
					PhysicsRigidContact@ contact = PhysicsRigidContact();
					contact.point = clipped_0;
					contact.normal = normal;
					contact.depth = depth;
					contacts.insertLast(contact);
				}
				if (!RigidPairHasPoint(contacts, clipped_1, normal))
				{
					PhysicsRigidContact@ contact = PhysicsRigidContact();
					contact.point = clipped_1;
					contact.normal = normal;
					contact.depth = depth;
					contacts.insertLast(contact);
				}
			}
		}
	}
	if (contacts.size() == 0)
	{
		// Edge-edge contact with no vertex inside either box: use the midpoint
		// of the opposing support points instead of dropping the collision.
		Vec3f pa = ca[0];
		Vec3f pb = cb[0];
		for (uint i = 1; i < ca.size(); i++)
			if (PhysDot(ca[i], normal) < PhysDot(pa, normal))
				pa = ca[i];
		for (uint i = 1; i < cb.size(); i++)
			if (PhysDot(cb[i], normal) > PhysDot(pb, normal))
				pb = cb[i];
		PhysicsRigidContact@ contact = PhysicsRigidContact();
		contact.point = (pa + pb) * 0.5f;
		contact.normal = normal;
		contact.depth = depth;
		contacts.insertLast(contact);
	}
	contacts = RigidPrunePairContacts(contacts, normal);
	return contacts;
}

PhysicsRigidConstraint@[] RigidCollectConstraints(PhysicsWorld@ world)
{
	PhysicsRigidConstraint@[] constraints;
	for (uint i = 0; i < world.RigidBodyCount(); i++)
	{
		PhysicsRigidBody@ body = world.GetRigidBody(i);
		if (body is null || !body.active || !body.dynamic) continue;
		PhysicsRigidContact@[] contacts = RigidCollectContacts(world, body);
		for (uint k = 0; k < contacts.size(); k++)
			constraints.insertLast(RigidMakeConstraint(body, null,
				contacts[k]));
		for (uint j = 0; j < world.BodyCount(); j++)
		{
			PhysicsBody@ other = world.GetBody(j);
			if (other is null || !other.active || !other.dynamic
				|| (other.layer & body.mask) == 0
				|| (body.layer & other.mask) == 0)
				continue;
			Vec3f normal;
			float depth;
			if (!RigidObbBoxOverlap(body, other.GetBounds(), normal,
				depth))
				continue;
			// Keep zero-depth touching contacts. Position correction leaves
			// the faces just touching; dropping that contact lets gravity
			// integrate through the face before the next collection and makes
			// the support pass chase the body forever.
			PhysicsRigidContact@[] box_contacts =
				RigidAppendObbBoxContacts(body, other.GetBounds(),
					normal, depth);
			if (box_contacts.size() == 0) continue;
			bool fixed_b = RigidBoxOnStaticSupport(world, body, other,
				normal, depth);
			for (uint k = 0; k < box_contacts.size(); k++)
				constraints.insertLast(RigidMakeBoxConstraint(body, other,
					box_contacts[k], fixed_b));
		}
	}
	for (uint i = 0; i < world.RigidBodyCount(); i++)
	{
		PhysicsRigidBody@ a = world.GetRigidBody(i);
		if (a is null || !a.active || !a.dynamic) continue;
		for (uint j = i + 1; j < world.RigidBodyCount(); j++)
		{
			PhysicsRigidBody@ b = world.GetRigidBody(j);
			if (b is null || !b.active || !b.dynamic
				|| (a.layer & b.mask) == 0
				|| (b.layer & a.mask) == 0) continue;
			Vec3f normal;
			float depth;
			if (!RigidObbObbOverlap(a, b, normal, depth)) continue;
			PhysicsRigidContact@[] contacts =
				RigidCollectPairContacts(a, b, normal, depth);
			for (uint k = 0; k < contacts.size(); k++)
				constraints.insertLast(RigidMakeConstraint(a, b,
					contacts[k]));
		}
	}
	return constraints;
}

PhysicsWorld@ g_physics;

PhysicsWorld@ GetPhysics()
{
	if (g_physics is null) @g_physics = PhysicsWorld();
	return g_physics;
}

// Narrowphase primitive: SAT between two convex polyhedra. Boxes, convex
// hulls and both sides of mesh triangles use the same code. Contacts are
// generated from the supporting vertices of the minimum-penetration face, or
// from the support pair on an edge axis. This is deliberately self contained:
// no gameplay type, body, solver or broadphase state is referenced here.

class PhysicsManifold
{
	Vec3f normal;
	float penetration = 0.0f;
	bool separated = true;
	Vec3f[] points;
	int[] feature_ids;
	// Per-point surface normal and depth. Convex-face manifolds use the
	// reference face normal for every point; a mesh manifold can hold contacts
	// from more than one triangle so each point keeps its own normal.
	Vec3f[] normals;
	float[] depths;
};

class PhysicsSweepResult
{
	bool hit = false;
	float t = 1.0f;
	Vec3f normal;
	int collider_id = 0;
	int feature_id = 0;
};

// Mutable clipping state shared by the axes of one swept-SAT query.
class PhysicsSweepClip
{
	float enter = 0.0f;
	float leave = 1.0f;
	Vec3f normal;
	bool got_axis = false;
};

// Narrowphase is single-threaded and never re-enters itself. These buffers keep
// the steady contact path from constructing half a dozen throwaway arrays for
// every candidate triangle; generated manifolds still own their point arrays.
class PhysicsNarrowphaseScratch
{
	Vec3f[] wa;
	Vec3f[] wb;
	Vec3f[] tested_axes;
	Vec3f[] ref_poly;
	Vec3f[] incident;
	Vec3f[] clip_result;
};

PhysicsNarrowphaseScratch g_phys_narrowphase;

void PhysProjectLocal(PhysicsConvexShape shape, Vec3f axis, float&out lo, float&out hi)
{
	if (shape.vertices.size() == 0) { lo = 0.0f; hi = 0.0f; return; }
	lo = PhysDot(shape.vertices[0], axis);
	hi = lo;
	for (uint i = 1; i < shape.vertices.size(); i++)
	{
		float d = PhysDot(shape.vertices[i], axis);
		if (d < lo) lo = d;
		if (d > hi) hi = d;
	}
}

Vec3f PhysLocalCentroid(PhysicsConvexShape shape)
{
	Vec3f c = Vec3f_ZERO;
	for (uint i = 0; i < shape.vertices.size(); i++) c += shape.vertices[i];
	if (shape.vertices.size() > 0) c *= 1.0f / float(shape.vertices.size());
	return c;
}

void PhysGetFaceVertices(PhysicsConvexShape shape, Vec3f pos, Quaternion ori,
	int face, Vec3f[]&out poly)
{
	poly.resize(0);
	if (face < 0 || face >= int(shape.face_normals.size())) return;
	int first = shape.face_first[face];
	int last = shape.face_first[face + 1];
	for (int i = first; i < last; i++)
		poly.insertLast(pos + PhysRotate(ori, shape.vertices[shape.face_vertices[i]]));
}

// Sutherland-Hodgman clip of a convex face polygon to one side plane of the
// reference face. The winding is preserved, so edge loop order still matters.
void PhysClipPolygon(Vec3f[]&inout poly, Vec3f plane_point, Vec3f inward)
{
	if (poly.size() == 0) return;
	g_phys_narrowphase.clip_result.resize(0);
	Vec3f prev = poly[poly.size() - 1];
	float dprev = PhysDot(prev - plane_point, inward);
	for (uint i = 0; i < poly.size(); i++)
	{
		Vec3f cur = poly[i];
		float dcur = PhysDot(cur - plane_point, inward);
		if (dcur >= 0.0f)
		{
			if (dprev < 0.0f)
			{
				float t = dprev / (dprev - dcur);
				g_phys_narrowphase.clip_result.insertLast(prev + (cur - prev) * t);
			}
			g_phys_narrowphase.clip_result.insertLast(cur);
		}
		else if (dprev >= 0.0f)
		{
			float t = dprev / (dprev - dcur);
			g_phys_narrowphase.clip_result.insertLast(prev + (cur - prev) * t);
		}
		prev = cur;
		dprev = dcur;
	}
	poly.resize(g_phys_narrowphase.clip_result.size());
	for (uint i = 0; i < g_phys_narrowphase.clip_result.size(); i++) poly[i] = g_phys_narrowphase.clip_result[i];
}

// Closest pair of points on two finite segments. An edge-edge separating axis
// is perpendicular to both edges, so these are the actual opposing points on
// that axis rather than whichever endpoint happened to win the support query.
void PhysClosestPointsOnSegments(Vec3f p1, Vec3f p2, Vec3f q1, Vec3f q2,
	Vec3f&out point_a, Vec3f&out point_b)
{
	Vec3f d1 = p2 - p1;
	Vec3f d2 = q2 - q1;
	Vec3f r = p1 - q1;
	float a = PhysDot(d1, d1);
	float e = PhysDot(d2, d2);
	float f = PhysDot(d2, r);
	float s = 0.0f;
	float t = 0.0f;
	const float epsilon = 0.00000001f;
	if (a <= epsilon && e <= epsilon)
	{
		point_a = p1;
		point_b = q1;
		return;
	}
	if (a <= epsilon)
	{
		s = 0.0f;
		t = Maths::Clamp(f / e, 0.0f, 1.0f);
	}
	else
	{
		float c = PhysDot(d1, r);
		if (e <= epsilon)
		{
			t = 0.0f;
			s = Maths::Clamp(-c / a, 0.0f, 1.0f);
		}
		else
		{
			float b = PhysDot(d1, d2);
			float denominator = a * e - b * b;
			if (denominator <= epsilon * a * e)
			{
				// Parallel segments have no unique closest pair along their
				// shared span. Pick the midpoint of the overlapping projected
				// interval, or the nearer endpoint when they are disjoint.
				// This keeps the anchor away from an arbitrary segment end.
				float sa = PhysDot(q1 - p1, d1) / a;
				float sb = PhysDot(q2 - p1, d1) / a;
				float lo = Maths::Min(sa, sb);
				float hi = Maths::Max(sa, sb);
				if (hi < 0.0f) s = 0.0f;
				else if (lo > 1.0f) s = 1.0f;
				else s = Maths::Clamp((Maths::Max(lo, 0.0f) + Maths::Min(hi, 1.0f)) * 0.5f, 0.0f, 1.0f);
				t = Maths::Clamp(PhysDot(p1 + d1 * s - q1, d2) / e, 0.0f, 1.0f);
			}
			else
			{
				s = Maths::Clamp((b * f - c * e) / denominator, 0.0f, 1.0f);
				t = (b * s + f) / e;
				if (t < 0.0f)
				{
					t = 0.0f;
					s = Maths::Clamp(-c / a, 0.0f, 1.0f);
				}
				else if (t > 1.0f)
				{
					t = 1.0f;
					s = Maths::Clamp((b - c) / a, 0.0f, 1.0f);
				}
			}
		}
	}
	point_a = p1 + d1 * s;
	point_b = q1 + d2 * t;
}

// Normal is oriented from A toward B. penetration > 0 is overlap, negative is
// a speculative gap and positive values beyond the margin are still returned.
// Returns false when the gap is larger than the requested margin.
bool PhysCollideConvex(PhysicsConvexShape a, Vec3f pa, Quaternion qa,
	PhysicsConvexShape b, Vec3f pb, Quaternion qb, float margin, PhysicsManifold@ result)
{
	result.separated = true;
	result.points.resize(0);
	result.feature_ids.resize(0);
	result.normals.resize(0);
	result.depths.resize(0);
	if (a.vertices.size() == 0 || b.vertices.size() == 0) return false;

	Vec3f ca = pa + PhysRotate(qa, PhysLocalCentroid(a));
	Vec3f cb = pb + PhysRotate(qb, PhysLocalCentroid(b));
	Vec3f center_delta = cb - ca;

	g_phys_narrowphase.wa.resize(a.vertices.size());
	g_phys_narrowphase.wb.resize(b.vertices.size());
	Vec3f[]@ wa = @g_phys_narrowphase.wa;
	Vec3f[]@ wb = @g_phys_narrowphase.wb;
	for (uint i = 0; i < wa.size(); i++) wa[i] = pa + PhysRotate(qa, a.vertices[i]);
	for (uint i = 0; i < wb.size(); i++) wb[i] = pb + PhysRotate(qb, b.vertices[i]);

	float best_overlap = 1.0e30f;
	float best_adjusted = 1.0e30f;
	Vec3f best_axis = Vec3f(0.0f, 1.0f, 0.0f);
	int best_face = 0; // 1 = a, 2 = b, 0 = edge
	int best_face_index = -1;
	int best_edge_a = -1;
	int best_edge_b = -1;
	bool found = false;

	// Once a separating axis has been projected, repeating the same direction
	// cannot produce a different interval. Cuboid hulls have only three unique
	// edge directions, so this avoids dozens of duplicate edge cross products.
	Vec3f[]@ tested_axes = @g_phys_narrowphase.tested_axes;
	tested_axes.resize(0);
	// Face normals of A.
	for (uint f = 0; f < a.face_normals.size(); f++)
	{
		Vec3f n = PhysRotate(qa, a.face_normals[f]);
		tested_axes.insertLast(n);
		float lo = 1.0e30f; float hi = -1.0e30f;
		for (uint i = 0; i < wa.size(); i++) { float d = PhysDot(wa[i], n); if (d < lo) lo = d; if (d > hi) hi = d; }
		float lo2 = 1.0e30f; float hi2 = -1.0e30f;
		for (uint i = 0; i < wb.size(); i++) { float d = PhysDot(wb[i], n); if (d < lo2) lo2 = d; if (d > hi2) hi2 = d; }
		float overlap = Maths::Min(hi - lo2, hi2 - lo);
		if (overlap < -margin) return false;
		// A reference face has to face the other body. Letting a back face win
		// gives a plausible depth but an unusable polygon for clipping.
		if (PhysDot(n, center_delta) >= 0.0f && overlap < best_adjusted - 0.00001f)
		{
			best_adjusted = overlap;
			best_overlap = overlap;
			best_axis = n;
			best_face = 1;
			best_face_index = int(f);
			found = true;
		}
	}
	// Face normals of B.
	for (uint f = 0; f < b.face_normals.size(); f++)
	{
		Vec3f n = PhysRotate(qb, b.face_normals[f]);
		tested_axes.insertLast(n);
		float lo = 1.0e30f; float hi = -1.0e30f;
		for (uint i = 0; i < wa.size(); i++) { float d = PhysDot(wa[i], n); if (d < lo) lo = d; if (d > hi) hi = d; }
		float lo2 = 1.0e30f; float hi2 = -1.0e30f;
		for (uint i = 0; i < wb.size(); i++) { float d = PhysDot(wb[i], n); if (d < lo2) lo2 = d; if (d > hi2) hi2 = d; }
		float overlap = Maths::Min(hi - lo2, hi2 - lo);
		if (overlap < -margin) return false;
		if (PhysDot(n, center_delta) <= 0.0f && overlap < best_adjusted - 0.00001f)
		{
			best_adjusted = overlap;
			best_overlap = overlap;
			// B's outward normal faces A, so flip it for the A -> B normal.
			best_axis = n * -1.0f;
			best_face = 2;
			best_face_index = int(f);
			found = true;
		}
	}
	// Edge-edge separating axes. A small preference for face contacts avoids
	// flipping between nearly equal axes at a flush face; the actual depth is
	// retained for the solver.
	for (uint ea = 0; ea < a.edge_a.size(); ea++)
	{
		Vec3f ea0 = wa[a.edge_a[ea]];
		Vec3f ea1 = wa[a.edge_b[ea]];
		Vec3f da = ea1 - ea0;
		for (uint eb = 0; eb < b.edge_a.size(); eb++)
		{
			Vec3f eb0 = wb[b.edge_a[eb]];
			Vec3f eb1 = wb[b.edge_b[eb]];
			Vec3f db = eb1 - eb0;
			Vec3f n = PhysCross(da, db);
			float len2 = n.SquaredLength();
			if (len2 < 0.00000001f) continue;
			n *= 1.0f / Maths::Sqrt(len2);
			bool already_tested = false;
			for (uint t = 0; t < tested_axes.size(); t++)
			{
				float d = PhysDot(n, tested_axes[t]);
				if (d > 0.999999f || d < -0.999999f) { already_tested = true; break; }
			}
			if (already_tested) continue;
			tested_axes.insertLast(n);
			float lo = 1.0e30f; float hi = -1.0e30f;
			for (uint i = 0; i < wa.size(); i++) { float d = PhysDot(wa[i], n); if (d < lo) lo = d; if (d > hi) hi = d; }
			float lo2 = 1.0e30f; float hi2 = -1.0e30f;
			for (uint i = 0; i < wb.size(); i++) { float d = PhysDot(wb[i], n); if (d < lo2) lo2 = d; if (d > hi2) hi2 = d; }
			float overlap = Maths::Min(hi - lo2, hi2 - lo);
			if (overlap < -margin) return false;
			float adjusted = overlap + 0.001f;
			if (PhysDot(n, center_delta) < 0.0f) n *= -1.0f;
			if (adjusted < best_adjusted - 0.00001f)
			{
				best_adjusted = adjusted;
				best_overlap = overlap;
				best_axis = n;
				best_face = 0;
				best_face_index = -1;
				best_edge_a = int(ea);
				best_edge_b = int(eb);
				found = true;
			}
		}
	}
	if (!found) return false;

	result.normal = best_axis;
	result.penetration = best_overlap;
	result.separated = best_overlap < 0.0f;

	if (best_face == 1 || best_face == 2)
	{
		PhysicsConvexShape@ ref_shape = best_face == 1 ? a : b;
		PhysicsConvexShape@ inc_shape = best_face == 1 ? b : a;
		Vec3f ref_pos = best_face == 1 ? pa : pb;
		Vec3f inc_pos = best_face == 1 ? pb : pa;
		Quaternion ref_ori = best_face == 1 ? qa : qb;
		Quaternion inc_ori = best_face == 1 ? qb : qa;
		Vec3f ref_outward = best_face == 1 ? best_axis : best_axis * -1.0f;
		Vec3f inc_pos_ref = inc_pos;
		Quaternion inc_ori_ref = inc_ori;

		Vec3f[]@ ref_poly = @g_phys_narrowphase.ref_poly;
		PhysGetFaceVertices(ref_shape, ref_pos, ref_ori, best_face_index, ref_poly);
		if (ref_poly.size() < 3) return false;

		// The incident feature is the face on the other body looking most
		// directly into the reference face.
		int inc_face = -1;
		float most_opposed = 1.0e30f;
		for (uint f = 0; f < inc_shape.face_normals.size(); f++)
		{
			float d = PhysDot(PhysRotate(inc_ori, inc_shape.face_normals[f]), ref_outward);
			if (d < most_opposed) { most_opposed = d; inc_face = int(f); }
		}
		Vec3f[]@ incident = @g_phys_narrowphase.incident;
		PhysGetFaceVertices(inc_shape, inc_pos_ref, inc_ori_ref, inc_face, incident);
		if (incident.size() == 0) return false;

		Vec3f ref_vertex = ref_poly[0];
		for (uint i = 0; i < ref_poly.size() && incident.size() > 0; i++)
		{
			Vec3f edge = ref_poly[(i + 1) % ref_poly.size()] - ref_poly[i];
			Vec3f inward = PhysCross(ref_outward, edge);
			if (inward.SquaredLength() < 0.000000000001f) continue;
			PhysClipPolygon(incident, ref_poly[i], inward);
		}

		// Keep a fallback support point if an extremely thin or degenerate
		// reference face clips the incident polygon out entirely.
		if (incident.size() == 0)
		{
			Vec3f deepest = inc_pos_ref + PhysRotate(inc_ori_ref, inc_shape.vertices[0]);
			float deepest_d = PhysDot(deepest, ref_outward);
			for (uint i = 1; i < inc_shape.vertices.size(); i++)
			{
				Vec3f v = inc_pos_ref + PhysRotate(inc_ori_ref, inc_shape.vertices[i]);
				float d = PhysDot(v, ref_outward);
				if (d < deepest_d) { deepest = v; deepest_d = d; }
			}
			incident.insertLast(deepest);
		}

		float deepest = -1.0e30f;
		for (uint i = 0; i < incident.size() && result.points.size() < 8; i++)
		{
			Vec3f p = incident[i];
			float depth = PhysDot(ref_vertex - p, ref_outward);
			if (depth > deepest) deepest = depth;
			result.points.insertLast(p + ref_outward * (depth * 0.5f));
			result.feature_ids.insertLast(500000 + best_face * 100000 + best_face_index * 100 + int(i));
			result.normals.insertLast(best_axis);
			result.depths.insertLast(depth);
		}
		result.penetration = deepest;
		result.separated = deepest < 0.0f;
	}
	else
	{
		if (best_edge_a < 0 || best_edge_b < 0
			|| best_edge_a >= int(a.edge_a.size()) || best_edge_b >= int(b.edge_a.size())) return false;
		// A box has four parallel edges. All parallel pairs generate the same
		// axis, and the first pair that won the SAT loop need not be the pair
		// actually touching across that axis. Resolve the support edge on each
		// shape for the oriented axis: A's highest edge and B's lowest edge.
		int support_a = 0;
		float best_support_a = -1.0e30f;
		for (uint ea = 0; ea < a.edge_a.size(); ea++)
		{
			float d0 = PhysDot(wa[a.edge_a[ea]], best_axis);
			float d1 = PhysDot(wa[a.edge_b[ea]], best_axis);
			float low_end = Maths::Min(d0, d1);
			if (low_end > best_support_a)
			{
				best_support_a = low_end;
				support_a = int(ea);
			}
		}
		int support_b = 0;
		float best_support_b = 1.0e30f;
		for (uint eb = 0; eb < b.edge_a.size(); eb++)
		{
			float d0 = PhysDot(wb[b.edge_a[eb]], best_axis);
			float d1 = PhysDot(wb[b.edge_b[eb]], best_axis);
			float high_end = Maths::Max(d0, d1);
			if (high_end < best_support_b)
			{
				best_support_b = high_end;
				support_b = int(eb);
			}
		}
		Vec3f edge_point_a;
		Vec3f edge_point_b;
		PhysClosestPointsOnSegments(wa[a.edge_a[support_a]], wa[a.edge_b[support_a]],
			wb[b.edge_a[support_b]], wb[b.edge_b[support_b]], edge_point_a, edge_point_b);
		// The anchors describe the two surfaces, so use their midpoint as the
		// manifold point. Feature IDs depend only on the stable shape edge
		// indices, which lets a persistent crossing retain its warm impulse.
		result.points.insertLast((edge_point_a + edge_point_b) * 0.5f);
		// Keep edge IDs in a negative namespace so they cannot alias a face
		// feature ID or a mesh triangle's (triangle * 10007 + face point) ID.
		result.feature_ids.insertLast(-1000000 - support_a * int(b.edge_a.size() + 1) - support_b);
		result.normals.insertLast(best_axis);
		result.depths.insertLast(best_overlap);
	}
	return result.points.size() > 0;
}

// A moving, axis-aligned box against a static oriented convex shape. This is
// swept SAT for translation only. Unlike a binary-search "ray", it cannot
// tunnel through a zero-thickness triangle at any speed.
bool PhysSweepBoxConvex(Vec3f start, Vec3f displacement, Vec3f half_extents,
	PhysicsConvexShape b, Vec3f pb, Quaternion qb, float margin, PhysicsSweepResult@ result)
{
	result.hit = false;
	result.t = 1.0f;
	if (b.vertices.size() == 0) return false;

	// Starting overlap is resolved with the discrete minimum translation axis.
	// Reusing a box shape avoids collapsing down to a single swept axis.
	PhysicsBoxShape start_box;
	start_box.Build(half_extents);
	PhysicsManifold@ m = PhysicsManifold();
	if (PhysCollideConvex(start_box, start, Quaternion(0.0f, 0.0f, 0.0f, 1.0f), b, pb, qb, 0.00001f, m))
	{
		if (m.penetration > 0.00001f)
		{
			result.hit = true;
			result.t = 0.0f;
			result.normal = m.normal * -1.0f;
			return true;
		}
	}

	Vec3f center_b = pb + PhysRotate(qb, PhysLocalCentroid(b));
	Vec3f ax = Vec3f(1.0f, 0.0f, 0.0f);
	Vec3f ay = Vec3f(0.0f, 1.0f, 0.0f);
	Vec3f az = Vec3f(0.0f, 0.0f, 1.0f);
	PhysicsSweepClip clip;

	// World axes. The moving box's projection interval is center(t) +/- ext.
	for (int axis_index = 0; axis_index < 3; axis_index++)
	{
		Vec3f n = ax;
		if (axis_index == 1) n = ay;
		if (axis_index == 2) n = az;
		float ext = dot_half(n, half_extents);
		float blo = 1.0e30f; float bhi = -1.0e30f;
		for (uint i = 0; i < b.vertices.size(); i++)
		{
			Vec3f v = pb + PhysRotate(qb, b.vertices[i]);
			float d = PhysDot(v, n);
			if (d < blo) blo = d;
			if (d > bhi) bhi = d;
		}
		float a0 = PhysDot(start, n);
		float vn = PhysDot(displacement, n);
		if (!PhysSweepAxis(a0, vn, ext, blo, bhi, n, clip)) return false;
	}
	// Face normals of B.
	for (uint f = 0; f < b.face_normals.size(); f++)
	{
		Vec3f n = PhysRotate(qb, b.face_normals[f]);
		float ext = dot_half(n, half_extents);
		float blo = 1.0e30f; float bhi = -1.0e30f;
		for (uint i = 0; i < b.vertices.size(); i++)
		{
			Vec3f v = pb + PhysRotate(qb, b.vertices[i]);
			float d = PhysDot(v, n);
			if (d < blo) blo = d;
			if (d > bhi) bhi = d;
		}
		float a0 = PhysDot(start, n);
		float vn = PhysDot(displacement, n);
		if (!PhysSweepAxis(a0, vn, ext, blo, bhi, n, clip)) return false;
	}
	// B edge crossed with the three box axes.
	for (uint e = 0; e < b.edge_a.size(); e++)
	{
		Vec3f p0 = pb + PhysRotate(qb, b.vertices[b.edge_a[e]]);
		Vec3f p1 = pb + PhysRotate(qb, b.vertices[b.edge_b[e]]);
		Vec3f edge = p1 - p0;
		for (int axis_index = 0; axis_index < 3; axis_index++)
		{
			Vec3f a = ax;
			if (axis_index == 1) a = ay;
			if (axis_index == 2) a = az;
			Vec3f n = PhysCross(a, edge);
			float len2 = n.SquaredLength();
			if (len2 < 0.00000001f) continue;
			n *= 1.0f / Maths::Sqrt(len2);
			float ext = dot_half(n, half_extents);
			float blo = 1.0e30f; float bhi = -1.0e30f;
			for (uint i = 0; i < b.vertices.size(); i++)
			{
				Vec3f v = pb + PhysRotate(qb, b.vertices[i]);
				float d = PhysDot(v, n);
				if (d < blo) blo = d;
				if (d > bhi) bhi = d;
			}
			float a0 = PhysDot(start, n);
			float vn = PhysDot(displacement, n);
			if (!PhysSweepAxis(a0, vn, ext, blo, bhi, n, clip)) return false;
		}
	}
	if (!clip.got_axis || clip.enter > clip.leave + 0.00001f) return false;
	if (clip.enter < 0.0f) clip.enter = 0.0f;
	if (clip.enter > 1.0f) return false;
	result.hit = true;
	result.t = clip.enter;
	result.normal = clip.normal;
	return true;
}

float dot_half(Vec3f n, Vec3f half)
{
	return Maths::Abs(n.x) * half.x + Maths::Abs(n.y) * half.y + Maths::Abs(n.z) * half.z;
}

bool PhysSweepAxis(float a0, float vn, float ext, float blo, float bhi,
	Vec3f n, PhysicsSweepClip@ clip)
{
	float low = blo - ext;
	float high = bhi + ext;
	float t1; float t2;
	if (Maths::Abs(vn) < 0.0000000001f)
	{
		if (a0 < low - 0.000001f || a0 > high + 0.000001f) return false;
		return true;
	}
	if (vn > 0.0f)
	{
		t1 = (low - a0) / vn;
		t2 = (high - a0) / vn;
	}
	else
	{
		t1 = (high - a0) / vn;
		t2 = (low - a0) / vn;
	}
	if (t2 < clip.leave) clip.leave = t2;
	Vec3f candidate = -n;
	if (vn < 0.0f) candidate = n; // entering from the +n side
	if (t1 > clip.enter + 0.0000001f || (!clip.got_axis && t1 >= clip.enter - 0.0000001f))
	{
		if (t1 > clip.enter) clip.enter = t1;
		clip.normal = candidate;
		clip.got_axis = true;
	}
	else if (t1 >= clip.enter - 0.0000001f && clip.got_axis && t1 >= 0.0f)
	{
		// A top support wins an exact box/terrain corner tie.
		if (candidate.y > clip.normal.y + 0.000001f) clip.normal = candidate;
	}
	// leave is the minimum exit time, not the maximum entry time.
	return true;
}


// Fixed-step 3D physics primitives: static AABB colliders, collision layers,
// broadphase queries, ray/sweep tests and a small character mover.
//
// Boxes are sorted by their minimum X coordinate. Queries use that ordering as
// a sweep-and-prune broadphase, then run exact tests only on candidates. This
// is deliberately simple but keeps physics queries independent from game code.

const u16 PHYS_LAYER_WORLD   = 1;
const u16 PHYS_LAYER_ACTOR   = 2;
const u16 PHYS_LAYER_TRIGGER = 4;
const u16 PHYS_LAYER_ALL     = 0xFFFF;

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
	private PhysicsBody@[] bodies;
	private int next_id = 1;
	Vec3f gravity = Vec3f(0.0f, -25.0f, 0.0f);

	void Clear()
	{
		boxes.resize(0);
		bodies.resize(0);
		next_id = 1;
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
				body.half_extents, dt, body.mask);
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
		return entry.id;
	}

	bool RemoveBox(int id)
	{
		for (uint i = 0; i < boxes.size(); i++)
		{
			if (boxes[i].id == id)
			{
				boxes.removeAt(i);
				return true;
			}
		}
		return false;
	}

	uint BoxCount() const { return boxes.size(); }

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

	private bool LayerMatches(const PhysicsBox@ entry, u16 mask) const
	{
		return (entry.layer & mask) != 0;
	}

	private bool BoundsOverlap(AABB a, AABB b) const
	{
		return a.min.x <= b.max.x && a.max.x >= b.min.x
			&& a.min.y <= b.max.y && a.max.y >= b.min.y
			&& a.min.z <= b.max.z && a.max.z >= b.min.z;
	}

	// Cheap point test for hitscan/projectile collision against the same world
	// the character controller uses.
	bool PointBlocked(Vec3f point, u16 layer_mask = PHYS_LAYER_ALL)
	{
		if (point.y <= 0.0f && (layer_mask & PHYS_LAYER_WORLD) != 0)
			return true;

		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
			if (!LayerMatches(entry, layer_mask)) continue;
			if (entry.box.min.x > point.x) break;
			AABB box = entry.box;
			if (point.x >= box.min.x && point.x <= box.max.x
				&& point.y >= box.min.y && point.y <= box.max.y
				&& point.z >= box.min.z && point.z <= box.max.z)
				return true;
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

		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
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

		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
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
		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
			if (entry.box.min.x > bounds.max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			if (BoundsOverlap(entry.box, bounds))
				results.insertLast(entry.id);
		}
		return results;
	}

	bool OverlapAABB(AABB bounds, int&out box_id,
		u16 layer_mask = PHYS_LAYER_ALL)
	{
		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
			if (entry.box.min.x > bounds.max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			if (BoundsOverlap(entry.box, bounds))
			{
				box_id = entry.id;
				return true;
			}
		}
		box_id = -1;
		return false;
	}

	// Integrates velocity and resolves against static boxes in two phases:
	// vertical first, then horizontal. Resolving the axes separately keeps a
	// character standing on one box from being pushed inside a neighbouring
	// box when the two boxes share an edge.
	PhysicsMoveResult MoveActor(Vec3f position, Vec3f velocity,
		Vec3f half_extents, float dt, u16 layer_mask = PHYS_LAYER_ALL)
	{
		PhysicsMoveResult result;
		result.position = position;
		result.velocity = velocity;
		result.grounded = false;

		// ---- vertical ------------------------------------------------------
		float start_y = position.y;
		result.position.y = start_y + velocity.y * dt;

		if (result.position.y - half_extents.y < 0.0f
			&& (layer_mask & PHYS_LAYER_WORLD) != 0)
		{
			result.position.y = half_extents.y;
			if (result.velocity.y < 0.0f) result.velocity.y = 0.0f;
			result.grounded = true;
		}

		Vec3f probe_min = result.position - half_extents;
		Vec3f probe_max = result.position + half_extents;

		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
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

		for (uint i = 0; i < boxes.size(); i++)
		{
			PhysicsBox@ entry = boxes[i];
			if (entry.box.min.x > probe_max.x) break;
			if (!LayerMatches(entry, layer_mask)) continue;
			AABB box = entry.box;
			if (box.max.x < probe_min.x) continue;

			Vec3f pmin = result.position - half_extents;
			Vec3f pmax = result.position + half_extents;

			float oy = Maths::Min(pmax.y, box.max.y) - Maths::Max(pmin.y, box.min.y);
			// A body resting exactly on top of a box can produce a tiny
			// floating-point overlap; never treat that as a side collision.
			if (oy <= 0.001f) continue;
			float ox = Maths::Min(pmax.x, box.max.x) - Maths::Max(pmin.x, box.min.x);
			if (ox <= 0.0f) continue;
			float oz = Maths::Min(pmax.z, box.max.z) - Maths::Max(pmin.z, box.min.z);
			if (oz <= 0.0f) continue;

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

		return result;
	}
};

PhysicsWorld@ g_physics;

PhysicsWorld@ GetPhysics()
{
	if (g_physics is null) @g_physics = PhysicsWorld();
	return g_physics;
}

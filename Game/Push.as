// An entity becomes pushable by implementing this interface. Pushable entities
// only expose the physics body that may receive a push; hit selection and
// response belong to the game systems below, not to individual entity types.
interface Pushable
{
	PhysicsBody@ GetPushBody();
}

// One shared game-level strength: a hit gives a mass-1 body 4 m/s along the
// shot, while heavier dynamic bodies receive the same impulse and move less.
const float PHYSICS_PUSH_IMPULSE = 4.0f;

bool CanPushPhysicsBody(PhysicsBody@ body)
{
	return body !is null && body.IsValid() && body.IsDynamic()
		&& body.IsEnabled() && body.mass > 0.0f;
}

// Swept hit test against the body's actual collider geometry. The physics
// world applies each collider's local pose and shape routine, so rotated
// boxes reject empty corners and compound, hull and mesh bodies are exact.
bool RaycastPushableBody(PhysicsBody@ body, Vec3f start, Vec3f end,
	float&out hit_t)
{
	hit_t = 2.0f;
	if (body is null || !body.IsValid()) return false;
	PhysicsHit@ hit = body.GetWorld().RaycastBody(body, start, end);
	if (hit is null || !hit.hit) return false;
	hit_t = hit.t;
	return true;
}

// Apply one central impulse in the given direction. Only the opt-in body
// contract matters here: rotation-locked bodies take the linear kick, while
// unlocked rigid bodies wake and receive the same linear kick through the
// shared physics facade.
bool PushPhysicsBody(PhysicsBody@ body, Vec3f direction)
{
	if (!CanPushPhysicsBody(body)) return false;
	if (!PhysFiniteVec(direction)) return false;
	float length = direction.Length();
	if (!(length > 0.000001f) || !PhysFinite(length)) return false;
	Vec3f impulse = direction * (PHYSICS_PUSH_IMPULSE / length);
	if (!PhysFiniteVec(impulse)) return false;
	body.grounded = false;
	body.ApplyImpulse(impulse, body.position);
	return true;
}

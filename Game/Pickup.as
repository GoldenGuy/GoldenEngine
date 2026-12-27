// An entity becomes pickupable by implementing this interface. The player owns
// all selection, carrying and release behavior; pickupable entities only expose
// the physics body that should follow the player.
interface Pickupable
{
	PhysicsBody@ GetPickupBody();
}

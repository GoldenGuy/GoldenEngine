// Dynamic bounding-volume hierarchy for broadphase, ray and overlap queries.
// Slots are dense collider indices owned by PhysicsWorld. Removing a proxy
// frees its leaf; inserting reuses the leaf and balances the tree locally.

class PhysicsTreeNode
{
	AABB box;
	int parent = -1;
	int left = -1;
	int right = -1;
	int height = 0;
	int slot = -1;
	bool IsLeaf() const { return left < 0; }
};

class PhysicsDynamicTree
{
	PhysicsTreeNode@[] nodes;
	int[] free_nodes;
	int[] node_for_slot;
	private int[] query_stack_;
	int root = -1;
	int count = 0;

	PhysicsDynamicTree()
	{
		root = -1;
		count = 0;
	}

	void Clear()
	{
		nodes.resize(0);
		free_nodes.resize(0);
		node_for_slot.resize(0);
		root = -1;
		count = 0;
	}

	void EnsureSlot(int slot)
	{
		while (node_for_slot.size() <= slot) node_for_slot.insertLast(-1);
	}

	int AllocateNode()
	{
		int index;
		if (free_nodes.size() > 0)
		{
			index = free_nodes[free_nodes.size() - 1];
			free_nodes.resize(free_nodes.size() - 1);
			nodes[index].box = AABB(Vec3f_ZERO, Vec3f_ZERO);
			nodes[index].parent = -1;
			nodes[index].left = -1;
			nodes[index].right = -1;
			nodes[index].height = 0;
			nodes[index].slot = -1;
		}
		else
		{
			index = int(nodes.size());
			nodes.insertLast(PhysicsTreeNode());
		}
		count++;
		return index;
	}

	void FreeNode(int index)
	{
		nodes[index].parent = -1;
		nodes[index].left = -1;
		nodes[index].right = -1;
		nodes[index].slot = -1;
		free_nodes.insertLast(index);
		count--;
	}

	int NodeForSlot(int slot) const
	{
		if (slot < 0 || slot >= int(node_for_slot.size())) return -1;
		return node_for_slot[slot];
	}

	void RemoveSlot(int slot)
	{
		if (slot < 0 || slot >= int(node_for_slot.size())) return;
		int leaf = node_for_slot[slot];
		node_for_slot[slot] = -1;
		if (leaf < 0) return;
		RemoveLeaf(leaf);
		FreeNode(leaf);
	}

	void UpdateSlot(int slot, const AABB&in box)
	{
		EnsureSlot(slot);
		// Keep the leaf while the body stays inside its fat proxy. Rebuilding a
		// leaf for tiny movements used to churn and rebalance the whole tree.
		int existing = node_for_slot[slot];
		if (existing >= 0)
		{
			if (nodes[existing].box.min.x <= box.min.x && nodes[existing].box.min.y <= box.min.y
				&& nodes[existing].box.min.z <= box.min.z && nodes[existing].box.max.x >= box.max.x
				&& nodes[existing].box.max.y >= box.max.y && nodes[existing].box.max.z >= box.max.z)
				return;
		}
		RemoveSlot(slot);
		int leaf = AllocateNode();
		nodes[leaf].box = box;
		nodes[leaf].slot = slot;
		node_for_slot[slot] = leaf;
		InsertLeaf(leaf);
	}

	void InsertLeaf(int leaf)
	{
		if (root < 0)
		{
			root = leaf;
			nodes[leaf].parent = -1;
			return;
		}
		Vec3f lo = nodes[leaf].box.min;
		Vec3f hi = nodes[leaf].box.max;
		int index = root;
		while (!nodes[index].IsLeaf())
		{
			int left = nodes[index].left;
			int right = nodes[index].right;
			float area = Perimeter(nodes[index].box);
			AABB combined = PhysUnion(nodes[index].box, nodes[leaf].box);
			float combined_area = Perimeter(combined);
			float cost = 2.0f * combined_area;
			float inheritance = 2.0f * (combined_area - area);
			float cost_left;
			if (nodes[left].IsLeaf()) cost_left = Perimeter(PhysUnion(nodes[left].box, nodes[leaf].box)) + inheritance;
			else cost_left = Perimeter(PhysUnion(nodes[left].box, nodes[leaf].box)) - Perimeter(nodes[left].box) + inheritance;
			float cost_right;
			if (nodes[right].IsLeaf()) cost_right = Perimeter(PhysUnion(nodes[right].box, nodes[leaf].box)) + inheritance;
			else cost_right = Perimeter(PhysUnion(nodes[right].box, nodes[leaf].box)) - Perimeter(nodes[right].box) + inheritance;
			if (cost < cost_left && cost < cost_right) break;
			if (cost_left < cost_right) index = left;
			else index = right;
		}
		int sibling = index;
		int old_parent = nodes[sibling].parent;
		int new_parent = AllocateNode();
		nodes[new_parent].parent = old_parent;
		nodes[new_parent].box = PhysUnion(nodes[sibling].box, nodes[leaf].box);
		nodes[new_parent].height = nodes[sibling].height + 1;
		nodes[new_parent].slot = -1;
		nodes[new_parent].left = sibling;
		nodes[new_parent].right = leaf;
		nodes[sibling].parent = new_parent;
		nodes[leaf].parent = new_parent;
		if (old_parent < 0) root = new_parent;
		else
		{
			if (nodes[old_parent].left == sibling) nodes[old_parent].left = new_parent;
			else nodes[old_parent].right = new_parent;
			index = old_parent;
			while (index >= 0)
			{
				index = Balance(index);
				int l = nodes[index].left;
				int r = nodes[index].right;
				nodes[index].height = 1 + (nodes[l].height > nodes[r].height ? nodes[l].height : nodes[r].height);
				nodes[index].box = PhysUnion(nodes[l].box, nodes[r].box);
				index = nodes[index].parent;
			}
		}
	}

	void RemoveLeaf(int leaf)
	{
		if (leaf == root) { root = -1; return; }
		int parent = nodes[leaf].parent;
		int grand = nodes[parent].parent;
		int sibling = nodes[parent].left == leaf ? nodes[parent].right : nodes[parent].left;
		if (grand >= 0)
		{
			if (nodes[grand].left == parent) nodes[grand].left = sibling;
			else nodes[grand].right = sibling;
			nodes[sibling].parent = grand;
			FreeNode(parent);
			int index = grand;
			while (index >= 0)
			{
				index = Balance(index);
				int l = nodes[index].left;
				int r = nodes[index].right;
				nodes[index].height = 1 + (nodes[l].height > nodes[r].height ? nodes[l].height : nodes[r].height);
				nodes[index].box = PhysUnion(nodes[l].box, nodes[r].box);
				index = nodes[index].parent;
			}
		}
		else
		{
			root = sibling;
			nodes[sibling].parent = -1;
			FreeNode(parent);
		}
	}

	int Balance(int a)
	{
		if (a < 0 || nodes[a].IsLeaf()) return a;
		int b = nodes[a].left;
		int c = nodes[a].right;
		int balance = nodes[c].height - nodes[b].height;
		if (balance > 1)
		{
			int f = nodes[c].left;
			int g = nodes[c].right;
			nodes[c].left = a;
			nodes[c].parent = nodes[a].parent;
			nodes[a].parent = c;
			if (nodes[c].parent >= 0)
			{
				if (nodes[nodes[c].parent].left == a) nodes[nodes[c].parent].left = c;
				else nodes[nodes[c].parent].right = c;
			}
			else root = c;
			if (nodes[f].height > nodes[g].height)
			{
				nodes[c].right = f;
				nodes[a].right = g;
				nodes[g].parent = a;
				nodes[a].box = PhysUnion(nodes[b].box, nodes[g].box);
				nodes[c].box = PhysUnion(nodes[a].box, nodes[f].box);
				nodes[a].height = 1 + (nodes[b].height > nodes[g].height ? nodes[b].height : nodes[g].height);
				nodes[c].height = 1 + (nodes[a].height > nodes[f].height ? nodes[a].height : nodes[f].height);
			}
			else
			{
				nodes[c].right = g;
				nodes[a].right = f;
				nodes[f].parent = a;
				nodes[a].box = PhysUnion(nodes[b].box, nodes[f].box);
				nodes[c].box = PhysUnion(nodes[a].box, nodes[g].box);
				nodes[a].height = 1 + (nodes[b].height > nodes[f].height ? nodes[b].height : nodes[f].height);
				nodes[c].height = 1 + (nodes[a].height > nodes[g].height ? nodes[a].height : nodes[g].height);
			}
			return c;
		}
		if (balance < -1)
		{
			int d = nodes[b].left;
			int e = nodes[b].right;
			nodes[b].left = a;
			nodes[b].parent = nodes[a].parent;
			nodes[a].parent = b;
			if (nodes[b].parent >= 0)
			{
				if (nodes[nodes[b].parent].left == a) nodes[nodes[b].parent].left = b;
				else nodes[nodes[b].parent].right = b;
			}
			else root = b;
			if (nodes[d].height > nodes[e].height)
			{
				nodes[b].right = d;
				nodes[a].left = e;
				nodes[e].parent = a;
				nodes[a].box = PhysUnion(nodes[c].box, nodes[e].box);
				nodes[b].box = PhysUnion(nodes[a].box, nodes[d].box);
				nodes[a].height = 1 + (nodes[c].height > nodes[e].height ? nodes[c].height : nodes[e].height);
				nodes[b].height = 1 + (nodes[a].height > nodes[d].height ? nodes[a].height : nodes[d].height);
			}
			else
			{
				nodes[b].right = e;
				nodes[a].left = d;
				nodes[d].parent = a;
				nodes[a].box = PhysUnion(nodes[c].box, nodes[d].box);
				nodes[b].box = PhysUnion(nodes[a].box, nodes[e].box);
				nodes[a].height = 1 + (nodes[c].height > nodes[d].height ? nodes[c].height : nodes[d].height);
				nodes[b].height = 1 + (nodes[a].height > nodes[e].height ? nodes[a].height : nodes[e].height);
			}
			return b;
		}
		return a;
	}

	float Perimeter(const AABB&in b) const
	{
		Vec3f d = b.max - b.min;
		return d.x + d.y + d.z;
	}

	// Return every slot whose fat proxy overlaps the query. Results are unique.
	void QueryBox(const AABB&in box, int[]&out result)
	{
		result.resize(0);
		if (root < 0) return;
		query_stack_.resize(0);
		query_stack_.insertLast(root);
		while (query_stack_.size() > 0)
		{
			int index = query_stack_[query_stack_.size() - 1];
			query_stack_.resize(query_stack_.size() - 1);
			if (index < 0) continue;
			PhysicsTreeNode@ node = nodes[index];
			if (!PhysOverlapsAABB(node.box, box)) continue;
			if (node.IsLeaf()) result.insertLast(node.slot);
			else { query_stack_.insertLast(node.left); query_stack_.insertLast(node.right); }
		}
	}

	// Slots whose proxy overlaps the volume swept by an axis-aligned box.
	// The swept bounds are conservative; narrowphase performs the exact test.
	void QuerySweptBox(Vec3f start, Vec3f end, Vec3f half_extents, int[]&out result)
	{
		Vec3f lo = Vec3f(Maths::Min(start.x, end.x), Maths::Min(start.y, end.y), Maths::Min(start.z, end.z)) - half_extents;
		Vec3f hi = Vec3f(Maths::Max(start.x, end.x), Maths::Max(start.y, end.y), Maths::Max(start.z, end.z)) + half_extents;
		QueryBox(AABB(lo, hi), result);
	}

	// Compare the maintained hierarchy against its leaves. Used by self-tests
	// and by an optional debug overlay, not by the simulation each tick.
	bool Validate() const
	{
		if (root < 0) return count == 0;
		int[] stack;
		stack.insertLast(root);
		int visited = 0;
		while (stack.size() > 0)
		{
			int index = stack[stack.size() - 1];
			stack.resize(stack.size() - 1);
			if (index < 0 || index >= int(nodes.size())) return false;
			visited++;
			PhysicsTreeNode@ n = nodes[index];
			if (n.parent >= 0)
			{
				if (nodes[n.parent].left != index && nodes[n.parent].right != index) return false;
			}
			else if (index != root) return false;
			if (n.IsLeaf())
			{
				if (n.right >= 0 || n.slot < 0 || n.height != 0) return false;
				if (node_for_slot.size() <= n.slot || node_for_slot[n.slot] != index) return false;
			}
			else
			{
				if (n.right < 0 || nodes[n.left].parent != index || nodes[n.right].parent != index) return false;
				if (n.height != 1 + Maths::Max(nodes[n.left].height, nodes[n.right].height)) return false;
				AABB both = PhysUnion(nodes[n.left].box, nodes[n.right].box);
				if (both.min.x != n.box.min.x || both.min.y != n.box.min.y || both.min.z != n.box.min.z
					|| both.max.x != n.box.max.x || both.max.y != n.box.max.y || both.max.z != n.box.max.z) return false;
				stack.insertLast(n.left);
				stack.insertLast(n.right);
			}
		}
		return visited == count && count == 2 * (visitedLeaves()) - 1;
	}

	int visitedLeaves() const
	{
		int leaves = 0;
		for (uint i = 0; i < node_for_slot.size(); i++) if (node_for_slot[i] >= 0) leaves++;
		return leaves;
	}
};

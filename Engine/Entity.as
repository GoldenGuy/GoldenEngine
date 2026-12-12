
// Entity base, registry and manager.
//
// Server side owns the authoritative entity list; client side owns replicas.
// Entity ids are dense: 0 is "no id", 0xFFFF is reserved.

class Entity
{
	u16 id = 0;
	u16 type = 0;
	u16 owner_netid = GE_NULL_ID;
	bool dead = false;
	bool predicted = false; // client: locally simulated, snapshots are skipped
	bool local_owner_predicted = false; // client: this type is predicted by its owner

	u32 prev_tick = 0;
	u32 curr_tick = 0;
	bool has_interp = false;

	NetVec3@ position;
	NetVec3@ rotation;
	NetVec3@ scale;
	NetString@ display_name;
	NetField@[] fields;

	Vec3f interp_from_position;
	Vec3f interp_from_rotation;
	Vec3f interp_from_scale;

	Entity()
	{
		interp_from_scale = Vec3f(1, 1, 1);
		@position = NetVec3("position"); AddField(position);
		@rotation = NetVec3("rotation"); AddField(rotation);
		@scale = NetVec3("scale"); scale.Set(Vec3f(1, 1, 1)); AddField(scale);
		@display_name = NetString("name"); AddField(display_name);
	}

	void AddField(NetField@ field)
	{
		if (field is null) return;
		if (fields.size() >= GE_MAX_FIELDS)
		{
			error("Entity has more than " + GE_MAX_FIELDS + " replicated fields");
			return;
		}
		field.slot = u8(fields.size());
		fields.push_back(field);
	}

	Vec3f GetPosition() { return position.Get(); }
	Vec3f GetRotation() { return rotation.Get(); }
	Vec3f GetScale()    { return scale.Get(); }
	string GetName()    { return display_name.Get(); }

	void SetPosition(Vec3f value) { position.Set(value); }
	void SetRotation(Vec3f value) { rotation.Set(value); }
	void SetScale(Vec3f value)    { scale.Set(value); }
	void SetName(const string&in value) { display_name.Set(value); }

	// Called on the server at the start of every simulation tick, before any
	// entity TickServer() runs. It snapshots the state that the renderer will
	// interpolate FROM during the next render frame.
	void BeginInterpolation()
	{
		interp_from_position = position.Get();
		interp_from_rotation = rotation.Get();
		interp_from_scale = scale.Get();
		has_interp = true;
	}

	// Client-side receive of one snapshot for this entity.
	void BeginSnapshot(u32 tick)
	{
		prev_tick = curr_tick;
		if (prev_tick == 0) prev_tick = tick - 1;
		curr_tick = tick;
		BeginInterpolation();
	}

	Vec3f GetRenderPosition(float render_tick)
	{
		if (!has_interp || curr_tick <= prev_tick) return position.Get();
		float alpha = (render_tick - float(prev_tick)) / float(curr_tick - prev_tick);
		return interp_from_position.Lerp(position.Get(), Clamp01(alpha));
	}

	Vec3f GetRenderRotation(float render_tick)
	{
		if (!has_interp || curr_tick <= prev_tick) return rotation.Get();
		float alpha = (render_tick - float(prev_tick)) / float(curr_tick - prev_tick);
		alpha = Clamp01(alpha);
		Vec3f a = interp_from_rotation;
		Vec3f b = rotation.Get();
		return Vec3f(a.x, LerpAngleDeg(a.y, b.y, alpha), a.z);
	}

	Vec3f GetRenderScale(float render_tick)
	{
		if (!has_interp || curr_tick <= prev_tick) return scale.Get();
		float alpha = (render_tick - float(prev_tick)) / float(curr_tick - prev_tick);
		return interp_from_scale.Lerp(scale.Get(), Clamp01(alpha));
	}

	bool IsDirty()
	{
		for (uint i = 0; i < fields.size(); i++)
			if (fields[i].dirty) return true;
		return false;
	}

	void ClearDirty()
	{
		for (uint i = 0; i < fields.size(); i++)
			fields[i].ClearDirty();
	}

	uint SchemaHash()
	{
		uint hash = uint(2166136261); // FNV offset
		for (uint i = 0; i < fields.size(); i++)
		{
			hash = HashCombine(hash, uint(fields[i].type));
			hash = HashCombine(hash, HashString(fields[i].name));
		}
		return HashCombine(hash, uint(fields.size()));
	}

	void WriteMask(CBitStream@ stream, u32 mask_lo, u32 mask_hi)
	{
		stream.write_u32(mask_lo);
		stream.write_u32(mask_hi);
	}

	void WriteBaseline(CBitStream@ stream)
	{
		stream.write_u16(id);
		stream.write_u16(type);
		stream.write_u16(owner_netid);
		for (uint i = 0; i < fields.size(); i++)
			fields[i].Write(stream);
	}

	void ReadBaseline(CBitStream@ stream, u32 tick)
	{
		for (uint i = 0; i < fields.size(); i++)
			fields[i].Read(stream);
		prev_tick = tick;
		curr_tick = tick;
		BeginInterpolation();
	}

	void WriteSnapshot(CBitStream@ stream)
	{
		u32 lo = 0;
		u32 hi = 0;
		for (uint i = 0; i < fields.size(); i++)
		{
			if (!fields[i].dirty) continue;
			if (i < 32) lo |= (uint(1) << i);
			else        hi |= (uint(1) << (i - 32));
		}

		stream.write_u16(id);
		stream.write_u16(type);
		stream.write_u16(owner_netid);
		WriteMask(stream, lo, hi);

		for (uint i = 0; i < fields.size(); i++)
			if (fields[i].dirty) fields[i].Write(stream);

		ClearDirty();
	}

	void ReadSnapshot(CBitStream@ stream, u32 lo, u32 hi, u32 tick)
	{
		// A newly spawned entity has no previous state. Capturing the default
		// zero transform here would make the first rendered frame interpolate
		// from the world origin; apply the first snapshot directly instead.
		bool first = (curr_tick == 0);
		prev_tick = curr_tick;
		if (prev_tick == 0) prev_tick = tick - 1;
		curr_tick = tick;
		if (!first) BeginInterpolation();

		for (uint i = 0; i < fields.size(); i++)
		{
			bool present = false;
			if (i < 32) present = (lo & (uint(1) << i)) != 0;
			else        present = (hi & (uint(1) << (i - 32))) != 0;
			if (present) fields[i].Read(stream);
		}

		if (first)
		{
			interp_from_position = position.Get();
			interp_from_rotation = rotation.Get();
			interp_from_scale = scale.Get();
			has_interp = true;
		}
	}

	// Consume a snapshot for an entity the client simulates itself. The bytes
	// must still be read so the next entity in the packet stays aligned.
	void ReadSnapshotSkipped(CBitStream@ stream, u32 lo, u32 hi)
	{
		for (uint i = 0; i < fields.size(); i++)
		{
			bool present = false;
			if (i < 32) present = (lo & (uint(1) << i)) != 0;
			else        present = (hi & (uint(1) << (i - 32))) != 0;
			if (present) fields[i].Skip(stream);
		}
	}

	// Server-side simulation. Client replicas do not call this.
	void TickServer() {}
	void Render(float render_tick) {}

	// Background entities (distant parallax/backdrops) render before the depth
	// buffer is cleared for world geometry.
	bool IsBackground() { return false; }
};

interface EntityFactory
{
	Entity@ Create(u16 type);
}

class EntityInfo
{
	u16 type = 0;
	string name;
	uint hash = 0;
};

class EntityRegistry
{
	EntityInfo@[] infos;

	void Clear() { infos.clear(); }

	u16 Register(u16 type, const string&in name, uint hash)
	{
		for (uint i = 0; i < infos.size(); i++)
			if (infos[i].type == type)
			{
				error("Duplicate entity type id: " + type);
				return type;
			}

		EntityInfo@ info = EntityInfo();
		info.type = type;
		info.name = name;
		info.hash = hash;
		infos.push_back(info);
		return type;
	}

	string GetName(u16 type)
	{
		for (uint i = 0; i < infos.size(); i++)
			if (infos[i].type == type) return infos[i].name;
		return "unknown";
	}

	uint GlobalSchemaHash()
	{
		uint hash = uint(2166136261);
		hash = HashCombine(hash, uint(GE_PROTOCOL_VERSION));
		hash = HashCombine(hash, uint(infos.size()));
		for (uint i = 0; i < infos.size(); i++)
		{
			hash = HashCombine(hash, uint(infos[i].type));
			hash = HashCombine(hash, HashString(infos[i].name));
			hash = HashCombine(hash, infos[i].hash);
		}
		return hash;
	}
};

class EntityManager
{
	private Entity@[] entities;
	private Entity@[] slots;
	private u16[] removed;
	private u16 next_id = 0;
	private u32 tick_counter = 0;
	private EntityFactory@ factory;
	private EntityRegistry@ registry;

	EntityManager() {}

	void Attach(EntityFactory@ _factory, EntityRegistry@ _registry)
	{
		@factory = _factory;
		@registry = _registry;
		Print("[GE] EntityManager.Attach factory=" + (factory is null ? "null" : "ok"), PrintColor::WHT);
		Reset();
	}

	EntityFactory@ GetFactory() { return factory; }

	void Reset()
	{
		entities.clear();
		slots.resize(uint(GE_MAX_ENTITIES));
		for (uint i = 0; i < slots.size(); i++) @slots[i] = null;
		removed.clear();
		next_id = 0;
		tick_counter = 0;
	}

	Entity@ Create(u16 type)
	{
		return CreateFrom(factory, type);
	}

	// Explicit factory handle: the client passes its live Game object here so
	// entity creation never depends on a stored handle's lifetime.
	Entity@ CreateFrom(EntityFactory@ source, u16 type)
	{
		if (source is null) return null;
		Entity@ created = source.Create(type);
		return created;
	}

	u16 NextId()
	{
		for (uint attempt = 0; attempt < GE_MAX_ENTITIES; attempt++)
		{
			next_id++;
			if (next_id == 0 || next_id == GE_NULL_ID || next_id >= GE_MAX_ENTITIES)
				next_id = 1;
			if (slots[next_id] is null) return next_id;
		}
		return 0;
	}

	void Add(Entity@ entity)
	{
		if (entity is null) return;
		if (entity.id == 0)
		{
			if (!isServer())
			{
				error("Client attempted to add an entity without an id");
				return;
			}
			entity.id = NextId();
		}
		if (entity.id == 0 || entity.id >= GE_MAX_ENTITIES)
		{
			error("Invalid entity id: " + entity.id);
			return;
		}
		if (slots[entity.id] !is null)
		{
			error("Entity id already exists: " + entity.id);
			return;
		}

		@slots[entity.id] = entity;
		entities.push_back(entity);
	}

	void Remove(u16 id)
	{
		if (id == 0 || id >= GE_MAX_ENTITIES) return;
		Entity@ entity = slots[id];
		if (entity is null) return;

		@slots[id] = null;
		for (uint i = 0; i < entities.size(); i++)
		{
			if (entities[i] is entity)
			{
				entities.removeAt(i);
				break;
			}
		}
		entity.dead = true;
		if (isServer()) removed.push_back(id);
	}

	Entity@ Get(u16 id)
	{
		if (id == 0 || id >= GE_MAX_ENTITIES) return null;
		return slots[id];
	}

	bool Exists(u16 id) { return Get(id) !is null; }

	Entity@ GetPlayerEntity(u16 netid)
	{
		for (uint i = 0; i < entities.size(); i++)
			if (entities[i].owner_netid == netid) return entities[i];
		return null;
	}

	Entity@[]@ GetAll() { return entities; }

	Entity@ GetFirstOfType(u16 type)
	{
		for (uint i = 0; i < entities.size(); i++)
			if (entities[i].type == type) return entities[i];
		return null;
	}

	u32 GetTick() { return tick_counter; }

	void BeginServerTick()
	{
		tick_counter++;
		for (uint i = 0; i < entities.size(); i++)
		{
			Entity@ entity = entities[i];
			entity.prev_tick = tick_counter - 1;
			entity.curr_tick = tick_counter;
			entity.BeginInterpolation();
		}
	}

	void Tick()
	{
		for (int i = 0; i < int(entities.size()); i++)
		{
			Entity@ entity = entities[i];
			if (entity.dead)
			{
				Remove(entity.id);
				i--;
				continue;
			}
			entity.TickServer();
		}
	}

	void RenderBackground(float render_tick)
	{
		for (uint i = 0; i < entities.size(); i++)
			if (entities[i].IsBackground()) entities[i].Render(render_tick);
	}

	void Render(float render_tick)
	{
		for (uint i = 0; i < entities.size(); i++)
			if (!entities[i].IsBackground()) entities[i].Render(render_tick);
	}

	// ---------------------------------------------------------------- server

	void WriteBaselineChunk(CBitStream@ stream, uint start, uint count)
	{
		stream.write_u16(u16(start));
		stream.write_u16(u16(count));
		for (uint i = 0; i < count; i++)
		{
			Entity@ entity = entities[start + i];
			entity.WriteBaseline(stream);
		}
	}

	void WriteSnapshot(CBitStream@ stream)
	{
		stream.write_u16(u16(removed.size()));
		for (uint i = 0; i < removed.size(); i++)
			stream.write_u16(removed[i]);
		removed.clear();

		u16 count = 0;
		for (uint i = 0; i < entities.size(); i++)
		{
			if (!entities[i].IsDirty()) continue;
			count++;
			if (count >= GE_SNAPSHOT_CHUNK) break;
		}

		stream.write_u16(count);
		u16 written = 0;
		for (uint i = 0; i < entities.size() && written < count; i++)
		{
			if (!entities[i].IsDirty()) continue;
			entities[i].WriteSnapshot(stream);
			written++;
		}
	}

	// ---------------------------------------------------------------- client

	void ReadBaselineChunk(CBitStream@ stream, u32 tick, EntityFactory@ source)
	{
		u16 start = stream.read_u16();
		u16 count = stream.read_u16();
		for (uint i = 0; i < count; i++)
		{
			u16 id = stream.read_u16();
			u16 type = stream.read_u16();
			u16 owner = stream.read_u16();

			Entity@ entity = Get(id);
			if (entity is null)
			{
				entity = CreateFrom(source, type);
				if (entity is null)
				{
					error("Unknown entity type in baseline: " + type);
					continue;
				}
				entity.id = id;
				entity.type = type;
				entity.owner_netid = owner;
				Add(entity);
			}
			entity.ReadBaseline(stream, tick);
		}
	}

	void ReadSnapshot(CBitStream@ stream, u32 tick, EntityFactory@ source)
	{
		u16 remove_count = stream.read_u16();
		for (uint i = 0; i < remove_count; i++)
			Remove(stream.read_u16());

		u16 count = stream.read_u16();
		for (uint i = 0; i < count; i++)
		{
			u16 id = stream.read_u16();
			u16 type = stream.read_u16();
			u16 owner = stream.read_u16();
			u32 lo = stream.read_u32();
			u32 hi = stream.read_u32();

			Entity@ entity = Get(id);
			if (entity is null)
			{
				entity = CreateFrom(source, type);
				if (entity is null)
				{
					error("Unknown entity type in snapshot: " + type);
					return;
				}
				entity.id = id;
				entity.type = type;
				Add(entity);
			}
			entity.owner_netid = owner;
			entity.ReadSnapshot(stream, lo, hi, tick);
		}
	}
};

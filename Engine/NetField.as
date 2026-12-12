
// Typed replicated entity fields. Values are written through CBitStream, so the
// wire format is independent of struct layout and always explicit.

namespace NetFieldType
{
	enum Type
	{
		boolean = 1,
		u8      = 2,
		u16     = 3,
		u32     = 4,
		f32     = 5,
		vec3    = 6,
		string  = 7
	}
}

class NetField
{
	string name;
	u8 type = 0;
	u8 slot = 0;
	bool dirty = false;

	NetField() {}

	void MarkDirty() { dirty = true; }
	void ClearDirty() { dirty = false; }

	// Overridden by the typed children.
	void Write(CBitStream@ stream) {}
	void Read(CBitStream@ stream) {}
	void Skip(CBitStream@ stream) {}
};

class NetBool : NetField
{
	bool value = false;

	NetBool(const string&in _name)
	{
		name = _name;
		type = NetFieldType::boolean;
	}

	bool Get() const { return value; }
	void Set(bool v)
	{
		if (value == v) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_bool(value); }
	void Read(CBitStream@ stream)  { value = stream.read_bool(); }
	void Skip(CBitStream@ stream)  { stream.read_bool(); }
};

class NetU8 : NetField
{
	u8 value = 0;

	NetU8(const string&in _name)
	{
		name = _name;
		type = NetFieldType::u8;
	}

	u8 Get() const { return value; }
	void Set(u8 v)
	{
		if (value == v) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_u8(value); }
	void Read(CBitStream@ stream)  { value = stream.read_u8(); }
	void Skip(CBitStream@ stream)  { stream.read_u8(); }
};

class NetU16 : NetField
{
	u16 value = 0;

	NetU16(const string&in _name)
	{
		name = _name;
		type = NetFieldType::u16;
	}

	u16 Get() const { return value; }
	void Set(u16 v)
	{
		if (value == v) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_u16(value); }
	void Read(CBitStream@ stream)  { value = stream.read_u16(); }
	void Skip(CBitStream@ stream)  { stream.read_u16(); }
};

class NetU32 : NetField
{
	u32 value = 0;

	NetU32(const string&in _name)
	{
		name = _name;
		type = NetFieldType::u32;
	}

	u32 Get() const { return value; }
	void Set(u32 v)
	{
		if (value == v) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_u32(value); }
	void Read(CBitStream@ stream)  { value = stream.read_u32(); }
	void Skip(CBitStream@ stream)  { stream.read_u32(); }
};

class NetF32 : NetField
{
	float value = 0.0f;

	NetF32(const string&in _name)
	{
		name = _name;
		type = NetFieldType::f32;
	}

	float Get() const { return value; }
	void Set(float v)
	{
		if (value == v) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_f32(value); }
	void Read(CBitStream@ stream)  { value = stream.read_f32(); }
	void Skip(CBitStream@ stream)  { stream.read_f32(); }
};

class NetVec3 : NetField
{
	Vec3f value;

	NetVec3(const string&in _name)
	{
		name = _name;
		type = NetFieldType::vec3;
	}

	Vec3f Get() const { return value; }
	void Set(Vec3f v)
	{
		if (value.x == v.x && value.y == v.y && value.z == v.z) return;
		value = v;
		MarkDirty();
	}

	void Write(CBitStream@ stream)
	{
		stream.write_f32(value.x);
		stream.write_f32(value.y);
		stream.write_f32(value.z);
	}

	void Read(CBitStream@ stream)
	{
		value.x = stream.read_f32();
		value.y = stream.read_f32();
		value.z = stream.read_f32();
	}

	void Skip(CBitStream@ stream)
	{
		stream.read_f32();
		stream.read_f32();
		stream.read_f32();
	}
};

class NetString : NetField
{
	string value;

	NetString(const string&in _name)
	{
		name = _name;
		type = NetFieldType::string;
	}

	string Get() const { return value; }
	void Set(const string&in v)
	{
		if (value == v) return;
		value = v.substr(0, 128);
		MarkDirty();
	}

	void Write(CBitStream@ stream) { stream.write_string(value); }
	void Read(CBitStream@ stream)  { value = stream.read_string(); }
	void Skip(CBitStream@ stream)  { stream.read_string(); }
};


// GoldenEngine wire protocol: shared constants, packet ids and the input state.

// Command ids are assigned by KAG's CRules; both contexts must register the
// same names in the same order and then use the returned ids.
class NetCommandIDs
{
	u8 hello = 0;
	u8 input = 0;
	u8 input_state = 0;
	u8 ack = 0;
	u8 welcome = 0;
	u8 baseline = 0;
	u8 baseline_done = 0;
	u8 snapshot = 0;
	u8 snapshot_ack = 0;
	u8 reject = 0;

	private u8 Get(CRules@ rules, const string&in name)
	{
		if (rules.hasCommandID(name)) return u8(rules.getCommandID(name));
		return u8(rules.addCommandID(name));
	}

	void Register(CRules@ rules)
	{
		hello         = Get(rules, "ge_hello");
		input         = Get(rules, "ge_input");
		input_state   = Get(rules, "ge_input_state");
		ack           = Get(rules, "ge_ack");
		welcome       = Get(rules, "ge_welcome");
		baseline      = Get(rules, "ge_baseline");
		baseline_done = Get(rules, "ge_baseline_done");
		snapshot      = Get(rules, "ge_snapshot");
		snapshot_ack  = Get(rules, "ge_snapshot_ack");
		reject        = Get(rules, "ge_reject");
	}
};

NetCommandIDs net_cmds;

const u8  GE_PROTOCOL_VERSION    = 10;
const u8  GE_SNAPSHOT_HZ         = 30;
const u32 GE_MAX_PACKET_BITS     = 30000;  // below the observed command limit
const u16 GE_NULL_ID             = 0xFFFF;
const u16 GE_MAX_ENTITIES        = 60000;
const u8  GE_BASELINE_CHUNK      = 24;     // entities per baseline packet
const u8  GE_SNAPSHOT_CHUNK      = 64;     // entities per snapshot before deferring
const u8  GE_MAX_FIELDS          = 64;
const u8  GE_ENTITY_NONE         = 255;

// Input bit flags.
namespace InputBit
{
	enum Bits
	{
		forward = 1,
		back    = 2,
		left    = 4,
		right   = 8,
		jump    = 16,
		sprint  = 32,
		fire1   = 64,
		fire2   = 128,
		interact = 256,
		noclip  = 512,
		descend = 1024
	}
}

class InputState
{
	float yaw = 0.0f;   // degrees
	float pitch = 0.0f; // degrees
	u16 bits = 0;
	u32 seq = 0;        // local prediction sequence; sent in the packet header

	void Clear()
	{
		yaw = 0.0f;
		pitch = 0.0f;
		bits = 0;
	}

	bool Has(u16 bit) const { return (bits & bit) != 0; }
	void Set(u16 bit, bool on)
	{
		if (on) bits |= bit;
		else    bits &= ~bit;
	}

	void Write(CBitStream@ stream)
	{
		stream.write_f32(yaw);
		stream.write_f32(pitch);
		stream.write_u16(bits);
	}

	bool Read(CBitStream@ stream)
	{
		if (!stream.saferead_f32(yaw)) return false;
		if (!stream.saferead_f32(pitch)) return false;
		if (!stream.saferead_u16(bits)) return false;
		return true;
	}
};

// A snapshot entity header, used by both sides.
class SnapshotHeader
{
	u16 id = 0;
	u16 type = 0;
	u16 owner = GE_NULL_ID;
	u32 mask_lo = 0;
	u32 mask_hi = 0;
};

// How many simulation ticks fit between snapshots for the current tick rate.
// The client's interpolation delay is exactly one snapshot interval, so the
// render clock lands on the previous snapshot when the next one is applied.
uint SnapshotIntervalTicks()
{
	uint ticks = uint(getTicksASecond());
	uint interval = ticks / GE_SNAPSHOT_HZ;
	return interval < 1 ? 1 : interval;
}

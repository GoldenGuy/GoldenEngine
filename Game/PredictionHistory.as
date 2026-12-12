
// Client-side input history used for prediction reconciliation. Kept separate
// from DemoGame so a different game can reuse it without the demo world.

class PredictionHistoryEntry
{
	u32 seq = 0;
	InputState input;
};

class PredictionHistory
{
	PredictionHistoryEntry@[] entries;
	u32 last_acked = 0;
	uint max_entries = 256;

	void Clear()
	{
		entries.clear();
		last_acked = 0;
	}

	void Push(InputState input)
	{
		PredictionHistoryEntry@ entry = PredictionHistoryEntry();
		entry.seq = input.seq;
		entry.input = input;
		entries.push_back(entry);
		while (entries.size() > max_entries)
			entries.removeAt(0);
	}

	// Returns true when this is a new acknowledgement. Entries the server has
	// already consumed are discarded; the caller replays what is left.
	bool Acknowledge(u32 seq)
	{
		if (seq == 0 || seq <= last_acked) return false;
		last_acked = seq;
		for (int i = 0; i < int(entries.size()); )
		{
			if (entries[i].seq <= seq) entries.removeAt(i);
			else i++;
		}
		return true;
	}

	uint Size() { return entries.size(); }
	PredictionHistoryEntry@ Get(uint index) { return entries[index]; }
};

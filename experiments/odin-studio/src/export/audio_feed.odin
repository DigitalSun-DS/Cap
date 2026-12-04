package export

// The audio feed splits arbitrary pipe chunks of interleaved s16le into whole
// sample frames and stamps every span from the cumulative sample count, so PTS
// cannot drift chunk by chunk.
Audio_Feed :: struct {
	frames:    i64,
	carry:     [AUDIO_PCM_BYTES_PER_FRAME]u8,
	carry_len: int,
}

Audio_Span :: struct {
	pcm: []u8,
	pts: i64,
	dur: i64,
}

audio_pts :: proc(frames: i64) -> i64 {
	return frames * 10_000_000 / i64(AUDIO_PCM_RATE)
}

// Splits one pipe chunk into whole sample frames. `merged` must hold at least
// AUDIO_PCM_BYTES_PER_FRAME bytes and owns the pcm of a span that completes the
// carry; the other span points into `chunk`.
audio_feed_chunk :: proc(
	feed: ^Audio_Feed,
	chunk: []u8,
	merged: []u8,
) -> (
	spans: [2]Audio_Span,
	count: int,
) {
	if len(chunk) == 0 {
		return
	}
	rest := chunk
	if feed.carry_len > 0 {
		need := AUDIO_PCM_BYTES_PER_FRAME - feed.carry_len
		take := min(need, len(rest))
		copy(feed.carry[feed.carry_len:], rest[:take])
		feed.carry_len += take
		rest = rest[take:]
		if feed.carry_len < AUDIO_PCM_BYTES_PER_FRAME {
			return
		}
		copy(merged[:AUDIO_PCM_BYTES_PER_FRAME], feed.carry[:])
		spans[count] = audio_span(feed, merged[:AUDIO_PCM_BYTES_PER_FRAME])
		count += 1
		feed.carry_len = 0
	}
	whole := len(rest) - len(rest) % AUDIO_PCM_BYTES_PER_FRAME
	if whole > 0 {
		spans[count] = audio_span(feed, rest[:whole])
		count += 1
	}
	if tail := len(rest) - whole; tail > 0 {
		copy(feed.carry[:tail], rest[whole:])
		feed.carry_len = tail
	}
	return
}

// The padded final frame of a stream whose last chunk split a sample frame.
audio_feed_flush :: proc(feed: ^Audio_Feed) -> (span: Audio_Span, ok: bool) {
	if feed.carry_len == 0 {
		return {}, false
	}
	for index in feed.carry_len ..< AUDIO_PCM_BYTES_PER_FRAME {
		feed.carry[index] = 0
	}
	span = audio_span(feed, feed.carry[:])
	feed.carry_len = 0
	return span, true
}

@(private="package")
audio_span :: proc(feed: ^Audio_Feed, pcm: []u8) -> Audio_Span {
	frames := i64(len(pcm) / AUDIO_PCM_BYTES_PER_FRAME)
	start := audio_pts(feed.frames)
	feed.frames += frames
	return {pcm = pcm, pts = start, dur = audio_pts(feed.frames) - start}
}

package proxy_gpu

PROXY_BITRATE_MIN :: u32(2_000_000)
PROXY_BITRATE_MAX :: u32(120_000_000)

proxy_bitrate :: proc(width, height: int, fps_n, fps_d: u32) -> u32 {
	if width <= 0 || height <= 0 || fps_n == 0 || fps_d == 0 {
		return PROXY_BITRATE_MIN
	}
	value := u64(width) * u64(height) * u64(fps_n) / (u64(fps_d) * 4)
	if value < u64(PROXY_BITRATE_MIN) {
		return PROXY_BITRATE_MIN
	}
	if value > u64(PROXY_BITRATE_MAX) {
		return PROXY_BITRATE_MAX
	}
	return u32(value)
}

package recorder

import "core:os"

put_tag :: proc(buf: []u8, offset: int, tag: string) {
	for i in 0 ..< 4 {
		buf[offset + i] = tag[i]
	}
}

put_u16 :: proc(buf: []u8, offset: int, value: u16) {
	buf[offset + 0] = u8(value & 0xff)
	buf[offset + 1] = u8(value >> 8)
}

put_u32 :: proc(buf: []u8, offset: int, value: u32) {
	buf[offset + 0] = u8(value & 0xff)
	buf[offset + 1] = u8((value >> 8) & 0xff)
	buf[offset + 2] = u8((value >> 16) & 0xff)
	buf[offset + 3] = u8((value >> 24) & 0xff)
}

write_wav :: proc(path: string, samples: []i16) -> os.Error {
	data_size := len(samples) * 2
	buf := make([]u8, 44 + data_size)
	defer delete(buf)

	put_tag(buf, 0, "RIFF")
	put_u32(buf, 4, u32(36 + data_size))
	put_tag(buf, 8, "WAVE")
	put_tag(buf, 12, "fmt ")
	put_u32(buf, 16, 16)
	put_u16(buf, 20, 1)
	put_u16(buf, 22, AUDIO_CHANNELS)
	put_u32(buf, 24, AUDIO_SAMPLE_RATE)
	put_u32(buf, 28, AUDIO_SAMPLE_RATE * AUDIO_CHANNELS * 2)
	put_u16(buf, 32, AUDIO_CHANNELS * 2)
	put_u16(buf, 34, 16)
	put_tag(buf, 36, "data")
	put_u32(buf, 40, u32(data_size))

	for sample, i in samples {
		v := u16(sample)
		offset := 44 + i * 2
		buf[offset + 0] = u8(v & 0xff)
		buf[offset + 1] = u8(v >> 8)
	}

	return os.write_entire_file_or_err(path, buf)
}

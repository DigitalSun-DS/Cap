package wav

import "core:os/os2"

SUITE_PATH :: "src/recorder/wav"

HEADER_SIZE :: 44
PATCH_AFTER_FRAMES :: 65536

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

get_u32le :: proc(buf: []u8, offset: int) -> u32 {
	return u32(buf[offset]) |
		u32(buf[offset + 1]) << 8 |
		u32(buf[offset + 2]) << 16 |
		u32(buf[offset + 3]) << 24
}

wav_header :: proc(buf: []u8, channels: u16, sample_rate: u32, data_size: int) {
	put_tag(buf, 0, "RIFF")
	put_u32(buf, 4, u32(36 + data_size))
	put_tag(buf, 8, "WAVE")
	put_tag(buf, 12, "fmt ")
	put_u32(buf, 16, 16)
	put_u16(buf, 20, 1)
	put_u16(buf, 22, channels)
	put_u32(buf, 24, sample_rate)
	put_u32(buf, 28, sample_rate * u32(channels) * 2)
	put_u16(buf, 32, channels * 2)
	put_u16(buf, 34, 16)
	put_tag(buf, 36, "data")
	put_u32(buf, 40, u32(data_size))
}

write_wav :: proc(path: string, samples: []i16, channels: u16, sample_rate: u32) -> os2.Error {
	data_size := len(samples) * 2
	buf := make([]u8, HEADER_SIZE + data_size)
	defer delete(buf)

	wav_header(buf, channels, sample_rate, data_size)
	copy(buf[HEADER_SIZE:], (cast([^]u8)raw_data(samples))[:data_size])

	return os2.write_entire_file(path, buf)
}

Stream_Writer :: struct {
	file:        ^os2.File,
	channels:    u16,
	sample_rate: u32,
	frames:      u64,
	since_patch: u64,
	failed:      bool,
}

stream_patch_header :: proc(writer: ^Stream_Writer) -> os2.Error {
	buf: [HEADER_SIZE]u8
	data_size := int(writer.frames) * int(writer.channels) * 2
	wav_header(buf[:], writer.channels, writer.sample_rate, data_size)
	if _, err := os2.seek(writer.file, 0, .Start); err != nil {
		return err
	}
	written := 0
	for written < HEADER_SIZE {
		n, err := os2.write(writer.file, buf[written:])
		if err != nil {
			return err
		}
		if n <= 0 {
			return os2.Error(os2.General_Error.Invalid_File)
		}
		written += n
	}
	if _, err := os2.seek(writer.file, 0, .End); err != nil {
		return err
	}
	return nil
}

stream_open :: proc(path: string, channels: u16, sample_rate: u32) -> (writer: Stream_Writer, err: os2.Error) {
	file, open_err := os2.open(path, {.Write, .Create, .Trunc})
	if open_err != nil {
		return {}, open_err
	}
	writer = Stream_Writer{file = file, channels = channels, sample_rate = sample_rate}
	if patch_err := stream_patch_header(&writer); patch_err != nil {
		_ = os2.close(file)
		return {}, patch_err
	}
	return writer, nil
}

stream_write :: proc(writer: ^Stream_Writer, samples: []i16) -> bool {
	if writer.failed || writer.file == nil || writer.channels == 0 {
		return false
	}
	data := (cast([^]u8)raw_data(samples))[:len(samples) * 2]
	written := 0
	for written < len(data) {
		n, err := os2.write(writer.file, data[written:])
		if err != nil || n <= 0 {
			writer.failed = true
			return false
		}
		written += n
	}
	chunk_frames := u64(len(samples) / int(writer.channels))
	writer.frames += chunk_frames
	writer.since_patch += chunk_frames
	if writer.since_patch >= PATCH_AFTER_FRAMES {
		if patch_err := stream_patch_header(writer); patch_err != nil {
			writer.failed = true
			return false
		}
		writer.since_patch = 0
	}
	return true
}

stream_close :: proc(writer: ^Stream_Writer) -> bool {
	if writer.file == nil {
		writer^ = {}
		return true
	}
	ok := stream_patch_header(writer) == nil
	_ = os2.close(writer.file)
	writer^ = {}
	return ok
}

read_i16_file :: proc(path: string) -> (samples: []i16, ok: bool) {
	file, open_err := os2.open(path, {.Read})
	if open_err != nil {
		return nil, false
	}
	defer os2.close(file)
	size, seek_err := os2.seek(file, 0, .End)
	if seek_err != nil || size < HEADER_SIZE {
		return nil, false
	}
	if _, err := os2.seek(file, 0, .Start); err != nil {
		return nil, false
	}
	header: [HEADER_SIZE]u8
	header_read := 0
	for header_read < HEADER_SIZE {
		n, err := os2.read(file, header[header_read:])
		if err != nil || n <= 0 {
			return nil, false
		}
		header_read += n
	}
	channels := u16(header[22]) | u16(header[23]) << 8
	bits := u16(header[34]) | u16(header[35]) << 8
	if string(header[0:4]) != "RIFF" ||
	   string(header[8:12]) != "WAVE" ||
	   string(header[36:40]) != "data" ||
	   channels < 1 ||
	   channels > 2 ||
	   bits != 16 ||
	   get_u32le(header[:], 24) == 0 {
		return nil, false
	}
	count := int(size - HEADER_SIZE) / 2
	samples = make([]i16, count)
	if count == 0 {
		return samples, true
	}
	data := (cast([^]u8)raw_data(samples))[:count * 2]
	read := 0
	for read < len(data) {
		n, err := os2.read(file, data[read:])
		if err != nil || n <= 0 {
			delete(samples)
			return nil, false
		}
		read += n
	}
	return samples, true
}

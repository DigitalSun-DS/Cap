package mf

import "core:fmt"
import "core:time"

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"

foreign import mfreadwrite "system:mfreadwrite.lib"

IMFSinkWriter :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFSinkWriter_VTable,
}
IMFSinkWriter_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	AddStream:           proc "system" (this: ^IMFSinkWriter, target: ^IMFMediaType, index: ^u32) -> HRESULT,
	SetInputMediaType:   proc "system" (this: ^IMFSinkWriter, index: u32, input: ^IMFMediaType, parameters: ^IMFAttributes) -> HRESULT,
	BeginWriting:        proc "system" (this: ^IMFSinkWriter) -> HRESULT,
	WriteSample:         proc "system" (this: ^IMFSinkWriter, index: u32, sample: ^IMFSample) -> HRESULT,
	SendStreamTick:      proc "system" (this: ^IMFSinkWriter, index: u32, timestamp: i64) -> HRESULT,
	PlaceMarker:         proc "system" (this: ^IMFSinkWriter, index: u32, marker_context: rawptr) -> HRESULT,
	NotifyEndOfSegment:  proc "system" (this: ^IMFSinkWriter, index: u32) -> HRESULT,
	Flush:               proc "system" (this: ^IMFSinkWriter, index: u32) -> HRESULT,
	Finalize:            proc "system" (this: ^IMFSinkWriter) -> HRESULT,
	GetServiceForStream: proc "system" (this: ^IMFSinkWriter, index: u32, service: ^GUID, riid: ^GUID, out: ^rawptr) -> HRESULT,
	GetStatistics:       proc "system" (this: ^IMFSinkWriter, index: u32, stats: rawptr) -> HRESULT,
}

@(default_calling_convention = "system")
foreign mfreadwrite {
	MFCreateSinkWriterFromURL :: proc(url: win32.LPCWSTR, stream: rawptr, attributes: ^IMFAttributes, writer: ^^IMFSinkWriter) -> HRESULT ---
}

MFMediaType_Audio := GUID{0x73647561, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFAudioFormat_PCM := GUID{0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFAudioFormat_AAC := GUID{0x00001610, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MF_SINK_WRITER_D3D_MANAGER := GUID{0xEC822DA2, 0xE1E9, 0x4B29, {0xA0, 0xD8, 0x56, 0x3C, 0x71, 0x9F, 0x52, 0x69}}
MF_SINK_WRITER_DISABLE_THROTTLING := GUID{0x08B845D8, 0x2B74, 0x4AFE, {0x9D, 0x53, 0xBE, 0x16, 0xD2, 0xD5, 0xAE, 0x4F}}

// Matches MF_SINK_WRITER_STATISTICS in mfreadwrite.h.
MF_Sink_Writer_Statistics :: struct {
	cb:                                 u32,
	llLastTimestampReceived:            i64,
	llLastTimestampEncoded:             i64,
	llLastTimestampProcessed:           i64,
	llLastStreamTickReceived:           i64,
	llLastSinkSampleRequest:            i64,
	qwNumSamplesReceived:               u64,
	qwNumSamplesEncoded:                u64,
	qwNumSamplesProcessed:              u64,
	qwNumStreamTicksReceived:           u64,
	dwByteCountQueued:                  u32,
	qwByteCountProcessed:               u64,
	dwNumOutstandingSinkSampleRequests: u32,
	dwAverageSampleRateReceived:        u32,
	dwAverageSampleRateEncoded:         u32,
	dwAverageSampleRateProcessed:       u32,
}
MF_MT_AUDIO_BLOCK_ALIGNMENT := GUID{0x322DE230, 0x9EEB, 0x43BD, {0xAB, 0x7A, 0xFF, 0x41, 0x22, 0x51, 0x54, 0x1D}}
MF_MT_AUDIO_NUM_CHANNELS := GUID{0x37E48BF5, 0x645E, 0x4C5B, {0x89, 0xDE, 0xAD, 0xA9, 0xE2, 0x9B, 0x69, 0x6A}}
MF_MT_AUDIO_SAMPLES_PER_SECOND := GUID{0x5FAEEAE7, 0x0290, 0x4C31, {0x9E, 0x8A, 0xC5, 0x34, 0xF6, 0x8D, 0x9D, 0xBA}}
MF_MT_AUDIO_BITS_PER_SAMPLE := GUID{0xF2DEB57F, 0x40FA, 0x4764, {0xAA, 0x33, 0xED, 0x4F, 0x2D, 0x1F, 0xF6, 0x69}}
MF_MT_AUDIO_AVG_BYTES_PER_SECOND := GUID{0x1AAB75C8, 0xCFEF, 0x451C, {0xAB, 0x95, 0xAC, 0x03, 0x4B, 0x8E, 0x17, 0x31}}
MF_MT_AAC_PAYLOAD_TYPE := GUID{0xBFBABE79, 0x7434, 0x4D1C, {0x94, 0xF0, 0x72, 0xA3, 0xB9, 0xE1, 0x71, 0x88}}
MF_MT_AAC_AUDIO_PROFILE_LEVEL_INDICATION := GUID{0x7632F0E6, 0x9538, 0x4D61, {0xAC, 0xDA, 0xEA, 0x29, 0xC8, 0xC1, 0x44, 0x56}}

aac_lc_profile :: u32(0x29)
audio_rate_hz :: u32(48_000)
audio_channels :: u32(2)
audio_bits :: u32(16)

Writer :: struct {
	writer:         ^IMFSinkWriter,
	video_index:    u32,
	audio_index:    u32,
	has_audio:      bool,
	width:          u32,
	height:         u32,
	fps_n:          u32,
	fps_d:          u32,
	frame_duration: i64,
}

writer_frame_duration :: proc(fps_n, fps_d: u32) -> i64 {
	if fps_n == 0 {
		return 0
	}
	return i64(10_000_000) * i64(fps_d) / i64(fps_n)
}

writer_open :: proc(
	w: ^Writer,
	path: string,
	width, height, fps_n, fps_d, bitrate: u32,
	with_audio: bool,
) -> (ok: bool, err: string) {
	return writer_open_gop(w, path, width, height, fps_n, fps_d, bitrate, with_audio, 0)
}

writer_open_all_intra :: proc(
	w: ^Writer,
	path: string,
	width, height, fps_n, fps_d, bitrate: u32,
	with_audio: bool,
) -> (ok: bool, err: string) {
	return writer_open_gop(w, path, width, height, fps_n, fps_d, bitrate, with_audio, 1)
}

writer_open_gop :: proc(
	w: ^Writer,
	path: string,
	width, height, fps_n, fps_d, bitrate: u32,
	with_audio: bool,
	gop_size: u32,
) -> (ok: bool, err: string) {
	attributes: ^IMFAttributes
	hr := MFCreateAttributes(&attributes, 4)
	if !succeeded(hr) || attributes == nil {
		return false, fmt.aprintf("MFCreateAttributes 0x%08x", u32(hr))
	}
	defer attributes->Release()
	if !succeeded(attributes->SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)) {
		return false, "SetUINT32(hardware transforms) failed"
	}
	// Throttling is disabled because the SinkWriter's throttle serializes the
	// audio stream (an export measured 292 s in audio writes against 4 s total).
	// Video backpressure is applied per frame in writer_write_video instead, so
	// the encoder never holds more NV12 ring textures than the ring has.
	if !succeeded(attributes->SetUINT32(&MF_SINK_WRITER_DISABLE_THROTTLING, 1)) {
		return false, "SetUINT32(disable throttling) failed"
	}
	manager := device_manager_handle()
	if manager == nil {
		return false, "the D3D11 device manager is not initialized"
	}
	hr = attributes->SetUnknown(&MF_SINK_WRITER_D3D_MANAGER, cast(^win32.IUnknown)manager)
	if !succeeded(hr) {
		return false, fmt.aprintf("SetUnknown(D3D manager) 0x%08x", u32(hr))
	}

	path_w := win32.utf8_to_utf16_alloc(path, context.allocator)
	defer delete(path_w)
	if len(path_w) == 0 {
		return false, "could not convert the path to UTF-16"
	}
	sink: ^IMFSinkWriter
	hr = MFCreateSinkWriterFromURL(win32.LPCWSTR(raw_data(path_w)), nil, attributes, &sink)
	if !succeeded(hr) || sink == nil {
		return false, fmt.aprintf("MFCreateSinkWriterFromURL 0x%08x", u32(hr))
	}
	w.writer = sink
	w.width = width
	w.height = height
	w.fps_n = fps_n
	w.fps_d = fps_d
	w.frame_duration = writer_frame_duration(fps_n, fps_d)

	output := video_media_type(&MFVideoFormat_H264, width, height, fps_n, fps_d, bitrate, H264_PROFILE_HIGH)
	if output == nil {
		writer_close(w)
		return false, "H.264 output type failed"
	}
	defer output->Release()
	if gop_size > 0 {
		hr = output->SetUINT32(&MF_MT_MAX_KEYFRAME_SPACING, gop_size)
		if !succeeded(hr) {
			writer_close(w)
			return false, fmt.aprintf("SetUINT32(MF_MT_MAX_KEYFRAME_SPACING GOP) 0x%08x", u32(hr))
		}
	}
	hr = sink->AddStream(output, &w.video_index)
	if !succeeded(hr) {
		writer_close(w)
		return false, fmt.aprintf("AddStream video 0x%08x", u32(hr))
	}
	input := video_media_type(&MFVideoFormat_NV12, width, height, fps_n, fps_d, 0, 0)
	if input == nil {
		writer_close(w)
		return false, "NV12 input type failed"
	}
	defer input->Release()
	enc_params: ^IMFAttributes
	defer if enc_params != nil {
		_ = enc_params->Release()
	}
	if gop_size > 0 {
		// There is no MF_MT_MPEG2_GOP_SIZE media-type attribute; the codec
		// property reaches the SinkWriter-owned encoder only as encoding
		// parameters on SetInputMediaType.
		hr = MFCreateAttributes(&enc_params, 1)
		if !succeeded(hr) || enc_params == nil {
			writer_close(w)
			return false, fmt.aprintf("MFCreateAttributes(encoder params) 0x%08x", u32(hr))
		}
		hr = enc_params->SetUINT32(&CODECAPI_AVEncMPVGOPSize, gop_size)
		if !succeeded(hr) {
			writer_close(w)
			return false, fmt.aprintf("SetUINT32(CODECAPI_AVEncMPVGOPSize) 0x%08x", u32(hr))
		}
	}
	hr = sink->SetInputMediaType(w.video_index, input, enc_params)
	if !succeeded(hr) {
		writer_close(w)
		return false, fmt.aprintf("SetInputMediaType NV12 0x%08x", u32(hr))
	}

	if with_audio {
		audio_ok, audio_err := writer_open_audio(w)
		if !audio_ok {
			writer_close(w)
			return false, audio_err
		}
	}

	hr = sink->BeginWriting()
	if !succeeded(hr) {
		writer_close(w)
		return false, fmt.aprintf("BeginWriting 0x%08x", u32(hr))
	}
	return true, ""
}

// An audio stream that was added but never got its PCM input type leaves an
// empty MP4 track, so every audio setup failure fails writer_open.
writer_open_audio :: proc(w: ^Writer) -> (ok: bool, err: string) {
	aac, aac_err := audio_media_type(&MFAudioFormat_AAC, true)
	if aac_err != "" {
		return false, fmt.aprintf("audio AAC output type: %s", aac_err)
	}
	defer aac->Release()
	if hr := w.writer->AddStream(aac, &w.audio_index); !succeeded(hr) {
		return false, fmt.aprintf("AddStream audio 0x%08x", u32(hr))
	}
	pcm, pcm_err := audio_media_type(&MFAudioFormat_PCM, false)
	if pcm_err != "" {
		return false, fmt.aprintf("audio PCM input type: %s", pcm_err)
	}
	defer pcm->Release()
	if hr := w.writer->SetInputMediaType(w.audio_index, pcm, nil); !succeeded(hr) {
		return false, fmt.aprintf("SetInputMediaType PCM 0x%08x", u32(hr))
	}
	w.has_audio = true
	return true, ""
}

audio_media_type_error :: proc(media_type: ^IMFMediaType, step: string, hr: HRESULT) -> (^IMFMediaType, string) {
	_ = media_type->Release()
	return nil, fmt.aprintf("%s 0x%08x", step, u32(hr))
}

audio_media_type :: proc(subtype: ^GUID, encoded: bool) -> (media_type: ^IMFMediaType, err: string) {
	if hr := MFCreateMediaType(&media_type); !succeeded(hr) || media_type == nil {
		return nil, fmt.aprintf("MFCreateMediaType(audio) 0x%08x", u32(hr))
	}
	if hr := media_type->SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Audio); !succeeded(hr) {
		return audio_media_type_error(media_type, "SetGUID(MF_MT_MAJOR_TYPE)", hr)
	}
	if hr := media_type->SetGUID(&MF_MT_SUBTYPE, subtype); !succeeded(hr) {
		return audio_media_type_error(media_type, "SetGUID(MF_MT_SUBTYPE)", hr)
	}
	if hr := media_type->SetUINT32(&MF_MT_AUDIO_NUM_CHANNELS, audio_channels); !succeeded(hr) {
		return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_NUM_CHANNELS)", hr)
	}
	if hr := media_type->SetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND, audio_rate_hz); !succeeded(hr) {
		return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND)", hr)
	}
	block_alignment := audio_channels * audio_bits / 8
	if encoded {
		if hr := media_type->SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 24_000); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND)", hr)
		}
		if hr := media_type->SetUINT32(&MF_MT_AAC_PAYLOAD_TYPE, 0); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AAC_PAYLOAD_TYPE)", hr)
		}
		if hr := media_type->SetUINT32(&MF_MT_AAC_AUDIO_PROFILE_LEVEL_INDICATION, aac_lc_profile); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AAC_AUDIO_PROFILE_LEVEL_INDICATION)", hr)
		}
	} else {
		if hr := media_type->SetUINT32(&MF_MT_AUDIO_BITS_PER_SAMPLE, audio_bits); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE)", hr)
		}
		if hr := media_type->SetUINT32(&MF_MT_AUDIO_BLOCK_ALIGNMENT, block_alignment); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT)", hr)
		}
		if hr := media_type->SetUINT32(&MF_MT_AUDIO_AVG_BYTES_PER_SECOND, audio_rate_hz * block_alignment); !succeeded(hr) {
			return audio_media_type_error(media_type, "SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND)", hr)
		}
	}
	return media_type, ""
}

writer_write_video :: proc(w: ^Writer, texture: ^d3d11.ITexture2D, pts, dur: i64) -> bool {
	if w.writer == nil || texture == nil {
		return false
	}
	sample, ok := dxgi_sample(texture, pts, dur)
	if !ok || sample == nil {
		return false
	}
	defer sample->Release()
	if !succeeded(w.writer->WriteSample(w.video_index, sample)) {
		return false
	}
	return writer_wait_video(w)
}

// The encoder keeps a submitted texture until it has encoded that sample. The
// NV12 ring hands textures out round-robin, so waiting while the encoder holds
// more than the ring covers is what keeps a texture from being overwritten
// before it is read.
writer_wait_video :: proc(w: ^Writer) -> bool {
	stats := MF_Sink_Writer_Statistics {
		cb = u32(size_of(MF_Sink_Writer_Statistics)),
	}
	for {
		if !succeeded(w.writer->GetStatistics(w.video_index, &stats)) {
			return true
		}
		received := stats.qwNumSamplesReceived
		encoded := stats.qwNumSamplesEncoded
		if received <= encoded || received - encoded < NV12_QUEUE_LIMIT {
			return true
		}
		time.sleep(time.Millisecond)
	}
}

writer_write_audio :: proc(w: ^Writer, pcm: []u8, pts, dur: i64) -> bool {
	if w.writer == nil || !w.has_audio || len(pcm) == 0 {
		return false
	}
	buffer: ^IMFMediaBuffer
	if !succeeded(MFCreateMemoryBuffer(u32(len(pcm)), &buffer)) || buffer == nil {
		return false
	}
	defer buffer->Release()
	locked: [^]u8
	max_length, current_length: u32
	if !succeeded(buffer->Lock(&locked, &max_length, &current_length)) {
		return false
	}
	copy(locked[:len(pcm)], pcm)
	_ = buffer->Unlock()
	if !succeeded(buffer->SetCurrentLength(u32(len(pcm)))) {
		return false
	}
	sample: ^IMFSample
	if !succeeded(MFCreateSample(&sample)) || sample == nil {
		return false
	}
	defer sample->Release()
	if !succeeded(sample->AddBuffer(buffer)) {
		return false
	}
	_ = sample->SetSampleTime(pts)
	_ = sample->SetSampleDuration(dur)
	return succeeded(w.writer->WriteSample(w.audio_index, sample))
}

writer_finalize :: proc(w: ^Writer) -> (ok: bool, err: string) {
	if w.writer == nil {
		return false, "the writer is not open"
	}
	hr := w.writer->Finalize()
	if !succeeded(hr) {
		return false, fmt.aprintf("Finalize 0x%08x", u32(hr))
	}
	return true, ""
}

writer_close :: proc(w: ^Writer) {
	if w.writer != nil {
		_ = w.writer->Release()
		w.writer = nil
	}
	w^ = {}
}

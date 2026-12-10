package mf

import "core:fmt"

import win32 "core:sys/windows"

IID_IMFTransform := GUID{0xBF94C121, 0x5B05, 0x4E6F, {0x80, 0x00, 0xBA, 0x59, 0x89, 0x61, 0x41, 0x4D}}
MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT := GUID{0x851745D5, 0xC3D6, 0x476D, {0x95, 0x27, 0x49, 0x8E, 0xF2, 0xD1, 0x0D, 0x18}}
MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT_PROGRESSIVE := GUID{0x0F5523A5, 0x1CB2, 0x47C5, {0xA5, 0x50, 0x2E, 0xEB, 0x84, 0xB4, 0xD1, 0x4A}}

// Only GetOutputStreamAttributes is called; the preceding pointer-sized
// entries keep that vtable slot exact.
IMFTransform :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFTransform_VTable,
}
IMFTransform_VTable :: struct {
	using IUnknown_VTable:   win32.IUnknown_VTable,
	GetStreamLimits:         rawptr,
	GetStreamCount:          rawptr,
	GetStreamIDs:            rawptr,
	GetInputStreamInfo:      rawptr,
	GetOutputStreamInfo:     rawptr,
	GetAttributes:           rawptr,
	GetInputStreamAttributes: rawptr,
	GetOutputStreamAttributes: proc "system" (
		this: ^IMFTransform,
		stream: u32,
		attributes: ^^IMFAttributes,
	) -> HRESULT,
}

decoder_sample_count :: proc(batch_limit: int) -> u32 {
	return u32(clamp(batch_limit + 4, 4, 32))
}

decoder_output_sample_count :: proc() -> u32 {
	return decoder_sample_count(copy_batch_limit)
}

// The decoder sizes its output surface ring from these stream attributes. A
// larger ring lets a retention batch hold its samples while the copies drain,
// instead of settling before every read.
request_decoder_output_samples :: proc(reader: ^IMFSourceReader, count: u32) {
	service: GUID
	iid := IID_IMFTransform
	raw: rawptr
	if !succeeded(reader->GetServiceForStream(MF_SOURCE_READER_FIRST_VIDEO_STREAM, &service, &iid, &raw)) ||
	   raw == nil {
		return
	}
	transform := cast(^IMFTransform)raw
	attributes: ^IMFAttributes
	if succeeded(transform->GetOutputStreamAttributes(0, &attributes)) && attributes != nil {
		set_count := attributes->SetUINT32(&MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT, count)
		set_progressive := attributes->SetUINT32(
			&MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT_PROGRESSIVE,
			count,
		)
		stored: u32
		if succeeded(
			attributes->GetUINT32(&MF_SA_MINIMUM_OUTPUT_SAMPLE_COUNT_PROGRESSIVE, &stored),
		) {
			// The read-back only proves the attribute store accepted the value,
			// not that the decoder allocated that many surfaces.
			fmt.eprintln("mf: decoder output samples requested", count, "stored", stored)
		}
		if !succeeded(set_count) || !succeeded(set_progressive) {
			fmt.eprintf(
				"mf: decoder output sample attributes rejected: 0x%08x 0x%08x\n",
				u32(set_count),
				u32(set_progressive),
			)
		}
		_ = attributes->Release()
	}
	_ = transform->Release()
}

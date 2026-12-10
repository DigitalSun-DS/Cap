package mf

import "core:fmt"
import "core:sync"
import "core:time"

import win32 "core:sys/windows"
import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

import "format"
import "keyframe"
import "window"

foreign import mfplat "system:mfplat.lib"
foreign import mfreadwrite "system:mfreadwrite.lib"

GUID :: win32.GUID
HRESULT :: win32.HRESULT

MF_VERSION :: u32(0x0002_0070)
MFSTARTUP_LITE :: u32(0x0001)

VT_I8 :: u16(20)
VT_UI8 :: u16(21)

MF_SOURCE_READER_ALL_STREAMS :: u32(0xFFFF_FFFE)
MF_SOURCE_READER_FIRST_VIDEO_STREAM :: u32(0xFFFF_FFFC)
MF_SOURCE_READER_MEDIASOURCE :: u32(0xFFFF_FFFF)

MF_SOURCE_READERF_ERROR :: u32(0x0000_0001)
MF_SOURCE_READERF_ENDOFSTREAM :: u32(0x0000_0002)
MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED :: u32(0x0000_0020)
MF_SOURCE_READERF_STREAMTICK :: u32(0x0000_0100)

FRAME_SEEK_THRESHOLD :: i64(20)
KEYFRAME_CAPACITY :: 4096
MF_E_INVALID_POSITION :: u32(0xC00D36E5)
RPC_E_CHANGED_MODE :: i32(-2147417850)

PROPVARIANT :: struct #align(8) {
	vt:          u16,
	wReserved1:  u16,
	wReserved2:  u16,
	wReserved3:  u16,
	value: struct #raw_union {
		hVal:  i64,
		uhVal: u64,
		pad:   [2]u64,
	},
}

IMFAttributes :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFAttributes_VTable,
}
IMFAttributes_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	GetItem:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^PROPVARIANT) -> HRESULT,
	GetItemType:        proc "system" (this: ^IMFAttributes, guid_key: ^GUID, item_type: ^u32) -> HRESULT,
	CompareItem:        proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^PROPVARIANT, result: ^win32.BOOL) -> HRESULT,
	Compare:            proc "system" (this: ^IMFAttributes, theirs: ^IMFAttributes, match_type: u32, result: ^win32.BOOL) -> HRESULT,
	GetUINT32:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^u32) -> HRESULT,
	GetUINT64:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^u64) -> HRESULT,
	GetDouble:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^f64) -> HRESULT,
	GetGUID:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^GUID) -> HRESULT,
	GetStringLength:    proc "system" (this: ^IMFAttributes, guid_key: ^GUID, length: ^u32) -> HRESULT,
	GetString:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: [^]u16, size: u32, length: ^u32) -> HRESULT,
	GetAllocatedString: proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^[^]u16, length: ^u32) -> HRESULT,
	GetBlobSize:        proc "system" (this: ^IMFAttributes, guid_key: ^GUID, size: ^u32) -> HRESULT,
	GetBlob:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, buf: [^]u8, size: u32, written: ^u32) -> HRESULT,
	GetAllocatedBlob:   proc "system" (this: ^IMFAttributes, guid_key: ^GUID, buf: ^[^]u8, size: ^u32) -> HRESULT,
	GetUnknown:         proc "system" (this: ^IMFAttributes, guid_key: ^GUID, riid: ^GUID, out: ^rawptr) -> HRESULT,
	SetItem:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^PROPVARIANT) -> HRESULT,
	DeleteItem:         proc "system" (this: ^IMFAttributes, guid_key: ^GUID) -> HRESULT,
	DeleteAllItems:     proc "system" (this: ^IMFAttributes) -> HRESULT,
	SetUINT32:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: u32) -> HRESULT,
	SetUINT64:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: u64) -> HRESULT,
	SetDouble:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: f64) -> HRESULT,
	SetGUID:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: ^GUID) -> HRESULT,
	SetString:          proc "system" (this: ^IMFAttributes, guid_key: ^GUID, value: win32.LPCWSTR) -> HRESULT,
	SetBlob:            proc "system" (this: ^IMFAttributes, guid_key: ^GUID, buf: [^]u8, size: u32) -> HRESULT,
	SetUnknown:         proc "system" (this: ^IMFAttributes, guid_key: ^GUID, unknown: ^win32.IUnknown) -> HRESULT,
	LockStore:          proc "system" (this: ^IMFAttributes) -> HRESULT,
	UnlockStore:        proc "system" (this: ^IMFAttributes) -> HRESULT,
	GetCount:           proc "system" (this: ^IMFAttributes, count: ^u32) -> HRESULT,
	GetItemByIndex:     proc "system" (this: ^IMFAttributes, index: u32, guid_key: ^GUID, value: ^PROPVARIANT) -> HRESULT,
	CopyAllItems:       proc "system" (this: ^IMFAttributes, dest: ^IMFAttributes) -> HRESULT,
}

IMFMediaType :: struct #raw_union {
	#subtype IMFAttributes: IMFAttributes,
	using vtbl: ^IMFMediaType_VTable,
}
IMFMediaType_VTable :: struct {
	using IMFAttributes_VTable: IMFAttributes_VTable,

	GetMajorType:       proc "system" (this: ^IMFMediaType, major_type: ^GUID) -> HRESULT,
	IsCompressedFormat: proc "system" (this: ^IMFMediaType, compressed: ^win32.BOOL) -> HRESULT,
	IsEqual:            proc "system" (this: ^IMFMediaType, other: ^IMFMediaType, flags: ^u32) -> HRESULT,
	GetRepresentation:  proc "system" (this: ^IMFMediaType, representation: GUID, out: ^rawptr) -> HRESULT,
	FreeRepresentation: proc "system" (this: ^IMFMediaType, representation: GUID, value: rawptr) -> HRESULT,
}

IMFMediaBuffer :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFMediaBuffer_VTable,
}
IMFMediaBuffer_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	Lock:             proc "system" (this: ^IMFMediaBuffer, buffer: ^[^]u8, max_length: ^u32, current_length: ^u32) -> HRESULT,
	Unlock:           proc "system" (this: ^IMFMediaBuffer) -> HRESULT,
	GetCurrentLength: proc "system" (this: ^IMFMediaBuffer, current_length: ^u32) -> HRESULT,
	SetCurrentLength: proc "system" (this: ^IMFMediaBuffer, current_length: u32) -> HRESULT,
	GetMaxLength:     proc "system" (this: ^IMFMediaBuffer, max_length: ^u32) -> HRESULT,
}

IMFDXGIDeviceManager :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFDXGIDeviceManager_VTable,
}
IMFDXGIDeviceManager_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	CloseDeviceHandle: proc "system" (this: ^IMFDXGIDeviceManager, device: win32.HANDLE) -> HRESULT,
	GetVideoService:   proc "system" (this: ^IMFDXGIDeviceManager, device: win32.HANDLE, riid: ^GUID, service: ^rawptr) -> HRESULT,
	LockDevice:        proc "system" (this: ^IMFDXGIDeviceManager, device: win32.HANDLE, riid: ^GUID, out_device: ^rawptr, block: win32.BOOL) -> HRESULT,
	OpenDeviceHandle:  proc "system" (this: ^IMFDXGIDeviceManager, device: ^win32.HANDLE) -> HRESULT,
	ResetDevice:       proc "system" (this: ^IMFDXGIDeviceManager, unknown_device: ^win32.IUnknown, reset_token: u32) -> HRESULT,
	TestDevice:        proc "system" (this: ^IMFDXGIDeviceManager, device: win32.HANDLE) -> HRESULT,
	UnlockDevice:      proc "system" (this: ^IMFDXGIDeviceManager, device: win32.HANDLE, save_state: win32.BOOL) -> HRESULT,
}

ID3D10Multithread :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^ID3D10Multithread_VTable,
}
ID3D10Multithread_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	Enter:                   proc "system" (this: ^ID3D10Multithread),
	Leave:                   proc "system" (this: ^ID3D10Multithread),
	SetMultithreadProtected: proc "system" (this: ^ID3D10Multithread, protect: win32.BOOL) -> win32.BOOL,
	GetMultithreadProtected: proc "system" (this: ^ID3D10Multithread) -> win32.BOOL,
}

IMFDXGIBuffer :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFDXGIBuffer_VTable,
}
IMFDXGIBuffer_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	GetResource:         proc "system" (this: ^IMFDXGIBuffer, riid: ^GUID, out: ^rawptr) -> HRESULT,
	GetSubresourceIndex: proc "system" (this: ^IMFDXGIBuffer, index: ^u32) -> HRESULT,
	GetUnknown:          proc "system" (this: ^IMFDXGIBuffer, guid: ^GUID, riid: ^GUID, out: ^rawptr) -> HRESULT,
	SetUnknown:          proc "system" (this: ^IMFDXGIBuffer, guid: ^GUID, unknown: ^win32.IUnknown) -> HRESULT,
}

IMFSample :: struct #raw_union {
	#subtype IMFAttributes: IMFAttributes,
	using vtbl: ^IMFSample_VTable,
}
IMFSample_VTable :: struct {
	using IMFAttributes_VTable: IMFAttributes_VTable,

	GetSampleFlags:            proc "system" (this: ^IMFSample, flags: ^u32) -> HRESULT,
	SetSampleFlags:            proc "system" (this: ^IMFSample, flags: u32) -> HRESULT,
	GetSampleTime:             proc "system" (this: ^IMFSample, sample_time: ^i64) -> HRESULT,
	SetSampleTime:             proc "system" (this: ^IMFSample, sample_time: i64) -> HRESULT,
	GetSampleDuration:         proc "system" (this: ^IMFSample, sample_duration: ^i64) -> HRESULT,
	SetSampleDuration:         proc "system" (this: ^IMFSample, sample_duration: i64) -> HRESULT,
	GetBufferCount:            proc "system" (this: ^IMFSample, count: ^u32) -> HRESULT,
	GetBufferByIndex:          proc "system" (this: ^IMFSample, index: u32, buffer: ^^IMFMediaBuffer) -> HRESULT,
	ConvertToContiguousBuffer: proc "system" (this: ^IMFSample, buffer: ^^IMFMediaBuffer) -> HRESULT,
	AddBuffer:                 proc "system" (this: ^IMFSample, buffer: ^IMFMediaBuffer) -> HRESULT,
	RemoveBufferByIndex:       proc "system" (this: ^IMFSample, index: u32) -> HRESULT,
	RemoveAllBuffers:          proc "system" (this: ^IMFSample) -> HRESULT,
	GetTotalLength:            proc "system" (this: ^IMFSample, length: ^u32) -> HRESULT,
	CopyToBuffer:              proc "system" (this: ^IMFSample, buffer: ^IMFMediaBuffer) -> HRESULT,
}

IMFSourceReader :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMFSourceReader_VTable,
}
IMFSourceReader_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	GetStreamSelection:       proc "system" (this: ^IMFSourceReader, stream: u32, selected: ^win32.BOOL) -> HRESULT,
	SetStreamSelection:       proc "system" (this: ^IMFSourceReader, stream: u32, selected: win32.BOOL) -> HRESULT,
	GetNativeMediaType:       proc "system" (this: ^IMFSourceReader, stream: u32, index: u32, media_type: ^^IMFMediaType) -> HRESULT,
	GetCurrentMediaType:      proc "system" (this: ^IMFSourceReader, stream: u32, media_type: ^^IMFMediaType) -> HRESULT,
	SetCurrentMediaType:      proc "system" (this: ^IMFSourceReader, stream: u32, reserved: ^u32, media_type: ^IMFMediaType) -> HRESULT,
	SetCurrentPosition:       proc "system" (this: ^IMFSourceReader, time_format: ^GUID, position: ^PROPVARIANT) -> HRESULT,
	ReadSample:               proc "system" (this: ^IMFSourceReader, stream: u32, control_flags: u32, actual_stream: ^u32, stream_flags: ^u32, timestamp: ^i64, sample: ^^IMFSample) -> HRESULT,
	Flush:                    proc "system" (this: ^IMFSourceReader, stream: u32) -> HRESULT,
	GetServiceForStream:      proc "system" (this: ^IMFSourceReader, stream: u32, service: ^GUID, riid: ^GUID, out: ^rawptr) -> HRESULT,
	GetPresentationAttribute: proc "system" (this: ^IMFSourceReader, stream: u32, attribute: ^GUID, value: ^PROPVARIANT) -> HRESULT,
}

@(default_calling_convention = "system")
foreign mfplat {
	MFStartup                :: proc(version: u32, flags: u32) -> HRESULT ---
	MFShutdown               :: proc() -> HRESULT ---
	MFCreateAttributes       :: proc(attributes: ^^IMFAttributes, initial_size: u32) -> HRESULT ---
	MFCreateMediaType        :: proc(media_type: ^^IMFMediaType) -> HRESULT ---
	MFCreateDXGIDeviceManager :: proc(reset_token: ^u32, manager: ^^IMFDXGIDeviceManager) -> HRESULT ---
}

@(default_calling_convention = "system")
foreign mfreadwrite {
	MFCreateSourceReaderFromURL :: proc(url: win32.LPCWSTR, attributes: ^IMFAttributes, reader: ^^IMFSourceReader) -> HRESULT ---
}

MFMediaType_Video := GUID{0x73646976, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_RGB32 := GUID{0x00000016, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_ARGB32 := GUID{0x00000015, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_NV12 := GUID{0x3231564E, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}

MF_MT_MAJOR_TYPE := GUID{0x48EBA18E, 0xF8C9, 0x4687, {0xBF, 0x11, 0x0A, 0x74, 0xC9, 0xF9, 0x6A, 0x8F}}
MF_MT_SUBTYPE := GUID{0xF7E34C9A, 0x42E8, 0x4714, {0xB7, 0x4B, 0xCB, 0x29, 0xD7, 0x2C, 0x35, 0xE5}}
MF_MT_FRAME_SIZE := GUID{0x1652C33D, 0xD6B2, 0x4012, {0xB8, 0x34, 0x72, 0x03, 0x08, 0x49, 0xA3, 0x7D}}
MF_MT_FRAME_RATE := GUID{0xC459A2E8, 0x3D2C, 0x4E44, {0xB1, 0x32, 0xFE, 0xE5, 0x15, 0x6C, 0x7B, 0xB0}}
MF_MT_PIXEL_ASPECT_RATIO := GUID{0xC6376A1E, 0x8D0A, 0x4027, {0xBE, 0x45, 0x6D, 0x9A, 0x0A, 0xD3, 0x9B, 0xB6}}
MF_MT_INTERLACE_MODE := GUID{0xE2724BB8, 0xE676, 0x4806, {0xB4, 0xB2, 0xA8, 0xD6, 0xEF, 0xB4, 0x4C, 0xCD}}
MF_MT_VIDEO_ROTATION := GUID{0xC380465D, 0x2271, 0x428C, {0x9B, 0x83, 0xEC, 0xEA, 0x3B, 0x4A, 0x85, 0xC1}}
MF_MT_YUV_MATRIX := GUID{0x3E23D450, 0x2C75, 0x4D25, {0xA0, 0x0E, 0xB9, 0x16, 0x70, 0xD1, 0x23, 0x27}}
MF_MT_VIDEO_NOMINAL_RANGE := GUID{0xC21B8EE5, 0xB956, 0x4071, {0x8D, 0xAF, 0x32, 0x5E, 0xDF, 0x5C, 0xAB, 0x11}}

MF_MATRIX_BT709 :: u32(1)
MF_MATRIX_BT601 :: u32(2)
MF_RANGE_FULL :: u32(1)
MF_RANGE_LIMITED :: u32(2)

MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING := GUID{0x0F81DA2C, 0xB537, 0x4672, {0xA8, 0xB2, 0xA6, 0x81, 0xB1, 0x73, 0x07, 0xA3}}
MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS := GUID{0xA634A91C, 0x822B, 0x41B9, {0xA4, 0x94, 0x4D, 0xE4, 0x64, 0x36, 0x12, 0xB0}}
MF_PD_DURATION := GUID{0x6C990D33, 0xBB8E, 0x477A, {0x85, 0x98, 0x0D, 0x5D, 0x96, 0xFC, 0xD8, 0x8A}}
MFSampleExtension_CleanPoint := GUID{0x9CDF01D8, 0xA0F0, 0x43BA, {0xB0, 0x77, 0xEA, 0xA0, 0x6C, 0xBD, 0x72, 0x8A}}

IID_IMFDXGIBuffer := GUID{0xE7174CFA, 0x1C9E, 0x48B1, {0x88, 0x66, 0x62, 0x62, 0x26, 0xBF, 0xC2, 0x58}}
IID_ID3D10Multithread := GUID{0x9B7E4E00, 0x342C, 0x4106, {0xA1, 0x9F, 0x4F, 0x27, 0x04, 0xF6, 0x89, 0xF0}}
IID_ID3D11Texture2D := GUID{0x6F15AAF2, 0xD208, 0x4E89, {0x9A, 0xB4, 0x48, 0x95, 0x35, 0xD3, 0x4F, 0x9C}}

MF_SOURCE_READER_D3D_MANAGER := GUID{0xEC822DA2, 0xE1E9, 0x4B29, {0xA0, 0xD8, 0x56, 0x3C, 0x71, 0x9F, 0x52, 0x69}}

Staging :: struct {
	tex:    ^d3d11.ITexture2D,
	width:  u32,
	height: u32,
	format: dxgi.FORMAT,
}

Readback_Result :: enum {
	Ok,
	Not_Hardware,
	Failed,
}

Reader :: struct {
	reader:         ^IMFSourceReader,
	duration_100ns: i64,
	src_w, src_h:   u32,
	fps_n, fps_d:   u32,
	out_w, out_h:   u32,
	// Color description of the decoder output, captured at open. The NV12
	// serve/miss conversions pin the video processor to it; it is fixed for
	// the reader's life because the output format is fixed at open.
	yuv_matrix:     Yuv_Matrix,
	nominal_range:  Nominal_Range,
	held:           ^IMFSample,
	held_ts:        i64,
	pending:        ^IMFSample,
	pending_ts:     i64,
	position:       i64,
	// The scrub head is the last request, not the physical position: a lookback
	// prefetch can leave the stream in GOP N-1 while the user still scrubs
	// backward inside GOP N. Not reset by a seek.
	scrub_last_ts:  i64,
	prefetch:       Prefetch_Cursor,
	// A lookback prefetch moved the decoder away from the serve head and left
	// no delivered sample to resume from, so the next serve decode must
	// reposition instead of reading forward from the prefetch position.
	prefetch_displaced: bool,
	eos:            bool,
	error:          bool,
	seeks:          int,
	// Per-request instrumentation. Counters are cumulative for this reader and
	// reset when it is reopened; they never steer decode, seek or retention.
	decoded_frames: int,
	retain_serves:  int,
	retain_misses:  int,
	retain_miss_first_gop:   int,
	retain_miss_gop_evicted: int,
	retain_miss_unknown_gop: int,
	retain_miss_gop_held:    int,
	seek_ns:        i64,
	read_ns:        i64,
	retain_copy_ns: i64,
	retain_lock_ns: i64,
	retain_serve_copy_ns: i64,
	retain_push_copy_ns:  i64,
	blit_ns:        i64,
	unsupported:    bool,
	staging:        Staging,
	gpu:            Gpu_Output,
	retained:       Retention,
	copy_batch:     Copy_Batch,
	// Only the scrub reader enables backward retention; playback keeps its own
	// queue and must not pin decoder surfaces here.
	retention_enabled:  bool,
	retained_frames:    int,
	retention_failures: int,
	keyframes:          keyframe.Index,
	visited:            keyframe.Visited,
	seek_info:          ^IMFSeekInfo,
	gop_probe_lo:       i64,
	gop_probe_hi:       i64,
	gop_probe_valid:    bool,
	after_seek:         bool,
}

Info :: struct {
	Src_W, Src_H: u32,
	Out_W, Out_H: u32,
	Fps_N, Fps_D: u32,
	Duration:     f64,
	Seeks:        int,
	Retained:     int,
	Retention_Failures: int,
	Ring_Bytes:   int,
	Decoded_Frames: int,
	Retain_Serves:  int,
	Retain_Misses:  int,
	Retain_Miss_First_Gop:   int,
	Retain_Miss_Gop_Evicted: int,
	Retain_Miss_Unknown_Gop: int,
	Retain_Miss_Gop_Held:    int,
	Seek_Ns:        i64,
	Read_Ns:        i64,
	Retain_Copy_Ns: i64,
	Retain_Lock_Ns: i64,
	Retain_Serve_Copy_Ns: i64,
	Retain_Push_Copy_Ns:  i64,
	Retain_Gpu_Ns:        i64,
	Retain_Timing_Resolved: int,
	Retain_Timing_Pending:  int,
	Retain_Timing_Dropped:  int,
	Retain_Timing_Disjoint: int,
	Blit_Ns:        i64,
}

info :: proc(r: ^Reader) -> Info {
	return {
		Src_W = r.src_w,
		Src_H = r.src_h,
		Out_W = r.out_w,
		Out_H = r.out_h,
		Fps_N = r.fps_n,
		Fps_D = r.fps_d,
		Duration = f64(r.duration_100ns) / 1e7,
		Seeks = r.seeks,
		Retained = r.retained_frames,
		Retention_Failures = r.retention_failures,
		Ring_Bytes = r.retained.ring_peak,
		Decoded_Frames = r.decoded_frames,
		Retain_Serves = r.retain_serves,
		Retain_Misses = r.retain_misses,
		Retain_Miss_First_Gop = r.retain_miss_first_gop,
		Retain_Miss_Gop_Evicted = r.retain_miss_gop_evicted,
		Retain_Miss_Unknown_Gop = r.retain_miss_unknown_gop,
		Retain_Miss_Gop_Held = r.retain_miss_gop_held,
		Seek_Ns = r.seek_ns,
		Read_Ns = r.read_ns,
		Retain_Copy_Ns = r.retain_copy_ns,
		Retain_Lock_Ns = r.retain_lock_ns,
		Retain_Serve_Copy_Ns = r.retain_serve_copy_ns,
		Retain_Push_Copy_Ns = r.retain_push_copy_ns,
		Retain_Gpu_Ns = r.retained.timing.gpu_ns,
		Retain_Timing_Resolved = r.retained.timing.resolved,
		Retain_Timing_Pending = timing_pending(&r.retained.timing),
		Retain_Timing_Dropped = r.retained.timing.dropped,
		Retain_Timing_Disjoint = r.retained.timing.disjoint,
		Blit_Ns = r.blit_ns,
	}
}

d3d_device: ^d3d11.IDevice
d3d_context: ^d3d11.IDeviceContext
d3d_video_device: ^d3d11.IVideoDevice
d3d_video_context: ^d3d11.IVideoContext
d3d_manager: ^IMFDXGIDeviceManager
d3d_attempted: bool
// The immediate context is shared by the player, staging, scrub, composite and
// export readers. `context_lock` in device.odin owns the priority handoff; this
// mutex guards that policy and the serialized D3D11 section.
d3d_context_mutex: sync.Mutex

// One device backs BUI, every MF reader and the render core. Once DXGI removes
// it, no GPU call can succeed and there is nothing to retry, so the first
// observed removal latches here and every wait aborts instead of blocking.
device_lost_flag: bool

mf_mutex: sync.Mutex
mf_users: int
@(thread_local) com_owned: bool

succeeded :: #force_inline proc(hr: HRESULT) -> bool {
	return i32(hr) >= 0
}

DXGI_ERROR_DEVICE_REMOVED_HR :: HRESULT(0x887A_0005)

device_lost :: proc() -> bool {
	return bool(sync.atomic_load(&device_lost_flag))
}

mark_device_lost :: proc(hr: HRESULT) {
	_, first := sync.atomic_compare_exchange_strong(&device_lost_flag, false, true)
	if first {
		fmt.eprintf("mf: GPU device lost: 0x%08x\n", u32(hr))
	}
}

// Queries DXGI once when a GPU call has no HRESULT of its own (a void copy) or a
// wait failed. A removal is latched; a healthy device is not.
device_check :: proc() -> bool {
	if device_lost() {
		return true
	}
	if d3d_device == nil {
		return false
	}
	reason := d3d_device->GetDeviceRemovedReason()
	if succeeded(reason) {
		return false
	}
	mark_device_lost(reason)
	return true
}

adapter_override: int = -1

configure_adapter :: proc(index: int) {
	adapter_override = index
}

// The scrub retention caps are parsed once from the environment (package
// options) and configured here before any reader opens. A zero frame cap is
// auto: the window derives its frame count from the real frame size and the
// byte cap, then partitions it by the keyframe index.
scrub_retention_limits := window.Limits{frames = 0, bytes = window.DEFAULT_BYTES}

configure_retention :: proc(frames, bytes: int) {
	scrub_retention_limits = {frames = max(frames, 0), bytes = max(bytes, 1)}
}

// Parsed once from CAP_SCRUB_NV12 (package options) and configured before a
// scrub reader opens. The player reader never reads it.
scrub_nv12_output: bool

configure_scrub_nv12 :: proc(on: bool) {
	scrub_nv12_output = on
}

scrub_nv12_enabled :: proc() -> bool {
	return scrub_nv12_output
}

guid_equal :: proc(a, b: GUID) -> bool {
	return a.Data1 == b.Data1 && a.Data2 == b.Data2 && a.Data3 == b.Data3 && a.Data4 == b.Data4
}

default_color_description :: proc(r: ^Reader) {
	r.yuv_matrix = r.src_h >= 720 ? .BT709 : .BT601
	r.nominal_range = .Limited
}

capture_color_description :: proc(r: ^Reader, mt: ^IMFMediaType, provided: ^Color_Provided) {
	matrix_value: u32
	has_matrix := succeeded(mt->GetUINT32(&MF_MT_YUV_MATRIX, &matrix_value))
	range_value: u32
	has_range := succeeded(mt->GetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE, &range_value))
	fill_captured_color(r, provided, matrix_value, has_matrix, range_value, has_range)
}

adapter_override_get :: proc() -> int {
	return adapter_override
}

init_d3d :: proc() -> bool {
	if d3d_attempted {
		return d3d_manager != nil
	}
	d3d_attempted = true

	adapter: ^dxgi.IAdapter
	adapter_selected: ^dxgi.IAdapter1
	driver := d3d11.DRIVER_TYPE.HARDWARE
	requested_index := adapter_override
	if requested_index >= 0 {
		raw_factory: rawptr
		if !succeeded(dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, &raw_factory)) {
			fmt.eprintln("mf: adapter", requested_index, "cannot be enumerated")
			return false
		}
		factory := cast(^dxgi.IFactory1)raw_factory
		defer _ = factory->Release()
		if !succeeded(factory->EnumAdapters1(u32(requested_index), &adapter_selected)) ||
		   adapter_selected == nil {
			fmt.eprintln("mf: adapter", requested_index, "is unavailable")
			return false
		}
		adapter = cast(^dxgi.IAdapter)adapter_selected
		driver = .UNKNOWN
	}
	defer if adapter_selected != nil {
		_ = adapter_selected->Release()
	}

	device: ^d3d11.IDevice
	device_context: ^d3d11.IDeviceContext
	hr := d3d11.CreateDevice(
		adapter,
		driver,
		nil,
		d3d11.CREATE_DEVICE_FLAGS{.VIDEO_SUPPORT, .BGRA_SUPPORT},
		nil,
		0,
		d3d11.SDK_VERSION,
		&device,
		nil,
		&device_context,
	)
	if !succeeded(hr) {
		return false
	}

	raw_dxgi: rawptr
	if succeeded(device->QueryInterface(dxgi.IDevice_UUID, &raw_dxgi)) {
		dxgi_device := cast(^dxgi.IDevice)raw_dxgi
		actual: ^dxgi.IAdapter
		if succeeded(dxgi_device->GetAdapter(&actual)) {
			desc: dxgi.ADAPTER_DESC
			if succeeded(actual->GetDesc(&desc)) {
				name, _ := win32.utf16_to_utf8(desc.Description[:], context.temp_allocator)
				fmt.println("mf: DXGI adapter", name)
			}
			_ = actual->Release()
		}
		_ = dxgi_device->Release()
	}

	raw_mt: rawptr
	if succeeded(device->QueryInterface(&IID_ID3D10Multithread, &raw_mt)) {
		mt := cast(^ID3D10Multithread)raw_mt
		_ = mt->SetMultithreadProtected(win32.BOOL(1))
		_ = mt->Release()
	}

	raw_video_device: rawptr
	if succeeded(device->QueryInterface(d3d11.IVideoDevice_UUID, &raw_video_device)) {
		d3d_video_device = cast(^d3d11.IVideoDevice)raw_video_device
	}
	raw_video_context: rawptr
	if succeeded(device_context->QueryInterface(d3d11.IVideoContext_UUID, &raw_video_context)) {
		d3d_video_context = cast(^d3d11.IVideoContext)raw_video_context
	}

	manager: ^IMFDXGIDeviceManager
	token: u32
	hr = MFCreateDXGIDeviceManager(&token, &manager)
	if !succeeded(hr) {
		_ = device_context->Release()
		_ = device->Release()
		return false
	}
	hr = manager->ResetDevice(cast(^win32.IUnknown)device, token)
	if !succeeded(hr) {
		_ = manager->Release()
		_ = device_context->Release()
		_ = device->Release()
		return false
	}

	d3d_device = device
	d3d_context = device_context
	d3d_manager = manager
	return true
}

shutdown_d3d :: proc() {
	if d3d_video_context != nil {
		_ = d3d_video_context->Release()
		d3d_video_context = nil
	}
	if d3d_video_device != nil {
		_ = d3d_video_device->Release()
		d3d_video_device = nil
	}
	if device3 != nil {
		_ = device3->Release()
		device3 = nil
	}
	device3_attempted = false
	if d3d_manager != nil {
		_ = d3d_manager->Release()
		d3d_manager = nil
	}
	if d3d_context != nil {
		_ = d3d_context->Release()
		d3d_context = nil
	}
	if d3d_device != nil {
		_ = d3d_device->Release()
		d3d_device = nil
	}
	sync.atomic_store(&device_lost_flag, false)
	d3d_attempted = false
}

thread_init :: proc() -> (ok: bool, err: string) {
	hr := win32.CoInitializeEx(nil, .MULTITHREADED)
	if i32(hr) < 0 && i32(hr) != RPC_E_CHANGED_MODE {
		return false, fmt.aprintf("CoInitializeEx: 0x%x", u32(hr))
	}
	com_owned = i32(hr) >= 0

	sync.lock(&mf_mutex)
	if mf_users == 0 {
		start_hr := MFStartup(MF_VERSION, MFSTARTUP_LITE)
		if !succeeded(start_hr) {
			sync.unlock(&mf_mutex)
			if com_owned {
				win32.CoUninitialize()
				com_owned = false
			}
			return false, fmt.aprintf("MFStartup: 0x%x", u32(start_hr))
		}
		if !init_d3d() {
			_ = MFShutdown()
			sync.unlock(&mf_mutex)
			if com_owned {
				win32.CoUninitialize()
				com_owned = false
			}
			return false, fmt.aprintf("DXVA is unavailable")
		}
	}
	mf_users += 1
	sync.unlock(&mf_mutex)
	return true, ""
}

thread_shutdown :: proc() {
	sync.lock(&mf_mutex)
	if mf_users > 0 {
		mf_users -= 1
	}
	if mf_users == 0 {
		shutdown_d3d()
		_ = MFShutdown()
	}
	sync.unlock(&mf_mutex)
	if com_owned {
		win32.CoUninitialize()
		com_owned = false
	}
}

release_sample :: proc(sample: ^^IMFSample) {
	if sample^ != nil {
		sample^->Release()
		sample^ = nil
	}
}

close :: proc(r: ^Reader) {
	release_sample(&r.held)
	release_sample(&r.pending)
	copy_batch_destroy(r)
	retain_destroy(&r.retained)
	keyframe.destroy(&r.keyframes)
	keyframe.visited_destroy(&r.visited)
	seek_info_release(r)
	gpu_release(r)
	if r.staging.tex != nil {
		_ = r.staging.tex->Release()
		r.staging.tex = nil
	}
	if r.reader != nil {
		r.reader->Release()
		r.reader = nil
	}
	r^ = {}
}

open :: proc(r: ^Reader, path: string, out_w: u32) -> (ok: bool, err: string) {
	return open_subtype(r, path, out_w, MFVideoFormat_RGB32)
}

open_subtype :: proc(r: ^Reader, path: string, out_w: u32, subtype: GUID, decoder_pool := false) -> (ok: bool, err: string) {
	// A reopen must not leak the previous reader, GPU session, staging texture
	// or retained window; close owns every one of those releases.
	close(r)
	if device_lost() {
		return false, fmt.aprintf("the GPU device was lost; restart the app")
	}
	keyframe.configure(&r.keyframes, KEYFRAME_CAPACITY)
	keyframe.visited_configure(&r.visited, KEYFRAME_CAPACITY)
	if d3d_manager == nil {
		return false, fmt.aprintf("DXVA is unavailable")
	}
	r.seeks = 0
	r.position = -1
	r.scrub_last_ts = -1
	r.prefetch = prefetch_cursor_empty()
	r.held_ts = -1
	r.pending_ts = -1
	r.fps_n, r.fps_d = 30, 1
	retain_configure(&r.retained, scrub_retention_limits)

	attrs: ^IMFAttributes
	hr := MFCreateAttributes(&attrs, 4)
	if !succeeded(hr) {
		return false, fmt.aprintf("MFCreateAttributes: 0x%x", u32(hr))
	}
	attrs->SetUINT32(&MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING, 1)
	attrs->SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)
	hr = attrs->SetUnknown(&MF_SOURCE_READER_D3D_MANAGER, cast(^win32.IUnknown)d3d_manager)
	if !succeeded(hr) {
		attrs->Release()
		return false, fmt.aprintf("SetUnknown(D3D manager): 0x%x", u32(hr))
	}

	path_w := win32.utf8_to_utf16_alloc(path, context.allocator)
	defer delete(path_w)
	if len(path_w) == 0 {
		attrs->Release()
		return false, fmt.aprintf("could not convert the path to UTF-16")
	}
	reader: ^IMFSourceReader
	hr = MFCreateSourceReaderFromURL(win32.LPCWSTR(raw_data(path_w)), attrs, &reader)
	attrs->Release()
	if !succeeded(hr) {
		return false, fmt.aprintf("MFCreateSourceReaderFromURL: 0x%x", u32(hr))
	}
	r.reader = reader

	_ = reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, win32.BOOL(0))
	hr = reader->SetStreamSelection(MF_SOURCE_READER_FIRST_VIDEO_STREAM, win32.BOOL(1))
	if !succeeded(hr) {
		close(r)
		return false, fmt.aprintf("SetStreamSelection: 0x%x", u32(hr))
	}

	seek_info_open(r)

	native: ^IMFMediaType
	hr = reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, &native)
	if !succeeded(hr) {
		close(r)
		return false, fmt.aprintf("GetNativeMediaType: 0x%x", u32(hr))
	}
	value: u64
	par_n, par_d := u32(1), u32(1)
	if succeeded(native->GetUINT64(&MF_MT_FRAME_SIZE, &value)) {
		r.src_w = u32(value >> 32)
		r.src_h = u32(value)
	}
	if succeeded(native->GetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, &value)) &&
	   u32(value) != 0 && u32(value >> 32) != 0 {
		par_n, par_d = u32(value >> 32), u32(value)
	}
	if succeeded(native->GetUINT64(&MF_MT_FRAME_RATE, &value)) &&
	   u32(value) != 0 && u32(value >> 32) != 0 {
		r.fps_n, r.fps_d = u32(value >> 32), u32(value)
	}
	rotation: u32
	if succeeded(native->GetUINT32(&MF_MT_VIDEO_ROTATION, &rotation)) &&
	   !format.rotation_supported(rotation) {
		native->Release()
		close(r)
		return false, fmt.aprintf("rotated video is not supported by the hardware decoder")
	}
	default_color_description(r)
	color_provided: Color_Provided
	capture_color_description(r, native, &color_provided)
	native->Release()

	if r.src_w == 0 || r.src_h == 0 {
		close(r)
		return false, fmt.aprintf("the native media type has no frame size")
	}
	r.out_w, r.out_h = format.output_size(out_w, r.src_w, r.src_h, par_n, par_d)
	if guid_equal(subtype, MFVideoFormat_NV12) {
		r.out_w &~= 1
	}

	mt: ^IMFMediaType
	hr = MFCreateMediaType(&mt)
	if !succeeded(hr) {
		close(r)
		return false, fmt.aprintf("MFCreateMediaType: 0x%x", u32(hr))
	}
	st: GUID = subtype
	mt->SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
	mt->SetGUID(&MF_MT_SUBTYPE, &st)
	mt->SetUINT64(&MF_MT_FRAME_SIZE, (u64(r.out_w) << 32) | u64(r.out_h))
	mt->SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, (u64(1) << 32) | 1)
	mt->SetUINT32(&MF_MT_INTERLACE_MODE, 2)
	hr = reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, nil, mt)
	mt->Release()
	if !succeeded(hr) {
		close(r)
		return false, fmt.aprintf("output type rejected: 0x%x", u32(hr))
	}
	nv12_output := guid_equal(subtype, MFVideoFormat_NV12)
	{
		current: ^IMFMediaType
		if !succeeded(reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, &current)) || current == nil {
			if nv12_output {
				close(r)
				return false, fmt.aprintf("NV12 output type is unavailable")
			}
		} else {
			defer current->Release()
			if nv12_output {
				actual: GUID
				if !succeeded(current->GetGUID(&MF_MT_SUBTYPE, &actual)) {
					close(r)
					return false, fmt.aprintf("NV12 output subtype is unavailable")
				}
				if !guid_equal(actual, MFVideoFormat_NV12) {
					close(r)
					return false, fmt.aprintf("the decoder did not provide NV12 output")
				}
			}
			capture_color_description(r, current, &color_provided)
		}
	}
	if decoder_pool {
		request_decoder_output_samples(reader, decoder_output_sample_count())
	}

	duration: PROPVARIANT
	if succeeded(
		reader->GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE, &MF_PD_DURATION, &duration),
	) &&
	   duration.vt == VT_UI8 {
		r.duration_100ns = i64(duration.value.uhVal)
	}

	return true, ""
}

seek_100ns :: proc(r: ^Reader, target: i64) -> bool {
	if r.reader == nil {
		return false
	}
	// A seek is a batch boundary: submit what was recorded for the old
	// position before the decoder jumps.
	copy_batch_flush(r)
	position_100ns := target
	if r.duration_100ns > 0 {
		position_100ns = clamp(position_100ns, 0, max(r.duration_100ns - 1, 0))
	}
	position := PROPVARIANT{vt = VT_I8}
	position.value.hVal = position_100ns
	null_guid: GUID
	seek_started := time.tick_now()
	seek_ok := succeeded(r.reader->SetCurrentPosition(&null_guid, &position))
	if !seek_ok {
		return false
	}
	r.seek_ns += i64(time.tick_since(seek_started))
	release_sample(&r.held)
	release_sample(&r.pending)
	// A backward drag accumulates retained frames across seeks; only a jump
	// that leaves the span behind is worth dropping (policy in window).
	if !retain_keeps_seek(r, position_100ns) {
		retention_reset(r)
	}
	r.position = -1
	r.held_ts = -1
	r.pending_ts = -1
	r.eos = false
	r.error = false
	r.after_seek = true
	r.prefetch_displaced = false
	r.seeks += 1
	return true
}

retain_keeps_seek :: proc(r: ^Reader, target: i64) -> bool {
	store := &r.retained.store
	if len(store.slots) == 0 {
		return false
	}
	return keyframe.keep_on_seek(
		&r.keyframes,
		target,
		store.slots[0].ts,
		store.slots[len(store.slots) - 1].ts,
		window.SEEK_KEEP_FRAMES,
		window.frame_100ns(r.fps_n, r.fps_d),
	)
}

seek :: proc(r: ^Reader, seconds: f64) -> bool {
	return seek_100ns(r, i64(seconds * 1e7 + 0.5))
}

check_output_size :: proc(r: ^Reader) -> bool {
	if r.reader == nil {
		return false
	}
	current: ^IMFMediaType
	if !succeeded(r.reader->GetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, &current)) {
		return false
	}
	defer current->Release()
	value: u64
	if !succeeded(current->GetUINT64(&MF_MT_FRAME_SIZE, &value)) {
		return true
	}
	return format.size_matches(value, r.out_w, r.out_h)
}

mapped_row :: #force_inline proc(mapped: ^d3d11.MAPPED_SUBRESOURCE, row: int) -> [^]u8 {
	return cast([^]u8)(rawptr(
		uintptr(mapped.pData) + uintptr(mapped.RowPitch) * uintptr(row),
	))
}

dxgi_texture :: proc(sample: ^IMFSample) -> (tex: ^d3d11.ITexture2D, sub: u32, result: Readback_Result) {
	buffer: ^IMFMediaBuffer
	if !succeeded(sample->GetBufferByIndex(0, &buffer)) {
		return nil, 0, .Failed
	}
	defer buffer->Release()

	raw_dxgi: rawptr
	if !succeeded(buffer->QueryInterface(&IID_IMFDXGIBuffer, &raw_dxgi)) {
		return nil, 0, .Not_Hardware
	}
	dxgi_buffer := cast(^IMFDXGIBuffer)raw_dxgi
	defer dxgi_buffer->Release()

	raw_tex: rawptr
	if !succeeded(dxgi_buffer->GetResource(&IID_ID3D11Texture2D, &raw_tex)) {
		return nil, 0, .Failed
	}
	tex = cast(^d3d11.ITexture2D)raw_tex
	if !succeeded(dxgi_buffer->GetSubresourceIndex(&sub)) {
		_ = tex->Release()
		return nil, 0, .Failed
	}
	return tex, sub, .Ok
}

readback_dxgi :: proc(
	r: ^Reader,
	sample: ^IMFSample,
	dst: rawptr,
	width, height: int,
) -> Readback_Result {
	if d3d_device == nil || d3d_context == nil {
		return .Failed
	}
	tex, sub, result := dxgi_texture(sample)
	if result != .Ok {
		return result
	}
	defer tex->Release()

	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	probe_hardware_desc(r, tex, sub)
	return texture_argb(r, tex, sub, dst, width, height)
}

texture_argb :: proc(
	r: ^Reader,
	tex: ^d3d11.ITexture2D,
	sub: u32,
	dst: rawptr,
	width, height: int,
) -> Readback_Result {
	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)
	if desc.Format != .B8G8R8A8_UNORM && desc.Format != .B8G8R8X8_UNORM {
		return .Failed
	}

	if r.staging.tex == nil || r.staging.width != desc.Width ||
	   r.staging.height != desc.Height || r.staging.format != desc.Format {
		if r.staging.tex != nil {
			_ = r.staging.tex->Release()
			r.staging.tex = nil
		}
		staging_desc := d3d11.TEXTURE2D_DESC {
			Width          = desc.Width,
			Height         = desc.Height,
			MipLevels      = 1,
			ArraySize      = 1,
			Format         = desc.Format,
			SampleDesc     = dxgi.SAMPLE_DESC{Count = 1},
			Usage          = .STAGING,
			CPUAccessFlags = {.READ},
		}
		if !succeeded(d3d_device->CreateTexture2D(&staging_desc, nil, &r.staging.tex)) {
			return .Failed
		}
		r.staging.width = desc.Width
		r.staging.height = desc.Height
		r.staging.format = desc.Format
	}

	if !context_lock(current_context_class()) {
		return .Failed
	}
	d3d_context->CopySubresourceRegion(r.staging.tex, 0, 0, 0, 0, tex, sub, nil)
	mapped: d3d11.MAPPED_SUBRESOURCE
	mapped_ok := succeeded(d3d_context->Map(r.staging.tex, 0, .READ, {}, &mapped))
	context_unlock()
	if !mapped_ok {
		return .Failed
	}
	// The staging texture is privately owned, so the CPU pack runs without the
	// shared immediate context; only Unmap goes back under it.
	defer {
		if context_lock(current_context_class()) {
			d3d_context->Unmap(r.staging.tex, 0)
			context_unlock()
		}
	}

	if mapped.RowPitch < u32(width * 4) {
		return .Failed
	}
	raw_out := cast([^]u32)dst
	out := raw_out[:width * height]
	for row in 0 ..< height {
		format.pack_argb_row(out[row * width:], mapped_row(&mapped, row), width)
	}
	return .Ok
}

sample_duration :: proc(sample: ^IMFSample) -> i64 {
	duration: i64
	if sample != nil && succeeded(sample->GetSampleDuration(&duration)) {
		return duration
	}
	return 0
}

// A frame's coverage: the measured duration when the decoder supplies one, so a
// missing duration still covers one nominal frame instead of a zero-width slot
// that window.find would treat as unbounded.
frame_duration :: proc(measured, nominal: i64) -> i64 {
	if measured > 0 {
		return measured
	}
	return max(nominal, 0)
}

// A retained frame's coverage. A sample without a duration falls back to the
// nominal frame interval so the window can still tell a gap from a hit.
retained_duration :: proc(r: ^Reader, sample: ^IMFSample) -> i64 {
	return frame_duration(sample_duration(sample), window.frame_100ns(r.fps_n, r.fps_d))
}

// One decoded frame: either a decoder sample (owned by the reader) or a
// retained texture (also reader-owned). Callers copy from it synchronously and
// never release it.
Frame_Source :: struct {
	sample:  ^IMFSample,
	texture: ^d3d11.ITexture2D,
	ts:      i64,
	dur:     i64,
}

// A decoder clean point is only a hint. When the container's seek info is
// available it is the authority, and some drivers mark every output sample
// clean, which would collapse every GOP to one frame.
clean_point_is_keyframe :: proc(has_seek_info: bool, clean: u32) -> bool {
	return !has_seek_info && clean != 0
}

// Records a sync sample. MF lands on a keyframe after every seek, so the first
// sample then counts even when the source does not set the clean-point
// attribute on it.
note_sample :: proc(r: ^Reader, sample: ^IMFSample, ts: i64) {
	first := r.after_seek
	if first {
		r.after_seek = false
	}
	if first {
		keyframe.record(&r.keyframes, ts)
		return
	}
	clean: u32
	if succeeded(sample->GetUINT32(&MFSampleExtension_CleanPoint, &clean)) &&
	   clean_point_is_keyframe(r.seek_info != nil, clean) {
		keyframe.record(&r.keyframes, ts)
	}
}

// The scrub head follows the requests, not the physical position: a lookback
// prefetch may leave the stream in GOP N-1 while the user still scrubs backward
// inside GOP N. A first request has no head yet.
scrub_head_backward :: proc(last_ts, target: i64) -> bool {
	return last_ts >= 0 && target < last_ts
}

read_frame_sample :: proc(
	r: ^Reader,
	target_seconds: f64,
	allow_retention := true,
) -> (
	frame: Frame_Source,
	ok: bool,
) {
	if r.reader == nil {
		return {}, false
	}
	target := i64(target_seconds * 1e7 + 0.5)
	if r.duration_100ns > 0 {
		target = clamp(target, 0, r.duration_100ns)
	}
	target_frame := format.frame_index(r.fps_n, r.fps_d, target)
	head_backward := scrub_head_backward(r.scrub_last_ts, target)
	r.scrub_last_ts = target
	// A partial batch never outlives the request that produced it, so a serve
	// or an error return cannot leave decoder surfaces held.
	defer {
		if copy_batch_enabled(r) {
			copy_batch_flush(r)
		}
	}

	if r.held != nil && target >= r.held_ts &&
	   (r.pending == nil || target < r.pending_ts) {
		return Frame_Source{sample = r.held, ts = r.held_ts, dur = sample_duration(r.held)}, true
	}

	position_ts := i64(-1)
	if r.pending != nil {
		position_ts = max(position_ts, r.pending_ts)
	}
	if r.held != nil {
		position_ts = max(position_ts, r.held_ts)
	}
	if r.position >= 0 {
		position_ts = max(position_ts, r.position)
	}
	position_frame := i64(-1)
	if position_ts >= 0 {
		position_frame = format.frame_index(r.fps_n, r.fps_d, position_ts)
	}
	backward := position_frame >= 0 && target_frame < position_frame
	retaining := allow_retention && r.retention_enabled && !r.eos
	if retaining && head_backward {
		if index, found := retain_find(&r.retained, target); found {
			if texture, retained_ts, retained_dur, served := retain_serve(&r.retained, index); served {
				r.retain_serves += 1
				return Frame_Source{texture = texture, ts = retained_ts, dur = retained_dur}, true
			}
		}
		switch keyframe.classify_miss(&r.keyframes, &r.visited, target) {
		case .First_Gop_Entry:
			r.retain_miss_first_gop += 1
		case .Gop_Evicted:
			r.retain_miss_gop_evicted += 1
		case .Unknown_Gop:
			r.retain_miss_unknown_gop += 1
		}
		r.retain_miss_gop_held += keyframe.held_in_gop(
			r.retained.store.slots[:],
			&r.keyframes,
			target,
		)
		r.retain_misses += 1
	}
	filling := false
	needs_seek := r.eos || r.prefetch_displaced || position_frame < 0 || backward
	if !needs_seek && target_frame > position_frame + FRAME_SEEK_THRESHOLD {
		// A forward target inside a known GOP decodes forward from the current
		// keyframe; an unknown GOP keeps the threshold seek.
		needs_seek = !keyframe.forward_same_gop(&r.keyframes, position_ts, target)
	}
	if needs_seek {
		// A backward miss seeks straight to the target: MF lands on its
		// keyframe and decodes only keyframe..target, so the retained span
		// stays contiguous with no artificial rewind and no redundant decode.
		if !seek_100ns(r, target) {
			return {}, false
		}
		// Retention is only worth filling while pushes succeed; after a failure
		// the request keeps the plain seek result.
		filling = head_backward && retaining && r.retention_failures == 0
	}

	if r.pending != nil && target >= r.pending_ts {
		release_sample(&r.held)
		r.held = r.pending
		r.held_ts = r.pending_ts
		r.pending = nil
		r.pending_ts = -1
	}

	allocator_retries := 0
	for _ in 0 ..< 10_000 {
		stream, flags: u32
		sample_ts: i64
		frame_sample: ^IMFSample
		read_started := time.tick_now()
		hr := r.reader->ReadSample(
			MF_SOURCE_READER_FIRST_VIDEO_STREAM,
			0,
			&stream,
			&flags,
			&sample_ts,
			&frame_sample,
		)
		r.read_ns += i64(time.tick_since(read_started))
		if !succeeded(hr) {
			// The batch is holding decoder surfaces. Settle it and retry a few
			// times before treating the read as a real failure.
			if u32(hr) == MF_E_SAMPLEALLOCATOR_EMPTY {
				if allocator_retries < 4 {
					allocator_retries += 1
					copy_batch_flush(r)
					continue
				}
				// The pool is smaller than requested: drop the retained window
				// and let the next request try again instead of latching the
				// reader as failed.
				retention_reset(r)
				break
			}
			r.error = true
			retention_reset(r)
			break
		}
		allocator_retries = 0
		if flags & MF_SOURCE_READERF_ERROR != 0 {
			r.eos = true
			r.error = true
			retention_reset(r)
			break
		}
		if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
			release_sample(&frame_sample)
			r.eos = true
			// Drop the window deliberately: the next request re-seeks from EOS
			// rather than trusting samples decoded before the stream ended.
			retention_reset(r)
			break
		}
		if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED != 0 {
			// A media-type change invalidates every retained texture, whether
			// or not the new output size is acceptable.
			retention_reset(r)
			if !check_output_size(r) {
				release_sample(&frame_sample)
				r.error = true
				return {}, false
			}
		}
		if frame_sample == nil {
			continue
		}
		actual: i64
		if !succeeded(frame_sample->GetSampleTime(&actual)) {
			frame_sample->Release()
			retention_reset(r)
			break
		}
		r.position = actual
		r.decoded_frames += 1
		note_sample(r, frame_sample, actual)
		if actual > target {
			release_sample(&r.pending)
			r.pending = frame_sample
			r.pending_ts = actual
			// Retain the last decoded frame at or before the target too, so the
			// span is contiguous through it. The sample stays held for serving.
			if filling && r.held != nil {
				_ = retain_frame(r, target, r.held, r.held_ts, retained_duration(r, r.held))
			}
			break
		}
		if filling {
			if r.held != nil {
				// The retained copy is independent, so the sample can go.
				_ = retain_frame(r, target, r.held, r.held_ts, retained_duration(r, r.held))
				release_sample(&r.held)
			}
		} else {
			release_sample(&r.held)
		}
		r.held = frame_sample
		r.held_ts = actual
	}

	if r.held == nil {
		if r.pending == nil {
			return {}, false
		}
		return Frame_Source{sample = r.pending, ts = r.pending_ts, dur = sample_duration(r.pending)}, true
	}
	return Frame_Source{sample = r.held, ts = r.held_ts, dur = sample_duration(r.held)}, true
}

read_frame_argb :: proc(r: ^Reader, target_seconds: f64, dst: []u32) -> (pts, dur: i64, ok: bool) {
	if len(dst) < int(r.out_w) * int(r.out_h) {
		return 0, 0, false
	}
	frame, found := read_frame_sample(r, target_seconds)
	if !found {
		return 0, 0, false
	}
	result := Readback_Result.Failed
	if frame.texture != nil {
		result = texture_argb(r, frame.texture, 0, cast(rawptr)raw_data(dst), int(r.out_w), int(r.out_h))
	} else {
		result = readback_dxgi(r, frame.sample, cast(rawptr)raw_data(dst), int(r.out_w), int(r.out_h))
	}
	switch result {
	case .Ok:
		return frame.ts, frame.dur, true
	case .Not_Hardware:
		r.error = true
		if !r.unsupported {
			r.unsupported = true
			fmt.eprintln("scrub decoder: no hardware decoder for this source")
		}
	case .Failed:
		r.error = true
	}
	return 0, 0, false
}

next_sample :: proc(r: ^Reader) -> (sample: ^IMFSample, pts, dur: i64, ok: bool) {
	if r.reader == nil {
		return nil, 0, 0, false
	}
	// Sequential reads move the position past any retained window, so it can no
	// longer answer a backward request correctly.
	retention_reset(r)
	for _ in 0 ..< 10_000 {
		stream, flags: u32
		sample_ts: i64
		read_started := time.tick_now()
		hr := r.reader->ReadSample(
			MF_SOURCE_READER_FIRST_VIDEO_STREAM,
			0,
			&stream,
			&flags,
			&sample_ts,
			&sample,
		)
		r.read_ns += i64(time.tick_since(read_started))
		if !succeeded(hr) {
			r.eos = true
			r.error = true
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_ERROR != 0 {
			release_sample(&sample)
			r.eos = true
			r.error = true
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
			release_sample(&sample)
			r.eos = true
			return nil, 0, 0, false
		}
		if flags & MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED != 0 {
			if !check_output_size(r) {
				release_sample(&sample)
				r.error = true
				return nil, 0, 0, false
			}
		}
		if flags & MF_SOURCE_READERF_STREAMTICK != 0 || sample == nil {
			release_sample(&sample)
			continue
		}
		actual: i64
		if !succeeded(sample->GetSampleTime(&actual)) {
			sample->Release()
			r.error = true
			return nil, 0, 0, false
		}
		r.position = actual
		r.decoded_frames += 1
		r.after_seek = false
		duration: i64
		if succeeded(sample->GetSampleDuration(&duration)) {
			return sample, actual, duration, true
		}
		return sample, actual, 0, true
	}
	r.error = true
	return nil, 0, 0, false
}

read_next_argb :: proc(r: ^Reader, dst: []u32) -> (pts: i64, dur: i64, ok: bool) {
	if r.reader == nil || len(dst) < int(r.out_w) * int(r.out_h) {
		return 0, 0, false
	}
	sample, actual, duration, found := next_sample(r)
	if !found {
		return 0, 0, false
	}
	readback := readback_dxgi(
		r,
		sample,
		cast(rawptr)raw_data(dst),
		int(r.out_w),
		int(r.out_h),
	)
	sample->Release()
	if readback != .Ok {
		r.error = true
		return 0, 0, false
	}
	return actual, duration, true
}

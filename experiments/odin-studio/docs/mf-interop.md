# Media Foundation source-reader interop for Odin

> Implementation status: `src/mf/decode.odin` follows §11 (D3D11 device manager,
> RGB32 output). The player and exact-frame scrubber use `src/mf/gpu.odin`:
> `VideoProcessorBlt` from the RGB32 sample into a caller-owned BGRA8 texture on
> the same device, which BUI samples through `BUI_PIXMAP_TEXTURE` (no readback).
> §4–§5 remain the CPU fallback and the seek/frame-mapping reference. The
> staging-texture path survives as a diagnostic (`output_texture_argb` in
> `--decode-test`). Final measurements are in `performance.md`.
>
> Measured on the Intel UHD 630 and RTX 2060 (2026-12-01): the RGB32 sample is a
> single-slice `B8G8R8X8_UNORM` texture with `RENDER_TARGET | SHADER_RESOURCE`,
> not the NV12 DPB array the first evaluation assumed. An NV12-output reader
> variant was probed too: its sample is a single-slice NV12 texture with
> `RENDER_TARGET` only, so `CreateShaderResourceView1` (plane or full) fails and
> one GPU copy is the floor. MF recycles the RGB32 texture between samples, so
> the player copies it into its own slot texture rather than queueing the
> sample. `CreateVideoProcessorOutputView` requires `RENDER_TARGET` on the
> output; a BGRA8 texture with `SHADER_RESOURCE` alone returns
> `E_INVALIDARG`.

A code-ready reference for a warm, seekable Media Foundation (MF) source reader that
decodes the exact frame at a requested time and scales it to 640×H RGB32 on a worker
thread.

Everything below was checked against the installed SDK headers and then **validated by
compiling and running an Odin probe** against the real fixture:

| Item | Value |
| --- | --- |
| OS | Windows 11 Home 10.0.26200 (x64) |
| SDK used for line numbers | `C:\Program Files (x86)\Windows Kits\10\Include\10.0.26100.0` |
| Compiler for the C++ probes | MSVC 14.50.35717 (VS 18 Build Tools) |
| Odin | `dev-2025-12-nightly:6ef91e2` |
| Fixture | `.build/bench-fixture.cap/content/segments/segment-0/display.mp4` — 1920×1080, 60 fps, H.264 Main, 32.434 s, 1946 frames |
| Probe sources | `experiments/odin-studio/.build/mf-probe/` (gitignored) |

The Odin code in §1, §2 and §5.7 is the code that compiled and ran; its output is quoted in
§7. The C++ probes were used to pin down behaviour that the Odin probe only assumes
(stride at odd widths, flag values, failure modes).

---

## 0. What to build (short version)

1. On the worker thread: `CoInitializeEx(nil, .MULTITHREADED)` once, `MFStartup(MF_VERSION,
   MFSTARTUP_LITE)` once for the process, in that order.
2. `MFCreateAttributes`, set `MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING = 1`
   (plus `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS = 1`), `MFCreateSourceReaderFromURL`,
   then release the attributes.
3. Select only the video stream: `SetStreamSelection(ALL, FALSE)` then
   `SetStreamSelection(FIRST_VIDEO_STREAM, TRUE)`.
4. Read the native type once: frame size, pixel aspect ratio, frame rate, duration.
5. Set a `MFVideoFormat_RGB32` output type at **640×H** (H derived from the native size and
   PAR, rounded to even). `MF_MT_FRAME_RATE` is optional. Never set
   `MF_MT_DEFAULT_STRIDE`.
6. Seek with `SetCurrentPosition(GUID_NULL, VT_I8 = 100 ns)`, then read forward, discarding
   samples until the target and keeping the newest sample with `ts <= target`.
7. Copy rows with the pitch from `IMF2DBuffer::Lock2D` (do **not** assume `width*4`), in
   B,G,R,X byte order.
8. Release the reader before `MFShutdown` / `CoUninitialize`.

Measured on this machine, one warm reader, 640×360 output: a seek + first frame costs
**≈ 30–80 ms**; each additional decoded frame **≈ 3.2–3.5 ms**; a 25–30-frame GOP preroll
**≈ 80 ms**. So the break-even between "seek" and "decode forward" is roughly 20 frames.

---

## 1. Odin declarations

### 1.1 Base types

`core:sys/windows` already provides everything except a usable `PROPVARIANT`:

| Odin | Underlying | Notes |
| --- | --- | --- |
| `win32.GUID` | `struct { Data1: DWORD, Data2: WORD, Data3: WORD, Data4: [8]BYTE }` | 16 bytes, 4-byte aligned — `types.odin:3004-3009` |
| `win32.HRESULT` | `distinct LONG` (= `i32`) | test success with `i32(hr) >= 0` — `types.odin:25` |
| `win32.DWORD` | `c_ulong` (u32) | `types.odin:18` |
| `win32.BOOL` | `distinct b32` | `types.odin:47` |
| `win32.LONG` | `c_long` (i32) | `types.odin:54` |
| `win32.LPCWSTR` | `wstring` = `cstring16` = `[^]u16` | `types.odin:110`, `:118` |
| `win32.IUnknown` / `win32.IUnknown_VTable` | QueryInterface/AddRef/Release | `ole32.odin:28-38` |
| `win32.CoInitializeEx(reserved: rawptr, co_init: COINIT)` | `COINIT.MULTITHREADED = 0` | `ole32.odin:21-26`, `:45` |

`core:sys/windows` also has `REFGUID :: GUID` **by value** (`types.odin:3024`) while
`REFIID :: ^GUID` (`types.odin:3022`). Both work on Win64 because a 16-byte struct is passed
by reference under the Microsoft x64 ABI, but the declarations below use `^GUID`
explicitly: it matches C's `const GUID *` and leaves no ABI ambiguity.

### 1.2 `PROPVARIANT` — do not use the core one

`core:sys/windows` declares a 16-byte placeholder:

```odin
// types.odin:4160-4163
// NOTE(ftphikari): bigger definition of this struct is ignored
PROPVARIANT :: struct {
	decVal: DECIMAL,
}
```

The real Win64 `PROPVARIANT` is **24 bytes** — `propidlbase.h:302-392`:

```c
struct tagPROPVARIANT {
  union {
    struct tag_inner_PROPVARIANT {
      VARTYPE vt;            /* propidlbase.h:307 */
      PROPVAR_PAD1 wReserved1;
      PROPVAR_PAD2 wReserved2;
      PROPVAR_PAD3 wReserved3;
      union { ... LARGE_INTEGER hVal; ... };   /* propidlbase.h:322 */
    };
    DECIMAL decVal;
  };
};
```

8 bytes of `vt` + pads, then a 16-byte union (`hVal` is a `LARGE_INTEGER`, `uhVal` a
`ULARGE_INTEGER`, and `DECIMAL` forces the union to 16 bytes). `sizeof(PROPVARIANT) == 24`
was confirmed by the probe. Passing the 16-byte core stub to `SetCurrentPosition` reads
past its end and `vt` is at the wrong offset — declare your own:

```odin
PROPVARIANT :: struct #align(8) {
	vt:         u16,
	wReserved1: u16,
	wReserved2: u16,
	wReserved3: u16,
	value: struct #raw_union {
		hVal:  i64,   // LARGE_INTEGER.QuadPart, VT_I8
		uhVal: u64,   // ULARGE_INTEGER.QuadPart, VT_UI8
		pad:   [2]u64,
	},
}

VT_I8  :: u16(20)
VT_UI8 :: u16(21)   // MF_PD_DURATION arrives as this
```

Zero the whole struct before use (Odin's `PROPVARIANT{}` does that). `VT_I8`/`VT_UI8`
own no allocation, so you do not have to call `PropVariantClear`; calling it on the value
you received from `GetPresentationAttribute` is safe and harmless.

### 1.3 Vtable layout

Odin models COM as a struct whose first field is the vtable pointer. The repo's existing
style (`src/recorder/wgc.odin:44-53`) is a flat vtable with QueryInterface/AddRef/Release
first; the core `#raw_union`/`#subtype` form is equivalent and is what is used below
(`core:sys/windows/types.odin:4235-4242`). Both compile; the probe used the `#subtype`
form and `reader->Method(...)` call syntax.

Slot numbers below are 0-based from `QueryInterface`; the "own" index is what matters if
you ever compare against a `.h` file.

#### `IUnknown` — slots 0–2

| Slot | Method | C signature |
| --- | --- | --- |
| 0 | `QueryInterface` | `HRESULT (This, REFIID, void **)` |
| 1 | `AddRef` | `ULONG (This)` |
| 2 | `Release` | `ULONG (This)` |

#### `IMFAttributes` — slots 3–32 (30 own methods), `mfobjects.h:310-434`, vtable `:441-643`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | `GetItem` | `(REFGUID, PROPVARIANT*)` |
| 4 | 2 | `GetItemType` | `(REFGUID, MF_ATTRIBUTE_TYPE*)` |
| 5 | 3 | `CompareItem` | `(REFGUID, REFPROPVARIANT, BOOL*)` |
| 6 | 4 | `Compare` | `(IMFAttributes*, MF_ATTRIBUTES_MATCH_TYPE, BOOL*)` |
| 7 | 5 | `GetUINT32` | `(REFGUID, UINT32*)` |
| 8 | 6 | `GetUINT64` | `(REFGUID, UINT64*)` |
| 9 | 7 | `GetDouble` | `(REFGUID, double*)` |
| 10 | 8 | `GetGUID` | `(REFGUID, GUID*)` |
| 11 | 9 | `GetStringLength` | `(REFGUID, UINT32*)` |
| 12 | 10 | `GetString` | `(REFGUID, LPWSTR, UINT32, UINT32*)` |
| 13 | 11 | `GetAllocatedString` | `(REFGUID, LPWSTR*, UINT32*)` |
| 14 | 12 | `GetBlobSize` | `(REFGUID, UINT32*)` |
| 15 | 13 | `GetBlob` | `(REFGUID, UINT8*, UINT32, UINT32*)` |
| 16 | 14 | `GetAllocatedBlob` | `(REFGUID, UINT8**, UINT32*)` |
| 17 | 15 | `GetUnknown` | `(REFGUID, REFIID, void**)` |
| 18 | 16 | `SetItem` | `(REFGUID, REFPROPVARIANT)` |
| 19 | 17 | `DeleteItem` | `(REFGUID)` |
| 20 | 18 | `DeleteAllItems` | `()` |
| 21 | 19 | **`SetUINT32`** | `(REFGUID, UINT32)` |
| 22 | 20 | **`SetUINT64`** | `(REFGUID, UINT64)` |
| 23 | 21 | `SetDouble` | `(REFGUID, double)` |
| 24 | 22 | **`SetGUID`** | `(REFGUID, REFGUID)` |
| 25 | 23 | `SetString` | `(REFGUID, LPCWSTR)` |
| 26 | 24 | `SetBlob` | `(REFGUID, const UINT8*, UINT32)` |
| 27 | 25 | `SetUnknown` | `(REFGUID, IUnknown*)` |
| 28 | 26 | `LockStore` | `()` |
| 29 | 27 | `UnlockStore` | `()` |
| 30 | 28 | `GetCount` | `(UINT32*)` |
| 31 | 29 | `GetItemByIndex` | `(UINT32, GUID*, PROPVARIANT*)` |
| 32 | 30 | `CopyAllItems` | `(IMFAttributes*)` |

#### `IMFMediaType` — slots 33–37 (5 own), `mfobjects.h:2123-2144`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 33 | 1 | `GetMajorType` | `(GUID*)` |
| 34 | 2 | `IsCompressedFormat` | `(BOOL*)` |
| 35 | 3 | `IsEqual` | `(IMFMediaType*, DWORD*)` |
| 36 | 4 | `GetRepresentation` | `(GUID, LPVOID*)` |
| 37 | 5 | `FreeRepresentation` | `(GUID, LPVOID)` |

`IMFMediaType` *is* an `IMFAttributes`, so `SetGUID`/`SetUINT64` above are just the
attribute slots.

#### `IMFSourceReader` — slots 3–12 (10 own), `mfreadwrite.h:356-434`, vtable `:441-557`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | `GetStreamSelection` | `(DWORD, BOOL*)` |
| 4 | 2 | **`SetStreamSelection`** | `(DWORD, BOOL)` |
| 5 | 3 | **`GetNativeMediaType`** | `(DWORD, DWORD, IMFMediaType**)` |
| 6 | 4 | **`GetCurrentMediaType`** | `(DWORD, IMFMediaType**)` |
| 7 | 5 | **`SetCurrentMediaType`** | `(DWORD, DWORD *pdwReserved, IMFMediaType*)` |
| 8 | 6 | **`SetCurrentPosition`** | `(REFGUID, REFPROPVARIANT)` |
| 9 | 7 | **`ReadSample`** | `(DWORD, DWORD, DWORD*, DWORD*, LONGLONG*, IMFSample**)` |
| 10 | 8 | `Flush` | `(DWORD)` |
| 11 | 9 | `GetServiceForStream` | `(DWORD, REFGUID, REFIID, LPVOID*)` |
| 12 | 10 | **`GetPresentationAttribute`** | `(DWORD, REFGUID, PROPVARIANT*)` |

#### `IMFSample` — slots 33–46 (14 own), `mfobjects.h:938-989`

(It derives from `IMFAttributes`, so its own methods start after slot 32.)

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 33 | 1 | `GetSampleFlags` | `(DWORD*)` |
| 34 | 2 | `SetSampleFlags` | `(DWORD)` |
| 35 | 3 | **`GetSampleTime`** | `(LONGLONG*)` |
| 36 | 4 | `SetSampleTime` | `(LONGLONG)` |
| 37 | 5 | `GetSampleDuration` | `(LONGLONG*)` |
| 38 | 6 | `SetSampleDuration` | `(LONGLONG)` |
| 39 | 7 | `GetBufferCount` | `(DWORD*)` |
| 40 | 8 | **`GetBufferByIndex`** | `(DWORD, IMFMediaBuffer**)` |
| 41 | 9 | `ConvertToContiguousBuffer` | `(IMFMediaBuffer**)` |
| 42 | 10 | `AddBuffer` | `(IMFMediaBuffer*)` |
| 43 | 11 | `RemoveBufferByIndex` | `(DWORD)` |
| 44 | 12 | `RemoveAllBuffers` | `()` |
| 45 | 13 | **`GetTotalLength`** | `(DWORD*)` |
| 46 | 14 | `CopyToBuffer` | `(IMFMediaBuffer*)` |

#### `IMFMediaBuffer` — slots 3–7 (5 own), `mfobjects.h:798-821`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | `Lock` | `(BYTE**, DWORD*, DWORD*)` |
| 4 | 2 | `Unlock` | `()` |
| 5 | 3 | `GetCurrentLength` | `(DWORD*)` |
| 6 | 4 | `SetCurrentLength` | `(DWORD)` |
| 7 | 5 | `GetMaxLength` | `(DWORD*)` |

#### `IMF2DBuffer` — slots 3–9 (7 own), `mfobjects.h:1452-1486`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | **`Lock2D`** | `(BYTE**, LONG*)` |
| 4 | 2 | **`Unlock2D`** | `()` |
| 5 | 3 | `GetScanline0AndPitch` | `(BYTE**, LONG*)` |
| 6 | 4 | `IsContiguousFormat` | `(BOOL*)` |
| 7 | 5 | `GetContiguousLength` | `(DWORD*)` |
| 8 | 6 | `ContiguousCopyTo` | `(BYTE*, DWORD)` |
| 9 | 7 | `ContiguousCopyFrom` | `(const BYTE*, DWORD)` |

**`IMF2DBuffer` is required, not optional.** The output type carries no
`MF_MT_DEFAULT_STRIDE` (the probe found it absent for every negotiated RGB32 type,
including when we explicitly set it), and the actual pitch is padded to a 64-byte
multiple: 641 px wide gives pitch 2624 while `width*4` is 2564 (see §7.4). `640*4 = 2560`
happens to be padding-free, but relying on that is fragile — always take the pitch from
`Lock2D`.

### 1.4 The Odin code

```odin
package mf

import win32 "core:sys/windows"

foreign import mfplat "system:mfplat.lib"
foreign import mfreadwrite "system:mfreadwrite.lib"

GUID :: win32.GUID
HRESULT :: win32.HRESULT

succeeded :: proc(hr: HRESULT) -> bool { return i32(hr) >= 0 }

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

IMF2DBuffer :: struct #raw_union {
	#subtype IUnknown: win32.IUnknown,
	using vtbl: ^IMF2DBuffer_VTable,
}
IMF2DBuffer_VTable :: struct {
	using IUnknown_VTable: win32.IUnknown_VTable,

	Lock2D:               proc "system" (this: ^IMF2DBuffer, scanline0: ^[^]u8, pitch: ^i32) -> HRESULT,
	Unlock2D:             proc "system" (this: ^IMF2DBuffer) -> HRESULT,
	GetScanline0AndPitch: proc "system" (this: ^IMF2DBuffer, scanline0: ^[^]u8, pitch: ^i32) -> HRESULT,
	IsContiguousFormat:   proc "system" (this: ^IMF2DBuffer, contiguous: ^win32.BOOL) -> HRESULT,
	GetContiguousLength:  proc "system" (this: ^IMF2DBuffer, length: ^u32) -> HRESULT,
	ContiguousCopyTo:     proc "system" (this: ^IMF2DBuffer, dest: [^]u8, dest_size: u32) -> HRESULT,
	ContiguousCopyFrom:   proc "system" (this: ^IMF2DBuffer, src: [^]u8, src_size: u32) -> HRESULT,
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
	MFStartup          :: proc(version: u32, flags: u32) -> HRESULT ---
	MFShutdown         :: proc() -> HRESULT ---
	MFCreateAttributes :: proc(attributes: ^^IMFAttributes, initial_size: u32) -> HRESULT ---
	MFCreateMediaType  :: proc(media_type: ^^IMFMediaType) -> HRESULT ---
}

@(default_calling_convention = "system")
foreign mfreadwrite {
	MFCreateSourceReaderFromURL :: proc(url: win32.LPCWSTR, attributes: ^IMFAttributes, reader: ^^IMFSourceReader) -> HRESULT ---
}
```

Notes that are easy to get wrong:

* `this` must be `^IMFAttributes` (or the derived type) in **every** method, including the
  inherited ones — a `^IMFSourceReader` vtable whose inherited `QueryInterface` takes
  `^IUnknown` still works because the pointers are identical, but keeping the declared
  type makes `->` calls type-check and catches copy/paste mistakes.
* `SetCurrentMediaType`'s second parameter `pdwReserved` is reserved and **must be `nil`**
  (`mfreadwrite.h:390`).
* Synchronous `ReadSample` requires non-null `pdwStreamFlags` and `ppSample` (`E_POINTER`
  otherwise); `pdwActualStreamIndex` and `pllTimestamp` may be null.
* The whole struct is a single pointer at offset 0 (`#raw_union`), so `size_of(IMFSourceReader) == 8`
  and `reader` can be stored in a plain Handle struct.

---

## 2. Imports, constants, MF version

`mfplat.lib` and `mfreadwrite.lib` are import libraries that ship with the SDK; the
GUIDs are defined by us (no `mfuuid.lib` needed, and there is no `mfuuid.dll` runtime).

| Item | Value | Header |
| --- | --- | --- |
| `MF_SDK_VERSION` | `0x0002` | `mfapi.h:31` |
| `MF_API_VERSION` | `0x0070` | `mfapi.h:39` |
| `MF_VERSION` | `0x00020070` | `mfapi.h:40` |
| `MFSTARTUP_NOSOCKET` | `0x1` | `mfapi.h:45` |
| `MFSTARTUP_LITE` | `0x1` | `mfapi.h:46` |
| `MFSTARTUP_FULL` | `0` | `mfapi.h:47` |

```odin
MF_VERSION      :: u32(0x0002_0070)
MFSTARTUP_LITE  :: u32(0x0001)
```

`MFStartup(MF_VERSION, MFSTARTUP_LITE)` is what BUI uses
(`vendor/bui/kit/intern/image/movie_mf.c:115`); `MFSTARTUP_LITE` skips the sockets library
which we do not need. The docs require `MF_VERSION` for the version parameter, and one
`MFShutdown` per `MFStartup` (`mfapi.h:59-96`, MFStartup docs).

Function signatures (`mfapi.h:70`, `:96`, `:1830-1833`, `:3798-3800`,
`mfreadwrite.h:277-280`):

```c
HRESULT MFStartup(ULONG Version, DWORD dwFlags);
HRESULT MFShutdown(void);
HRESULT MFCreateAttributes(IMFAttributes **ppMFAttributes, UINT32 cInitialSize);
HRESULT MFCreateMediaType(IMFMediaType **ppMFType);
HRESULT MFCreateSourceReaderFromURL(LPCWSTR pwszURL, IMFAttributes *pAttributes,
                                    IMFSourceReader **ppSourceReader);
```

`MFCreateSourceReaderFromURL` accepts a plain Win32 path or a `file:///` URL. Paths with
spaces and non-ASCII characters work (verified, §7.6). Strip `\\?\` extended-length
prefixes first — the Rust decoder does exactly that
(`crates/video-decode/src/media_foundation.rs:1169-1184`) because MF's URL parser does not
understand them.

Use `win32.utf8_to_wstring_alloc` (or `utf8_to_wstring_buf`) for the path:
`utf8_to_utf16_alloc` returns `text[:n]` with the trailing NUL **trimmed from the slice**
(`core:sys/windows/util.odin:90-102`), so passing `raw_data` of that slice only works
because the allocation happens to keep the NUL one element past the end. The `wstring`
helper returns the pointer to that NUL-terminated allocation and cannot be misused.

---

## 3. GUIDs

All values below were printed by the probe from the SDK headers, so they can be copied
verbatim. Format is `Data1, Data2, Data3, Data4[8]`.

### 3.1 Media types and formats

| Constant | GUID | Header |
| --- | --- | --- |
| `MFMediaType_Video` | `73646976-0000-0010-8000-00AA00389B71` | `mfapi.h:3699-3700` |
| `MFVideoFormat_RGB32` | `00000016-0000-0010-8000-00AA00389B71` | `mfapi.h:2248` (via `D3DFMT_X8R8G8B8 = 22`, `mfapi.h:2235`) |
| `MFVideoFormat_ARGB32` | `00000015-...` (21) | `mfapi.h:2249`, `:2234` |
| `MFVideoFormat_NV12` | `3231564E-0000-0010-8000-00AA00389B71` | `mfapi.h:2264` (`FCC('NV12')`) |

`MFVideoFormat_RGB32` is *not* a FOURCC: its first DWORD is the D3DFORMAT value 22,
expanded by `DEFINE_MEDIATYPE_GUID` (`mfapi.h:2217-2221`).

### 3.2 Media-type attributes

| Constant | GUID | Header |
| --- | --- | --- |
| `MF_MT_MAJOR_TYPE` | `48EBA18E-F8C9-4687-BF11-0A74C9F96A8F` | `mfapi.h:2606-2608` |
| `MF_MT_SUBTYPE` | `F7E34C9A-42E8-4714-B74B-CB29D72C35E5` | `mfapi.h:2610-2612` |
| `MF_MT_FRAME_SIZE` | `1652C33D-D6B2-4012-B834-72030849A37D` | `mfapi.h:3065-3067` |
| `MF_MT_FRAME_RATE` | `C459A2E8-3D2C-4E44-B132-FEE5156C7BB0` | `mfapi.h:3069-3071` |
| `MF_MT_PIXEL_ASPECT_RATIO` | `C6376A1E-8D0A-4027-BE45-6D9A0AD39BB6` | `mfapi.h:3073-3075` |
| `MF_MT_DEFAULT_STRIDE` | `644B4E48-1E02-4516-B0EB-C01CA9D49AC6` | `mfapi.h:3269-3271` |
| `MF_MT_INTERLACE_MODE` | `E2724BB8-E676-4806-B4B2-A8D6EFB44CCD` | `mfapi.h:3120-3122` |
| `MF_MT_YUV_MATRIX` | `3E23D450-2C75-4D25-A00E-B91670D12327` | `mfapi.h:3211-3213` |
| `MF_MT_VIDEO_NOMINAL_RANGE` | `C21B8EE5-B956-4071-8DAF-325EDF5CAB11` | `mfapi.h:3219-3221` |
| `MF_MT_VIDEO_ROTATION` | `C380465D-2271-428C-9B83-ECEA3B4A85C1` | `mfapi.h:2705-2717` |

`MF_MT_FRAME_SIZE` is `HI32(width) | LO32(height)`; `MF_MT_FRAME_RATE` and
`MF_MT_PIXEL_ASPECT_RATIO` are `HI32(numerator) | LO32(denominator)` (`mfapi.h:3065`,
`:3069`, `:3073`). `MF_MT_DEFAULT_STRIDE` is documented as UINT32 to be read as INT32;
negative means bottom-up (`mfapi.h:3269`, and the attribute docs).

### 3.3 Reader attributes and presentation descriptor

| Constant | GUID | Header |
| --- | --- | --- |
| `MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING` | `0F81DA2C-B537-4672-A8B2-A681B17307A3` | `mfreadwrite.h:296` |
| `MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING` | `FB394F3D-CCF1-42EE-BBB3-F9B845D5681D` | `mfreadwrite.h:294` |
| `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS` | `A634A91C-822B-41B9-A494-4DE4643612B0` | `mfreadwrite.h:2071` |
| `MF_SOURCE_READER_DISABLE_DXVA` | `AA456CFD-3943-4A1E-A77D-1838C0EA2E35` | `mfreadwrite.h:291` |
| `MF_SOURCE_READER_D3D_MANAGER` | `EC822DA2-E1E9-4B29-A0D8-563C719F5269` | `mfreadwrite.h:290` |
| `MF_PD_DURATION` | `6C990D33-BB8E-477A-8598-0D5D96FCD88A` | `mfidl.h:6195` |

Careful with `0F81DA2C`: the header writes it as `0xf81da2c` (seven hex digits), which is
`0x0F81DA2C`, not `0xF81DA2C0`.

### 3.4 Odin constants

```odin
MFMediaType_Video := GUID{0x73646976, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_RGB32 := GUID{0x00000016, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}
MFVideoFormat_NV12 := GUID{0x3231564E, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}}

MF_MT_MAJOR_TYPE := GUID{0x48EBA18E, 0xF8C9, 0x4687, {0xBF, 0x11, 0x0A, 0x74, 0xC9, 0xF9, 0x6A, 0x8F}}
MF_MT_SUBTYPE := GUID{0xF7E34C9A, 0x42E8, 0x4714, {0xB7, 0x4B, 0xCB, 0x29, 0xD7, 0x2C, 0x35, 0xE5}}
MF_MT_FRAME_SIZE := GUID{0x1652C33D, 0xD6B2, 0x4012, {0xB8, 0x34, 0x72, 0x03, 0x08, 0x49, 0xA3, 0x7D}}
MF_MT_FRAME_RATE := GUID{0xC459A2E8, 0x3D2C, 0x4E44, {0xB1, 0x32, 0xFE, 0xE5, 0x15, 0x6C, 0x7B, 0xB0}}
MF_MT_PIXEL_ASPECT_RATIO := GUID{0xC6376A1E, 0x8D0A, 0x4027, {0xBE, 0x45, 0x6D, 0x9A, 0x0A, 0xD3, 0x9B, 0xB6}}
MF_MT_DEFAULT_STRIDE := GUID{0x644B4E48, 0x1E02, 0x4516, {0xB0, 0xEB, 0xC0, 0x1C, 0xA9, 0xD4, 0x9A, 0xC6}}
MF_MT_INTERLACE_MODE := GUID{0xE2724BB8, 0xE676, 0x4806, {0xB4, 0xB2, 0xA8, 0xD6, 0xEF, 0xB4, 0x4C, 0xCD}}
MF_MT_YUV_MATRIX := GUID{0x3E23D450, 0x2C75, 0x4D25, {0xA0, 0x0E, 0xB9, 0x16, 0x70, 0xD1, 0x23, 0x27}}
MF_MT_VIDEO_NOMINAL_RANGE := GUID{0xC21B8EE5, 0xB956, 0x4071, {0x8D, 0xAF, 0x32, 0x5E, 0xDF, 0x5C, 0xAB, 0x11}}

MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING := GUID{0x0F81DA2C, 0xB537, 0x4672, {0xA8, 0xB2, 0xA6, 0x81, 0xB1, 0x73, 0x07, 0xA3}}
MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING := GUID{0xFB394F3D, 0xCCF1, 0x42EE, {0xBB, 0xB3, 0xF9, 0xB8, 0x45, 0xD5, 0x68, 0x1D}}
MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS := GUID{0xA634A91C, 0x822B, 0x41B9, {0xA4, 0x94, 0x4D, 0xE4, 0x64, 0x36, 0x12, 0xB0}}
MF_PD_DURATION := GUID{0x6C990D33, 0xBB8E, 0x477A, {0x85, 0x98, 0x0D, 0x5D, 0x96, 0xFC, 0xD8, 0x8A}}

IID_IMF2DBuffer := GUID{0x7DC9D5F9, 0x9ED9, 0x44EC, {0x9B, 0xBF, 0x06, 0x00, 0xBB, 0x58, 0x9F, 0xBB}}  // mfobjects.h:1452
```

Stream/flag constants (`mfreadwrite.h:304-332`):

```odin
MF_SOURCE_READER_ALL_STREAMS        :: u32(0xFFFF_FFFE)
MF_SOURCE_READER_FIRST_VIDEO_STREAM :: u32(0xFFFF_FFFC)  // keep unsigned!
MF_SOURCE_READER_MEDIASOURCE        :: u32(0xFFFF_FFFF)

MF_SOURCE_READERF_ERROR                  :: u32(0x0000_0001)
MF_SOURCE_READERF_ENDOFSTREAM            :: u32(0x0000_0002)
MF_SOURCE_READERF_NEWSTREAM              :: u32(0x0000_0004)
MF_SOURCE_READERF_NATIVEMEDIATYPECHANGED :: u32(0x0000_0010)
MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED :: u32(0x0000_0020)
MF_SOURCE_READERF_STREAMTICK             :: u32(0x0000_0100)
MF_SOURCE_READERF_ALLEFFECTSREMOVED      :: u32(0x0000_0200)
```

> **The Rust reference has `ERROR` and `ENDOFSTREAM` swapped.**
> `crates/video-decode/src/media_foundation.rs:870-871` defines
> `ENDOFSTREAM = 0x1` / `ERROR = 0x2`; the header (`mfreadwrite.h:306-307`) and the probe
> say `ERROR = 0x1`, `ENDOFSTREAM = 0x2`. That code therefore reports a normal
> end-of-stream as `Err("Stream error")` and a real stream error as a clean end. Do not
> copy those constants.

---

## 4. Output setup

### 4.1 Exact sequence

```odin
// per worker thread
win32.CoInitializeEx(nil, .MULTITHREADED)
// once for the process
MFStartup(MF_VERSION, MFSTARTUP_LITE)

attrs: ^IMFAttributes
MFCreateAttributes(&attrs, 4)
attrs->SetUINT32(&MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING, 1)
attrs->SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)

path_w := win32.utf8_to_wstring_alloc(path, context.allocator) // NUL-terminated wstring
reader: ^IMFSourceReader
MFCreateSourceReaderFromURL(path_w, attrs, &reader)
attrs->Release()          // safe immediately; verified

reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, false)
reader->SetStreamSelection(MF_SOURCE_READER_FIRST_VIDEO_STREAM, true)

native: ^IMFMediaType
reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, &native)
// read MF_MT_FRAME_SIZE, MF_MT_PIXEL_ASPECT_RATIO, MF_MT_FRAME_RATE, MF_MT_VIDEO_ROTATION
native->Release()

out_h := int(math.round(f64(640) * f64(src_h) * f64(par_d) / (f64(src_w) * f64(par_n))))
out_h &~= 1

mt: ^IMFMediaType
MFCreateMediaType(&mt)
mt->SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
mt->SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_RGB32)
mt->SetUINT64(&MF_MT_FRAME_SIZE, (u64(640) << 32) | u64(out_h))
mt->SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, (u64(1) << 32) | 1)   // optional but harmless
mt->SetUINT32(&MF_MT_INTERLACE_MODE, 2)                        // MFVideoInterlace_Progressive, optional
reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, nil, mt)
mt->Release()
```

Why each piece:

* **`MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING` is mandatory for scaling.** With
  no processing attribute, or with only `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS`,
  `SetCurrentMediaType(RGB32)` fails with `MF_E_INVALIDMEDIATYPE = 0xC00D36B4`. With only
  `MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING` (the Windows 7 path) RGB32 is accepted **only
  at the native size**; 640×360 still fails. Only the advanced attribute accepts 640×360
  (and 1280×720, 2×2, 1921×1081 — the video processor scales both ways). Advanced
  processing needs Windows 8 or later (`mfreadwrite.h:295-298`); on Windows 7 only the
  native-size conversion exists.
* **Do not set both processing attributes.** `MFCreateSourceReaderFromURL` fails with
  `E_INVALIDARG = 0x80070057` (the two paths configure the pipeline differently).
* `MF_READWRITE_DISABLE_CONVERTERS` must be left at its default `FALSE`; the docs state
  that advanced processing requires it (`MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING`
  docs).
* `MF_MT_FRAME_RATE` is **not required**. All three variants (size only; size+rate;
  size+rate+PAR) were accepted, and the reader fills `60/1` from the source. Set it only
  if you want frame-rate conversion; be aware the probe asked for 30/1 and still received
  60 fps samples with `MF_MT_FRAME_RATE` absent from the negotiated type, so do not rely
  on conversion.
* `MF_MT_PIXEL_ASPECT_RATIO = 1/1` matches the output geometry you computed. MF accepts it
  but drops it from the negotiated type; that is fine.
* `MF_MT_INTERLACE_MODE = MFVideoInterlace_Progressive (2)` asks the video processor to
  deinterlace. The fixture is progressive (`MFVideoInterlace_MixedInterlaceOrProgressive =
  7` on the native type, `2` on the output); setting it is harmless and helps interlaced
  sources.
* **Never set `MF_MT_DEFAULT_STRIDE`.** It is dropped from the negotiated type, and a
  negative value made the reader drop `MF_MT_FRAME_RATE` from the type as well (probe
  §7.4). Read the stride from `IMF2DBuffer` at copy time instead.

### 4.2 Deriving H

```odin
par_n, par_d := u32(1), u32(1)   // default 1:1 when MF_MT_PIXEL_ASPECT_RATIO is absent
if succeeded(native->GetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, &v)) {
	par_n = u32(v >> 32); par_d = u32(v)
	if par_n == 0 || par_d == 0 { par_n, par_d = 1, 1 }
}
display_w := f64(src_w) * f64(par_n) / f64(par_d)
h := int(math.round(f64(640) * f64(src_h) / display_w))
h &~= 1                     // even
if h < 2 { h = 2 }
```

For 1920×1080 with PAR 1:1 → 360. Equivalent integer form:
`h = round(640 * src_h * par_d / (src_w * par_n))`.

Even height is our own requirement (it keeps later 4:2:0 work simple); Media Foundation
itself accepted 640×361 and 641×361 without complaint.

### 4.3 RGB32 memory layout

* **Byte order is B, G, R, X** — i.e. `DXGI_FORMAT_B8G8R8X8_UNORM` / `D3DFMT_X8R8G8B8`.
  `mfapi.h:2248` defines `MFVideoFormat_RGB32` from `D3DFMT_X8R8G8B8`; the DXGI name for
  the same memory order is `DXGI_FORMAT_B8G8R8X8_UNORM = 88`
  (`shared/dxgiformat.h:101`). Verified empirically: the first pixel of the fixture is
  `24 1F 1F FF` = B=0x24, G=0x1F, R=0x1F, X=0xFF, and a 32-bpp BI_RGB BMP written
  straight from the buffer matches ffmpeg's RGB output (RMSE ≈ 1 %, which is the
  scaling/chroma-upsampling difference).
* The **X byte is 0xFF**, so the buffer can be uploaded directly as BGRA with opaque
  alpha.
* **Orientation:** `Lock2D` returns a pointer to the *top row as presented* and a pitch
  that may be negative; positive pitch = top-down (`IMF2DBuffer::Lock2D` docs,
  `mfobjects.h:1456-1460`). `scan0 + pitch*row` therefore walks the image top-to-bottom for
  either sign — do not reject a negative pitch. Every probe here returned a positive pitch
  (top-down).
* **`MF_MT_DEFAULT_STRIDE` is absent** on the negotiated RGB32 type in every case (probe
  §7.4). `MF_MT_DEFAULT_STRIDE` describes a *contiguous* image with no row padding; the
  real surface pitch comes from `Lock2D` and may include padding. If you want to read it
  anyway (e.g. to log what the type claims):

  ```odin
  stride: u32
  if succeeded(cur->GetUINT32(&MF_MT_DEFAULT_STRIDE, &stride)) {
	signed_stride := i32(stride)   // > 0 top-down, < 0 bottom-up (mfapi.h:3269)
	_ = signed_stride
  }
  ```

  Do not use it to index the buffer when the buffer exposes `IMF2DBuffer` — use the
  `Lock2D` pitch.

### 4.4 Reading pixels

```odin
buffer: ^IMFMediaBuffer
sample->GetBufferByIndex(0, &buffer)              // one buffer for all video samples here

raw2d: rawptr
buffer->QueryInterface(&IID_IMF2DBuffer, &raw2d)
buffer2d := cast(^IMF2DBuffer)raw2d

scan0: [^]u8
pitch: i32
buffer2d->Lock2D(&scan0, &pitch)

// copy width*4 bytes per row; do not use GetCurrentLength as a row size
for row in 0 ..< int(height) {
	src := rawptr(uintptr(scan0) + uintptr(pitch * i32(row)))
	dst := out_rgb[row * width * 4:]
	copy(dst, mem.byte_slice(src, int(width) * 4))
}

buffer2d->Unlock2D()
buffer2d->Release()
buffer->Release()
```

* Do **not** call `IMFMediaBuffer::Lock` or `ConvertToContiguousBuffer` while the `Lock2D`
  lock is held: `Lock` fails while `Lock2D` is held and vice versa (documented on
  `Lock2D`; we hit it — `ConvertToContiguousBuffer` + `Lock` returned length 0 while
  `Lock2D` was active).
* `ConvertToContiguousBuffer` is unnecessary: `GetBufferByIndex(0)` already exposes
  `IMF2DBuffer`, is contiguous (`IsContiguousFormat` true), and `GetBufferCount` is 1.
* `GetCurrentLength` is not `pitch * height`: at 2×360 it reported `2880`
  (`width*4*height`) while `GetMaxLength` was `23040` (`pitch*height`). Use the pitch.

---

## 5. Seek semantics

### 5.1 The call

```odin
position := PROPVARIANT{ vt = VT_I8 }     // zero everything else
position.value.hVal = t100                // 100 ns units
null_guid: GUID                            // GUID_NULL, all zeroes
hr := reader->SetCurrentPosition(&null_guid, &position)
```

`GUID_NULL` means the position is in 100-nanosecond units and the variant must be
`VT_I8` (`IMFSourceReader::SetCurrentPosition` docs; `mfreadwrite.h:394-398`). This is
exactly what BUI does (`movie_mf.c:405-414`) and what the Rust decoder does
(`media_foundation.rs:978-1000`).

Seconds → 100 ns: `t100 = i64(seconds * 1e7 + 0.5)`. Do the arithmetic in `i64`
afterwards; never compare float seconds with returned 100 ns timestamps (see §5.4).

### 5.2 Where does a seek land?

**At the keyframe at or before the requested time.** The docs say so, and the probe
confirms it:

| Seek target | First sample after seek | Frames to discard to reach target |
| --- | --- | --- |
| 0.5 s | 0.0 s | 30 (60 fps, 1 s GOP) |
| 0.9 s | 0.0 s | 54 |
| 10.0 s | 10.0 s | 0 |
| 10.4 s | 10.0 s | 24 |
| 0.0167 s | 0.0 s | 2 |
| 20.0 s | 20.0 s | 0 |

The fixture has a 1-second GOP, so a seek can require up to ~60 decoded frames before the
target. Keyframe spacing varies per file and within a file; never assume a constant
distance.

### 5.3 Discarding to the target

```odin
held: ^IMFSample = nil
held_ts: i64 = -1
for {
	stream, flags: u32
	ts: i64
	sample: ^IMFSample
	hr = reader->ReadSample(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, &stream, &flags, &ts, &sample)
	if !succeeded(hr) { break }

	if flags & MF_SOURCE_READERF_ERROR != 0 { break }
	if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
		if sample != nil { sample->Release() }
		break
	}
	if sample == nil { continue }          // stream tick / gap

	sample_ts: i64
	sample->GetSampleTime(&sample_ts)
	if sample_ts > target { sample->Release(); break }

	if held != nil { held->Release() }     // VFR: keep the newest at/below target
	held = sample
	held_ts = sample_ts
}
```

* "Exact frame at time t" = the newest sample with `ts <= t` — the frame the video is
  actually showing at that instant. Read one sample past the target to know you have it.
* Do not `memcpy` samples you are about to discard; `GetBufferByIndex`/`Lock2D` only on
  the chosen sample. The measured 157 ms for a 25-frame preroll already excludes pixel
  copies — the cost is decode, not copy — but locking every discarded frame would add an
  extra lock/unlock per frame for nothing.
* At end of stream, keep the last held sample (the last frame holds on screen), matching
  the Rust `FrameRequests::stopped` behaviour.
* If the target is inside the current GOP and ahead of the decode position, decoding
  forward is cheaper than another seek: ~3.4 ms/frame vs ~30–80 ms/seek, i.e. seek only
  when the target is more than ~20 frames away or behind.

### 5.4 Timestamps and frame numbers

Timestamps are **rounded** to 100 ns, not truncated: at 60 fps the sequence is
`0, 166667, 333333, 500000, 666667, 833333, 1000000, 1166667`, while
`floor(n * 1e7/60)` would give `0, 166666, 333333, 500000, 666666, 833333, 1000000,
1166666`. Consequences:

* `ts=333333` with `fps=60`: `ts*fps/1e7 = 1.999998` → **truncating gives frame 1, the
  wrong frame**. Round instead:
  `frame = (ts * fps_n + (fps_d * 10_000_000) / 2) / (fps_d * 10_000_000)`.
  With 60/1: `(333333*60 + 5_000_000) / 10_000_000 = 2`. Verified for all first eight
  samples.
* `IMFSample::GetSampleDuration` returns `166666` (1/60 s is 166666.67), so never
  accumulate duration; always compare against absolute 100 ns timestamps.
* Compare in integers: `if sample_ts > target_100ns { ... }`. The probe's float-based
  `seek(0.0166667)` needed 3 samples because `0.0166666 < 0.0166667`; an integer target of
  `166667` picks the frame at `166667` exactly.

Duration: `GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE, &MF_PD_DURATION, &pv)`
returns `VT_UI8` in 100 ns. Use it to clamp scrub targets. It can be absent (0) for live
or broken containers — handle that.

### 5.5 End of stream, errors, stream ticks

* `MF_SOURCE_READERF_ENDOFSTREAM` (`0x2`) comes with `ppSample == NULL` and `S_OK`. It is
  sticky: a further `ReadSample` returns `S_OK`, `flags == 0x2`, `sample == NULL`.
* `MF_SOURCE_READERF_ERROR` (`0x1`) means the stream failed; `ReadSample` may still return
  `S_OK` with the flag set. Treat it as a hard failure for that reader.
* `MF_SOURCE_READERF_STREAMTICK` (`0x100`) means "a gap, no sample, `pllTimestamp` is the
  gap time". Keep reading. Bound the loop and continue on any `sample == NULL` that is not
  accompanied by `ENDOFSTREAM` or `ERROR`.
* `SetCurrentPosition` past the end returns `MF_E_INVALID_POSITION = 0xC00D36E5` and the
  reader stays where it was (next read returned the previous position's sample). Check the
  HRESULT and clamp.
* After EOS, `SetCurrentPosition(0)` **does** work and the reader continues normally
  (verified) — no need to recreate it.
* `MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED` (`0x20`) appears on the first read after
  `SetCurrentMediaType` (and "may" appear later). Re-query `GetCurrentMediaType`, confirm
  the size is still 640×H, and continue; do not treat it as an error.

### 5.6 Flush

**Not needed after a seek, and harmful mid-stream.** `SetCurrentPosition` already
discards queued data. In the probe:

* seek then `Flush(VIDEO)` then read → same first timestamp as without Flush.
* `Flush(VIDEO)` in the middle of decoding at 10.0166 s → next sample was **11.0 s** (the
  next keyframe), because Flush drops the decoder's queued frames.

So: never call Flush in the scrub path. `SetCurrentPosition` is the only reset needed.

### 5.7 API sketch — `open` / `seek` / `read_frame` / `close`

This is the version that compiled and ran against the fixture (see the results below). It
assumes `CoInitializeEx(MTA)` has been called on this thread and `MFStartup` has run once
for the process.

It keeps one sample of look-ahead (`pending`) because reading one sample past the target
is how you know the target frame is complete. Without that look-ahead, asking for frame
N then frame N+1 would throw away frame N+1 and force a seek on every step.

```odin
Source :: struct {
	reader:         ^IMFSourceReader,
	duration_100ns: i64,
	src_w, src_h:   u32,
	fps_n, fps_d:   u32,
	out_w, out_h:   u32,
	held:           ^IMFSample, // newest sample at or below the last requested time
	held_ts:        i64,
	pending:        ^IMFSample, // first sample above the last requested time
	pending_ts:     i64,
	position:       i64,        // timestamp of the last sample ReadSample returned, -1 = none
	eos:            bool,
}

FRAME_SEEK_THRESHOLD :: 20 // ~3.4 ms/frame vs ~30-80 ms/seek

frame_of :: proc(src: ^Source, ts: i64) -> i64 {
	return (ts * i64(src.fps_n) + (i64(src.fps_d) * 10_000_000) / 2) / (i64(src.fps_d) * 10_000_000)
}

src_open :: proc(path: string, out_w: u32) -> (src: ^Source, err: string) {
	attrs: ^IMFAttributes
	if !succeeded(MFCreateAttributes(&attrs, 4)) { return nil, "MFCreateAttributes" }
	attrs->SetUINT32(&MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING, 1)
	attrs->SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)

	wpath := win32.utf8_to_wstring_alloc(path, context.allocator)
	reader: ^IMFSourceReader
	hr := MFCreateSourceReaderFromURL(wpath, attrs, &reader)
	attrs->Release()
	if !succeeded(hr) { return nil, "MFCreateSourceReaderFromURL" }

	reader->SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS, false)
	reader->SetStreamSelection(MF_SOURCE_READER_FIRST_VIDEO_STREAM, true)

	src = new(Source)
	src.reader = reader
	src.out_w = out_w
	src.fps_n, src.fps_d = 30, 1
	src.position, src.held_ts, src.pending_ts = -1, -1, -1

	native: ^IMFMediaType
	if !succeeded(reader->GetNativeMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, &native)) {
		src_close(src)
		return nil, "no video stream"
	}
	v: u64
	par_n, par_d := u32(1), u32(1)
	native->GetUINT64(&MF_MT_FRAME_SIZE, &v)
	src.src_w = u32(v >> 32)
	src.src_h = u32(v)
	if succeeded(native->GetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, &v)) && u32(v) != 0 && u32(v >> 32) != 0 {
		par_n, par_d = u32(v >> 32), u32(v)
	}
	if succeeded(native->GetUINT64(&MF_MT_FRAME_RATE, &v)) && u32(v) != 0 && u32(v >> 32) != 0 {
		src.fps_n, src.fps_d = u32(v >> 32), u32(v)
	}
	native->Release()

	h := int(math.round(f64(out_w) * f64(src.src_h) * f64(par_d) / (f64(src.src_w) * f64(par_n))))
	h &~= 1
	src.out_h = u32(max(h, 2))

	mt: ^IMFMediaType
	MFCreateMediaType(&mt)
	mt->SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
	mt->SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_RGB32)
	mt->SetUINT64(&MF_MT_FRAME_SIZE, (u64(src.out_w) << 32) | u64(src.out_h))
	mt->SetUINT64(&MF_MT_PIXEL_ASPECT_RATIO, (u64(1) << 32) | 1)
	mt->SetUINT32(&MF_MT_INTERLACE_MODE, 2)
	hr = reader->SetCurrentMediaType(MF_SOURCE_READER_FIRST_VIDEO_STREAM, nil, mt)
	mt->Release()
	if !succeeded(hr) {
		src_close(src)
		return nil, "RGB32 target rejected"
	}

	dur: PROPVARIANT
	if succeeded(reader->GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE, &MF_PD_DURATION, &dur)) && dur.vt == VT_UI8 {
		src.duration_100ns = i64(dur.value.uhVal)
	}
	return src, ""
}

src_seek :: proc(src: ^Source, seconds: f64) -> bool {
	t100 := i64(seconds * 1e7 + 0.5)
	if src.duration_100ns > 0 { t100 = clamp(t100, 0, src.duration_100ns) }
	pos := PROPVARIANT{ vt = VT_I8 }
	pos.value.hVal = t100
	null_guid: GUID
	if !succeeded(src.reader->SetCurrentPosition(&null_guid, &pos)) { return false }
	if src.held != nil { src.held->Release(); src.held = nil }
	if src.pending != nil { src.pending->Release(); src.pending = nil }
	src.position, src.held_ts, src.pending_ts = -1, -1, -1
	src.eos = false
	return true
}

src_read_frame :: proc(src: ^Source, target_seconds: f64, out_rgb: []u8) -> (ts: i64, ok: bool) {
	target := i64(target_seconds * 1e7 + 0.5)
	target_frame := frame_of(src, target)

	pending_covers := src.pending != nil && target >= src.pending_ts
	held_covers := src.held != nil && target >= src.held_ts &&
		(src.pending == nil || target < src.pending_ts)

	if pending_covers {
		if src.held != nil { src.held->Release() }
		src.held, src.held_ts = src.pending, src.pending_ts
		src.pending, src.pending_ts = nil, -1
	} else if held_covers {
		if !copy_rgb(src, src.held, out_rgb) { return -1, false }
		return src.held_ts, true
	} else {
		position_frame := i64(-1)
		if src.position >= 0 { position_frame = frame_of(src, src.position) }
		if src.eos || position_frame < 0 || target_frame <= position_frame ||
		   target_frame > position_frame + FRAME_SEEK_THRESHOLD {
			if !src_seek(src, target_seconds) { return -1, false }
		}
	}

	for {
		stream, flags: u32
		sample_ts: i64
		sample: ^IMFSample
		hr := src.reader->ReadSample(MF_SOURCE_READER_FIRST_VIDEO_STREAM, 0, &stream, &flags, &sample_ts, &sample)
		if !succeeded(hr) { break }
		if flags & MF_SOURCE_READERF_ERROR != 0 { src.eos = true; break }
		if flags & MF_SOURCE_READERF_ENDOFSTREAM != 0 {
			if sample != nil { sample->Release() }
			src.eos = true
			break
		}
		if sample == nil { continue }

		actual: i64
		if !succeeded(sample->GetSampleTime(&actual)) { sample->Release(); break }
		src.position = actual
		if actual > target {
			if src.pending != nil { src.pending->Release() }
			src.pending, src.pending_ts = sample, actual
			break
		}
		if src.held != nil { src.held->Release() }
		src.held, src.held_ts = sample, actual
	}

	if src.held == nil { return -1, false }
	if !copy_rgb(src, src.held, out_rgb) { return -1, false }
	return src.held_ts, true
}

copy_rgb :: proc(src: ^Source, sample: ^IMFSample, out_rgb: []u8) -> bool {
	buffer: ^IMFMediaBuffer
	if !succeeded(sample->GetBufferByIndex(0, &buffer)) { return false }
	defer buffer->Release()

	raw2d: rawptr
	if !succeeded(buffer->QueryInterface(&IID_IMF2DBuffer, &raw2d)) { return false }
	buffer2d := cast(^IMF2DBuffer)raw2d
	defer buffer2d->Release()

	scan0: [^]u8
	pitch: i32
	if !succeeded(buffer2d->Lock2D(&scan0, &pitch)) { return false }
	defer buffer2d->Unlock2D()

	row_bytes := int(src.out_w) * 4
	for row in 0 ..< int(src.out_h) {
		src_row := rawptr(uintptr(scan0) + uintptr(pitch * i32(row)))
		copy(out_rgb[row * row_bytes:], mem.byte_slice(src_row, row_bytes))
	}
	return true
}

src_close :: proc(src: ^Source) {
	if src == nil { return }
	if src.held != nil { src.held->Release() }
	if src.pending != nil { src.pending->Release() }
	if src.reader != nil { src.reader->Release() }   // before MFShutdown / CoUninitialize
	free(src)
}
```

Behaviour of this sketch, run against the fixture:

```
opened 1920x1080 -> 640x360 fps 60/1 dur 32.434 s
t=10.401        -> ts=104000000 (10.4000000 s) first=241F1FFF
t=10.401 again  -> ts=104000000          (0 reads: held covers it)
t=10.4166667    -> ts=104166667          (1 read: pending promoted)
t=10.4333333    -> ts=104333333
t=10.4500000    -> ts=104500000
t=10.0          -> ts=100000000          (seek: behind)
t=10.5          -> ts=105000000          (seek: 30 frames ahead > threshold)
t=30.0          -> ts=300000000          (seek)
t=40.0          -> ts=324166667          (past end: last frame holds)
```

Call `src_open` once per (file, width), keep it warm, and call `src_read_frame` for scrub
requests. Requests that move forward by ≤ 20 frames reuse the reader's decoder state and
cost ~3.4 ms/frame; everything else pays a seek (~30–80 ms). Repeat requests for the same
frame are free.

---

## 6. Threading and lifetime

### 6.1 Apartment and startup

* Use **MTA** (`CoInitializeEx(nil, .MULTITHREADED)`) on the worker thread. MF's own
  components are free-threaded; STA works but forces message pumping on that thread.
* `CoInitializeEx` returning `S_FALSE` means "already initialised on this thread" — still
  balance it with `CoUninitialize`. `RPC_E_CHANGED_MODE = 0x80010106` means the thread is
  already in another apartment; MF still works (BUI treats this as success,
  `movie_mf.c:131-135`), but do not call `CoUninitialize` in that case.
* `MFStartup(MF_VERSION, MFSTARTUP_LITE)` once, and one `MFShutdown` per `MFStartup`.
  Best placement: process start/exit, before/after the decode worker exists. It is
  refcounted, so per-reader startup/shutdown also works (the Rust decoder does that) but
  costs time and churns the platform. Do not call these from MF work-queue threads
  (`mfapi.h:59-96`).
* One reader is not required to be thread-affine in MTA — BUI explicitly shares one reader
  across workers "one step at a time" (`movie_mf.c:9-11`). For this app the simpler and
  safer rule is: **create the reader on the worker thread and use it only there**.

### 6.2 Release order (verified: wrong order crashes)

```
sample / buffer / buffer2d   -> Release before the reader
media types                  -> Release immediately after the call that consumed them
attributes                   -> Release immediately after MFCreateSourceReaderFromURL
reader                       -> Release when the file is closed
MFShutdown                   -> after every reader is gone
CoUninitialize               -> after MFShutdown
```

`MFCreateSourceReaderFromURL` does **not** need the attributes to stay alive: releasing
them right after creation worked in every probe. Internally the reader keeps its own
references (and AddRefs a `MF_SOURCE_READER_D3D_MANAGER` if one was set).

The order matters. A C++ probe whose `IMFSourceReader` was released by a stack destructor
*after* `MFShutdown(); CoUninitialize();` crashed with `0xC0000005` at exit, every time.
Releasing the reader explicitly before `MFShutdown` and then calling `CoUninitialize`
exited cleanly. (This is the same hazard the Rust decoder documents at
`media_foundation.rs:658-675`: "COM can unload the decoder DLL, so release every COM field
before its apartment shuts down.")

### 6.3 Reuse

One reader survives arbitrarily many seeks and media-type changes:

* 100 alternating seeks (10.0 s ↔ 0.5 s) with reads: 0 failures.
* 50 mid-stream `SetCurrentMediaType` switches between 320×180 and 640×360: 0 failures,
  new pitch observed (`1280` for 320 px).
* Seek from EOS back to 0: works.

Keep it warm per (path, output size). Recreate it only when the path changes or the
reader returns an error that does not clear.

---

## 7. Verified behaviour on this machine

### 7.1 MF availability

```
mfplat.dll        10.0.26100.9278
mfreadwrite.dll   10.0.26100.9818
mf.dll            10.0.26100.8521
msmpeg2vdec.dll   10.0.26100.9974   (Microsoft DTV-DVD Video Decoder, hosts the H.264 MFT)
msvideodsp.dll    10.0.26100.9818
dxva2.dll         10.0.26100.9818
evr.dll           10.0.26100.1
mfuuid.dll        not present — expected, GUIDs are link-time (mfuuid.lib) not runtime
```

`MFTEnumEx` with `MFT_ENUM_FLAG_ALL`:

```
H.264 decoders:      1  "Microsoft H264 Video Decoder MFT"      flags=0x1 (SYNCMFT)
H.264 -> RGB32:      0  (no decoder does the conversion itself)
Video processors:    1  "Microsoft Video Processor MFT"         flags=0x1
HEVC decoders:       0  (no HEVC Video Extension installed)
```

**Conclusion:** H.264 MP4 works through the OS decoder + video processor. HEVC will not
decode on this machine without the paid HEVC extension; keep the FFmpeg fallback for
HEVC, VP9/AV1 files whose MFTs are missing, and 4:4:4 chroma.

### 7.2 The fixture

```
1920x1080, 60/1 fps, PAR 1/1, H.264 Main, yuv420p
duration 324340000 (100 ns) = 32.434 s, 1946 frames
native interlace mode 7 (MixedInterlaceOrProgressive)
native type has no MF_MT_YUV_MATRIX and no MF_MT_VIDEO_NOMINAL_RANGE
```

### 7.3 Accepted output type

```
SetCurrentMediaType(RGB32 640x360):
  major=MFMediaType_Video  subtype=RGB32
  FRAME_SIZE=640x360  FRAME_RATE=60/1  DEFAULT_STRIDE absent  INTERLACE_MODE=2
```

Accepted with size only, size+rate, and size+rate+PAR. Pixel aspect ratio is dropped from
the negotiated type. Odd sizes (640×361, 641×361), tiny sizes (2×2), and upscales
(1280×720) were all accepted.

Reader configuration matrix (same fixture, output type `MFVideoFormat_RGB32`):

| ADVANCED | VIDEO_PROCESSING | HW_TRANSFORMS | create | RGB32 @ 1920×1080 | RGB32 @ 640×360 |
| --- | --- | --- | --- | --- | --- |
| – | – | – | ok | 0xC00D36B4 | 0xC00D36B4 |
| – | – | ✓ | ok | 0xC00D36B4 | 0xC00D36B4 |
| – | ✓ | – | ok | **ok** | 0xC00D36B4 |
| – | ✓ | ✓ | ok | **ok** | 0xC00D36B4 |
| ✓ | – | – | ok | **ok** | **ok** |
| ✓ | – | ✓ | ok | **ok** | **ok** |
| ✓ | – | ✓ + DISABLE_DXVA | ok | **ok** | **ok** |
| ✓ | ✓ | ✓ | **0x80070057** | – | – |

`0xC00D36B4` is `MF_E_INVALIDMEDIATYPE` (`mferror.h:192`), `0x80070057` is `E_INVALIDARG`.

### 7.4 Stride and buffer facts

```
640x360 : pitch 2560 = 640*4          current 921600, max 921600, 1 buffer
641x360 : pitch 2624, width*4 2564    padding 60
642x360 : pitch 2624, width*4 2568    padding 56
854x360 : pitch 3456, width*4 3416    padding 40
1000x360: pitch 4032, width*4 4000    padding 32
1279x360: pitch 5120, width*4 5116    padding 4
1280x360: pitch 5120, width*4 5120    padding 0
2x360   : pitch 64,   width*4 8       padding 56
```

Pitch is aligned to 64 bytes on this build (all observed values are multiples of 64). `MF_MT_DEFAULT_STRIDE` was
absent from the negotiated type in every case, including after explicitly setting it to
+2560 or −2560.

First pixel at t=0: `24 1F 1F FF` (B,G,R,X). `GetTotalLength()` = 921600 = `640*360*4`.

### 7.5 Seek/read measurements

```
seek 10.0  -> first sample ts=10.0000000, 0 discards
seek 10.4  -> first sample ts=10.0000000, 24 discards (26 reads: 24 dropped + chosen + 1 past)
seek 0.5   -> first sample ts=0.0000000, 30 discards
seek 32.5  -> MF_E_INVALID_POSITION (0xC00D36E5)
EOS at 32.434 -> flags 0x2, sample NULL; repeated reads keep returning 0x2
seek(0) after EOS -> works
```

Latency on one warm reader, 100 iterations each:

| Pattern | Per iteration |
| --- | --- |
| `seek(10.0)` + 1 read | 70.3 / 71.3 ms |
| `seek(10.0)` + 2 reads (exact frame) | 76–78 ms |
| `seek(10.4)` + decode 26 samples | 157–160 ms |
| `seek(0.5)` + decode 31 samples | 150–157 ms |
| sequential read, no seek | 3.2–3.5 ms |

Alternating 10.0 ↔ 0.5 in an earlier run averaged 47.8 ms per seek+1 read, so treat
~30–80 ms as the range; it varies with decoder state and machine load.

### 7.6 Odin end-to-end result

The Odin probe (`.../mf-probe/odin/mf_probe.odin`) opened the fixture, negotiated
640×360 RGB32, seeked to 10.401 s and extracted the frame:

```
sizeof(PROPVARIANT)=24
MF_PD_DURATION vt=21 value=324340000
native: 1920x1080 @ 60/1
SetCurrentMediaType 640x360 RGB32 = 0x00000000
current: 640x360 default_stride absent
SetCurrentPosition(104010000) = 0x00000000
reads=26 held_ts=104000000 (10.4000000 s) elapsed=101-162 ms
Lock2D pitch=2560 first=241F1FFF
fnv=87267fea5a7052c2
```

The C++ probe produced the **same FNV-1a over the same rows** (`87267fea5a7052c2`), so
the Odin declarations address the same bytes. The Odin-written BMP has RMSE 1.06 % against
`ffmpeg -ss 10.4` scaled to 640×360, and the t=0 frame has RMSE 0.97 % — i.e. the frame
selection, orientation and BGRX channel order are all correct.

Paths with a space (`copy with space.mp4`) and with non-ASCII characters both opened and
reported the right duration.

---

## 8. Risks / what commonly goes wrong

1. **Wrong vtable order.** One missing/extra method shifts every later slot; the call
   lands on the wrong function and typically crashes inside MF. Use the tables above and
   include *all* methods up to the last one you call, not just the ones you use.
2. **`PROPVARIANT` size.** `core:sys/windows.PROPVARIANT` is a 16-byte `DECIMAL` stub;
   `SetCurrentPosition` needs the 24-byte layout with `vt` at offset 0. Using the stub
   reads garbage and can pass a bogus `VARTYPE`.
3. **GUID typos.** `MFVideoFormat_RGB32` is `0x16`, not the FOURCC `'RGB4'`; and
   `MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING` is `0x0F81DA2C` (the header writes a
   7-digit literal). A wrong GUID is usually silent — the attribute is simply not set and
   you fall into the "no scaling" failure.
4. **Stride.** On this build the pitch is padded to a 64-byte multiple, so `width*4` is
   wrong whenever the row bytes are not (641 → 2624 vs 2564). `GetCurrentLength` is wrong
   too. Only `Lock2D`'s pitch is right.
5. **Seek accuracy.** A seek is a keyframe seek. Discard samples with `ts < target` and
   read one past the target; do not return the first sample after the seek as "the frame
   at t". GOP length determines the cost.
6. **Timestamp rounding.** Truncating `ts*fps/1e7` returns the previous frame whenever MF
   rounded up (`333333*60/1e7 = 1.999998` → frame 1 instead of 2). Round with integer
   arithmetic.
7. **Swapped EOS/ERROR constants** (the Rust reference) silently turns a normal EOS into
   an error and vice versa.
8. **Advanced video processing.** Without it there is no scaling; with the old
   `MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING` there is conversion but no scaling; setting
   both fails creation with `E_INVALIDARG`; setting `MF_READWRITE_DISABLE_CONVERTERS`
   breaks it.
9. **Colour range / matrix.** For RGB32 output the video processor does YUV→RGB for you,
   so there is no matrix to apply in Odin. But the conversion follows the source's
   `MF_MT_YUV_MATRIX` and `MF_MT_VIDEO_NOMINAL_RANGE`; when those are missing the usual
   default is BT.709 for ≥ 720p and BT.601 below. A bt601/bt709 or 16–235/0–255 mismatch
   shows up as a washed-out or crushed image. If you ever switch to NV12 output you must
   handle both yourself (that is what BUI does, `movie_mf.c:255-286`).
10. **COM apartment/lifetime.** MTA on worker threads; handle `S_FALSE` and
    `RPC_E_CHANGED_MODE`; release the reader (and every sample/buffer) **before**
    `MFShutdown`/`CoUninitialize`, or the process crashes at exit.
11. **`ReadSample` contract.** In synchronous mode `pdwStreamFlags` and `ppSample` must be
    non-null; a successful call may return `ppSample == NULL`. Do not treat that as EOS.
12. **Media-type changes.** A read *may* report `MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED`
    (the probe saw it on the first read after the initial negotiation, and not after a
    mid-stream switch). Treat it as informational: re-query `GetCurrentMediaType` and
    confirm the size instead of assuming the video processor kept your 640×H.
13. **Rotation metadata.** `MF_MT_VIDEO_ROTATION` (`mfapi.h:2705-2717`) is not applied
    automatically by a plain RGB32 type. Portrait phone videos can come out sideways;
    check the attribute and rotate (or swap dimensions and set it on the output type).
14. **Coded size vs display size.** `MF_MT_FRAME_SIZE` is the coded size. Anamorphic or
    padded streams can also carry `MF_MT_MINIMUM_DISPLAY_APERTURE` /
    `MF_MT_GEOMETRIC_APERTURE`; screen recordings normally do not, but a 1088-row
    H.264 stream would otherwise gain 8 rows.
15. **Seeking past the end** returns `MF_E_INVALID_POSITION` and does not move the reader.
    Check the HRESULT; clamp to `duration`.
16. **Codec availability.** H.264 works out of the box; HEVC needs the (paid) extension;
    VP9/AV1 depend on installed MFTs; 4:4:4 H.264 is not supported by the OS decoder (the
    Rust rendering decoder rejects non-4:2:0 before using MF,
    `crates/rendering/src/decoder/media_foundation.rs:125-131`). Keep FFmpeg as fallback.
17. **First-frame latency.** The first `ReadSample` after `MFCreateSourceReaderFromURL` or
    a seek pays decoder setup (~30–80 ms here). Do not create a reader per scrub request,
    and do not run this on the UI thread.
18. **Extended paths.** `\\?\C:\...` is not understood by MF's URL parser. Strip the
    prefix (and restore `\\?\UNC\` → `\\`) as the Rust decoder does.
19. **`MFStartup` misuse.** Calling it per frame, or from an MF work-queue thread, is
    wrong; it is refcounted and must be balanced.
20. **Error string ownership.** Callers free MF error strings. Return allocator-owned
    strings (`fmt.aprintf`), never string literals, or the caller's `delete` corrupts the
    heap after a clean fallback. This bit the rotated-file path.
21. **Adapter choice.** The app reads `CAP_MF_ADAPTER`, enumerates `IDXGIFactory1`, and
    passes the selected `IAdapter` with `D3D_DRIVER_TYPE_UNKNOWN`; `.HARDWARE` with a
    non-null adapter returns `E_INVALIDARG`. Log `IDXGIAdapter1::GetDesc1` once so the
    active GPU is observable. On this laptop the primary is Intel UHD 630 and index 1 is
    the RTX 2060.
20. **Multiple readers, same file.** Each reader has its own decoder and surfaces; N
    readers cost N× decoder memory. Prefer one warm reader per file plus a frame cache.

---

## 9. Appendix — how the existing implementations differ

### 9.1 `crates/video-decode/src/media_foundation.rs` (Rust, GPU NV12)

* Creates a D3D11 device + `IMFDXGIDeviceManager`, sets `MF_SOURCE_READER_D3D_MANAGER`
  and `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS` (`:1111-1167`).
* Output type is `MFVideoFormat_NV12` only (`:1186-1209`) and it reads back via
  `CopySubresourceRegion` into a staging texture (`:864-932`, `:816-846`).
* `seek` is `SetCurrentPosition(GUID_NULL, VT_I8)` (`:978-1000`) and it drops queued
  readbacks. No `Flush`.
* `ReadSample` loop treats "sample == null" as a stream tick (`:875-900`), but its
  `ENDOFSTREAM`/`ERROR` constants are swapped (see §3.4).
* Path handling strips `\\?\` (`:1169-1184`); COM/MF lifetime guard releases decoder
  fields before `MFShutdown`/`CoUninitialize` (`:658-675`).
* Takeaway for us: the D3D manager is only needed for GPU decode; a CPU RGB32 reader
  needs none of it.

### 9.2 `crates/rendering/src/decoder/media_foundation.rs` (Rust, request policy)

* Runs the decoder on a dedicated thread and answers `VideoDecoderMessage::GetFrame`
  (`:116-302`).
* `FrameRequests` (`:330-485`) is the exact policy worth mirroring:
  * answer with the newest sample at or below the requested frame;
  * decode forward when the target is reachable (within the cache window), otherwise
    seek;
  * keep the last frame at EOS;
  * accept that a seek can land far below the target.
* Frame index conversion uses `pts_to_frame` (rounding), with the comment explaining why
  truncation loses a frame (`:305-314`).

### 9.3 `experiments/odin-studio/vendor/bui/kit/intern/image/movie_mf.c` (C, NV12 + D3D)

* Runtime-loads `mfplat.dll`/`mfreadwrite.dll`, `MFStartup(MF_VERSION, MFSTARTUP_LITE)`,
  COM MTA in an `InitOnce` (`:98-136`).
* One `IMFDXGIDeviceManager` for DXVA; sets `MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING`
  and `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS` (`:214-232`). Because it uses the D3D
  manager it does **not** set `MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING` (which must be
  FALSE with a D3D manager).
* Output is NV12 at the drawn size; `set_output` also sets `MF_MT_FRAME_SIZE`,
  `MF_MT_PIXEL_ASPECT_RATIO = 1/1`, and `MF_MT_INTERLACE_MODE = Progressive` for
  interlaced sources (`:184-201`).
* Reads pixels with `IMF2DBuffer::Lock2D` and falls back to `Lock` with `pitch = width`
  (`:307-361`) — the fallback is correct for NV12 but would be wrong for RGB32.
* `mf_next` skips `MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED` by re-checking the output
  size, treats `NULL` sample as a gap, and uses `MF_SOURCE_READERF_ENDOFSTREAM|ERROR`
  correctly (`:363-403`).
* Seek is the same `VT_I8` + `GUID_NULL` call (`:405-414`).

### 9.4 What is new in this report

The references either decode NV12 on the GPU (Rust, BUI) or use FFmpeg. The path described
here — CPU RGB32 at 640×H with advanced video processing, no D3D manager — was validated
end to end, including the exact vtable declarations, the 24-byte `PROPVARIANT`, the
stride behaviour at non-multiple-of-64 widths, the `ENDOFSTREAM`/`ERROR` values, the
`Flush` behaviour, and the COM release order.

---

## 10. Reference list (files and line numbers)

Windows SDK 10.0.26100.0:

* `um/mfapi.h` — `MF_VERSION` :27-42, `MFSTARTUP_*` :45-47, `MFStartup` :70/:80,
  `MFShutdown` :96, `MFCreateAttributes` :1830-1833, `MFCreateMediaType` :3798-3800,
  `MFT_CATEGORY_VIDEO_DECODER` :1867-1869, `DEFINE_MEDIATYPE_GUID` :2217-2221,
  `D3DFMT_*` :2234-2235, `MFVideoFormat_RGB32` :2248, `MFVideoFormat_NV12` :2264,
  `MF_MT_MAJOR_TYPE` :2606-2608, `MF_MT_SUBTYPE` :2610-2612, `MF_MT_FRAME_SIZE`
  :3065-3067, `MF_MT_FRAME_RATE` :3069-3071, `MF_MT_PIXEL_ASPECT_RATIO` :3073-3075,
  `MF_MT_INTERLACE_MODE` :3120-3122, `MF_MT_YUV_MATRIX` :3211-3213,
  `MF_MT_VIDEO_NOMINAL_RANGE` :3219-3221, `MF_MT_DEFAULT_STRIDE` :3269-3271,
  `MFMediaType_Video` :3699-3700, `MF_MT_VIDEO_ROTATION` :2705-2717,
  `MFT_ENUM_FLAG_*` :2010-2024, `MFGetStrideForBitmapInfoHeader` :4068-4072.
* `um/mfreadwrite.h` — `MFCreateSourceReaderFromURL` :277-280, reader attributes
  :290-302, `MF_SOURCE_READER_FLAG` :304-313, stream selectors :324-332,
  `IMFSourceReader` IID :356, methods :360-434, vtable :441-557,
  `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS` :2071.
* `um/mfobjects.h` — `IMFAttributes` :310-434 (vtable :441-643), `IMFMediaBuffer`
  :798-821, `IMFSample` :938-989, `IMF2DBuffer` :1452-1486, `IMFDXGIBuffer` :1825,
  `IMFMediaType` :2123-2144, `MFVideoInterlaceMode` :2984-2995,
  `MFVideoTransferMatrix` :3060-3077, `MFNominalRange` :3096-3107.
* `um/mfidl.h` — `MF_PD_DURATION` :6195.
* `um/propidlbase.h` — `PROPVARIANT` :302-392 (`vt` :307, `hVal` :322).
* `shared/dxgiformat.h` — `DXGI_FORMAT_B8G8R8X8_UNORM = 88` :101.
* `um/mferror.h` — `MF_E_INVALIDMEDIATYPE` :192, `MF_E_NO_MORE_TYPES` :228,
  `MF_E_INVALID_POSITION` :543.

Odin core (`C:\development\tools\odin\core\sys\windows`):

* `types.odin` — `GUID` :3004-3009, `REFGUID` :3024, `REFIID` :3022, `PROPVARIANT`
  stub :4160-4163, `HRESULT` :25, `BOOL` :47, `WCHAR` :59, `LPCWSTR` :118,
  COM inheritance pattern :4235-4242.
* `ole32.odin` — `COINIT` :21-26, `IUnknown`/`IUnknown_VTable` :28-38,
  `CoInitializeEx` :45, `CoUninitialize` :46.
* `util.odin` — `utf8_to_utf16_alloc` :78, `utf8_to_utf16_buf` :105.

Repo:

* `crates/video-decode/src/media_foundation.rs` — decode pipeline :864-976, seek
  :978-1000, reader creation :1133-1167, path normalisation :1169-1184, output type
  :1186-1209, video info :1211-1237, lifetime guard :658-675.
* `crates/rendering/src/decoder/media_foundation.rs` — thread loop :116-302, frame
  rounding :305-314, `FrameRequests` :330-485.
* `experiments/odin-studio/vendor/bui/kit/intern/image/movie_mf.c` — startup :98-136,
  output type :184-201, open :214-232, pixel copy :307-361, read :363-403, seek :405-414.

Probe sources (gitignored, reproducible):

* `.build/mf-probe/mf_probe.cpp` — output type matrix, stride, EOS flags, repeated seeks.
* `.build/mf-probe/mf_probe2.cpp` — reader configuration matrix, Flush, odd sizes, paths.
* `.build/mf-probe/mf_probe3.cpp` — MFT enumeration.
* `.build/mf-probe/mf_probe4.cpp` — processing attributes at native size, type changes.
* `.build/mf-probe/mf_probe5.cpp` — exact-frame extraction and latency patterns.
* `.build/mf-probe/mf_probe6.cpp` — timestamp sequences and frame rounding.
* `.build/mf-probe/mf_probe7.cpp` — FNV-1a frame hash for cross-checking.
* `.build/mf-probe/mf_probe8.cpp` — pitch vs width for many widths.
* `.build/mf-probe/odin/mf_probe.odin` — the validated Odin declarations + end-to-end run.

---

## 11. Addendum — D3D11 device manager (DXVA), measured

The CPU RGB32 path in §4–§5 is correct but leaves the 10.4 s seek at ~157 ms. This
addendum adds the D3D11 device manager exactly as BUI does
(`vendor/bui/kit/intern/image/movie_mf.c:68-96`) and measures the result.

**Headline (Odin, 640×360, same fixture):** `seek(10.4 s)` + 24-frame preroll + readback
drops from **~157 ms to ~40 ms**; `seek(10.0 s)` (keyframe) is **~16–19 ms**; decode costs
**~1.0 ms/frame wall / ~0.6 ms CPU per frame** instead of ~3.5 ms wall / ~16 ms CPU.

> This supersedes only the *readback* advice in §4.4 and §5.7. When the manager is set,
> `IMF2DBuffer::Lock2D` still works but costs ~15 ms per fresh sample on this machine —
> use a staging texture instead. The seek logic, frame mapping and lifetime rules are
> unchanged.

### 11.1 Setup (BUI-identical), in Odin

```odin
import d3d11 "vendor:directx/d3d11"
import dxgi  "vendor:directx/dxgi"

// once per process (or per worker); ~63-72 ms on this machine
device:  ^d3d11.IDevice
d3d_ctx: ^d3d11.IDeviceContext
hr := d3d11.CreateDevice(
	nil,                                     // default adapter; see CAP_MF_ADAPTER
	.HARDWARE,                               // D3D_DRIVER_TYPE_HARDWARE
	nil,
	d3d11.CREATE_DEVICE_FLAGS{.VIDEO_SUPPORT, .BGRA_SUPPORT},
	nil, 0,                                  // default feature levels
	d3d11.SDK_VERSION,
	&device, nil, &d3d_ctx,
)
if !succeeded(hr) { return }

raw_mt: rawptr
if succeeded(device->QueryInterface(&IID_ID3D10Multithread, &raw_mt)) {
	mt := cast(^ID3D10Multithread)raw_mt
	_ = mt->SetMultithreadProtected(true)   // readers on several workers share the device
	_ = mt->Release()
}

manager: ^IMFDXGIDeviceManager
token: u32
MFCreateDXGIDeviceManager(&token, &manager)
manager->ResetDevice(cast(^win32.IUnknown)device, token)

// per reader
attrs->SetUINT32(&MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING, 1)
attrs->SetUINT32(&MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS, 1)
attrs->SetUnknown(&MF_SOURCE_READER_D3D_MANAGER, cast(^win32.IUnknown)manager)
```

Measured: `D3D11CreateDevice` + multithread + `MFCreateDXGIDeviceManager` + `ResetDevice`
= **63–72 ms** once. Reader open + `SetCurrentMediaType` is **20–26 ms with the manager**
vs 25–26 ms without — the manager adds nothing per file.

### 11.2 Declarations

`MFCreateDXGIDeviceManager` (`mfapi.h:561-564`):

```odin
@(default_calling_convention = "system")
foreign mfplat {
	MFCreateDXGIDeviceManager :: proc(reset_token: ^u32, manager: ^^IMFDXGIDeviceManager) -> HRESULT ---
}
```

#### `IMFDXGIDeviceManager` — slots 3–9 (7 own), `mfobjects.h:6555-6601`, IID `eb533d5d-2db6-40f8-97a9-494692014f07`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | `CloseDeviceHandle` | `(HANDLE)` |
| 4 | 2 | `GetVideoService` | `(HANDLE, REFIID, void**)` |
| 5 | 3 | `LockDevice` | `(HANDLE, REFIID, void**, BOOL)` |
| 6 | 4 | `OpenDeviceHandle` | `(HANDLE*)` |
| 7 | 5 | **`ResetDevice`** | `(IUnknown*, UINT)` |
| 8 | 6 | `TestDevice` | `(HANDLE)` |
| 9 | 7 | `UnlockDevice` | `(HANDLE, BOOL)` |

```odin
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
```

`LockDevice`/`UnlockDevice` are only needed if you use the manager's device handle
yourself (DXVA decoder work); `ResetDevice` is all the source-reader path needs.

#### `ID3D10Multithread` — slots 3–6 (4 own), `d3d10.h:6961-6975`, IID `9B7E4E00-342C-4106-A19F-4F2704F689F0`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | `Enter` | `()` |
| 4 | 2 | `Leave` | `()` |
| 5 | 3 | **`SetMultithreadProtected`** | `(BOOL) -> BOOL` |
| 6 | 4 | `GetMultithreadProtected` | `() -> BOOL` |

```odin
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
```

`ID3D11Multithread` (`d3d11_4.h:1950`) is the same interface under a newer name — it has the
**same IID** (`9B7E4E00-342C-4106-A19F-4F2704F689F0`) and the same method order, so either
declaration works. `ID3D10Multithread` is what BUI and this probe use and is available on
every Windows 10/11 build.

#### `IMFDXGIBuffer` — slots 3–6 (4 own), `mfobjects.h:1825-1847`, IID `e7174cfa-1c9e-48b1-8866-626226bfc258`

| Slot | Own | Method | C signature |
| --- | --- | --- | --- |
| 3 | 1 | **`GetResource`** | `(REFIID, void**)` |
| 4 | 2 | **`GetSubresourceIndex`** | `(UINT*)` |
| 5 | 3 | `GetUnknown` | `(REFGUID, REFIID, void**)` |
| 6 | 4 | `SetUnknown` | `(REFGUID, IUnknown*)` |

```odin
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
```

#### GUIDs and flags

| Name | Value | Source |
| --- | --- | --- |
| `MF_SOURCE_READER_D3D_MANAGER` | `EC822DA2-E1E9-4B29-A0D8-563C719F5269` | `mfreadwrite.h:290` |
| `IID_ID3D10Multithread` | `9B7E4E00-342C-4106-A19F-4F2704F689F0` | `d3d10.h:6961` |
| `IID_IMFDXGIBuffer` | `E7174CFA-1C9E-48B1-8866-626226BFC258` | `mfobjects.h:1825` |
| `IID_ID3D11Texture2D` | `6F15AAF2-D208-4E89-9AB4-489535D34F9C` | `d3d11.h:2879` |
| `IID_ID3D11VideoDevice` | `10EC4D5B-975A-4689-B9E4-D0AAC30FE333` | `d3d11.h:13720` |
| `D3D11_CREATE_DEVICE_BGRA_SUPPORT` | `0x20` | `d3d11.h:15007` |
| `D3D11_CREATE_DEVICE_VIDEO_SUPPORT` | `0x800` | `d3d11.h:15011` |

In `vendor:directx/d3d11` the flags are bit-set members:
`CREATE_DEVICE_FLAGS{.VIDEO_SUPPORT, .BGRA_SUPPORT}` (`BGRA_SUPPORT = 5`,
`VIDEO_SUPPORT = 11` in `d3d11.odin:3387-3391`). `MFCreateDXGIDeviceManager` is exported
from `mfplat.dll`/`mfplat.lib`.

### 11.3 What the buffers look like (the important surprise)

With `MF_SOURCE_READER_D3D_MANAGER` set, **every sample is an `IMFDXGIBuffer` wrapping a
D3D11 texture**, for both RGB32 and NV12. The buffer *also* exposes `IMF2DBuffer` and
`Lock2D` succeeds — but it is far slower than an explicit staging copy:

| Output | Texture | Format | Pitch | Contiguous length | Planes |
| --- | --- | --- | --- | --- | --- |
| RGB32 640×360 | 640×360 | `B8G8R8X8_UNORM` (88) | 2560 | 921 600 | single BGRX |
| NV12 640×360 | 640×360 | `NV12` (103) | 640 | 345 600 | Y @ 0, UV @ pitch×360 |
| NV12 1920×1080 | **1920×1088** | `NV12` (103) | 1920 | 3 133 440 | Y @ 0, UV @ pitch×**1088** |

The 1080p NV12 texture is **1088 rows tall**, not 1080. The chroma plane starts after the
*coded* height (8 padding rows), exactly why BUI reads `ID3D11Texture2D::GetDesc().Height`
for `plane_h` (`movie_mf.c:322-331`).

Per-frame readback cost on this Intel UHD 630:

| Path | RGB32 | NV12 |
| --- | --- | --- |
| `Lock2D` + row copy, fresh sample | **15.5 ms/frame** | 15.7 ms/frame |
| `ConvertToContiguousBuffer` + `Lock` | ≈`Lock2D` | ≈`Lock2D` |
| staging `CopySubresourceRegion` + `Map` + row copy | **1.7–1.9 ms/frame** | 1.8 ms/frame |

`Lock2D` on a *held* sample is ~2 ms because MF caches the CPU copy; every new sample pays
the full ~15 ms again. So: **with the manager, always read back through a staging
texture.** Reuse one staging texture per size (cached saves ~0.4 ms/frame).

### 11.4 Measurements

Same fixture, 25 iterations per cell, one warm reader, 640×360. "10.0+1" = seek to the
10.0 s keyframe + one sample; "10.4+24" = seek to 10.4 s, decode to the 10.4 s frame
(24 preroll frames, i.e. 26 `ReadSample` calls including the one past the target) and read
it back. `seek(10.0)+2` (one look-ahead read) costs **~15 ms** with RGB32 + staging vs
76–78 ms on the CPU path.

| Configuration | 10.0 s + 1 | 10.4 s + 24 | sequential decode | sequential + readback |
| --- | --- | --- | --- | --- |
| CPU, no manager, `Lock2D` (§4 path) | ~60 ms | 131–157 ms | 2.3–3.5 ms/frame (15.9 ms CPU) | ~3.5–4.5 ms/frame |
| manager, RGB32, `Lock2D` | 18.0 ms | 45–48 ms | 1.05 ms/frame | 15.5 ms/frame |
| **manager, RGB32, staging** | **15–16 ms** | **39–41 ms** | **1.05 ms/frame** | **1.7–1.9 ms/frame** |
| manager, NV12, staging | 13.5–14.5 ms | 37.7–39.6 ms | 1.05 ms/frame | 1.8 ms/frame |
| manager, RGB32, staging, `DISABLE_DXVA=1`\* | ~69 ms | ~264 ms | 7.8 ms/frame | — |

\* Control row measured without pixel copies (decode only); it exists to show that
`DISABLE_DXVA` turns hardware decode off even with the manager set.

Odin end-to-end probe (`odin-gpu/mf_gpu.odin`, `-o:speed`), same path as the bold row:
**19.4 ms** for 10.0 s, **40.1 ms** for 10.4 s, **1.95 ms/frame** sequential. The C++ and
Odin harnesses agree within a few ms.

300 alternating seeks across 0 / 0.5 / 10.0 / 10.4 / 20.0 / 30.0 s with staging readback:
**24.2 ms each**, 0 failures. That is the realistic drag figure for this file.

Per-extra-frame during a preroll is ~1.0 ms (24 frames ≈ 24 ms on top of the 15 ms
keyframe seek), matching the 1.05 ms/frame sequential decode.

### 11.5 Did it actually enable hardware decode?

Yes — four independent signals agree:

1. **Buffer type.** With the manager, `GetBufferByIndex(0)` returns an `IMFDXGIBuffer`
   over a D3D11 texture (RGB32: 640×360 `B8G8R8X8_UNORM`; NV12: `NV12`). Without the
   manager the same request returns a system-memory `IMF2DBuffer` and no `IMFDXGIBuffer`.
2. **CPU time collapses.** Sequential decode costs **0.55–1.0 ms CPU/frame** with the
   manager vs **15.9–18.6 ms CPU/frame** without — a 20–30× reduction, the signature of
   DXVA moving the decode to the GPU.
3. **`MF_SOURCE_READER_DISABLE_DXVA=1` is a clean control.** With the manager still set,
   the 10.4 s preroll goes from ~39 ms to **~264 ms** and CPU/frame from ~0.6 ms to
   ~10.4 ms; the buffer is still a DXGI surface (the copy path), but the decode is
   software. So the speed comes from DXVA, not from the DXGI hand-off.
4. **The adapter advertises DXVA.** `ID3D11VideoDevice::GetVideoDecoderConfigCount` for
   `D3D11_DECODER_PROFILE_H264_VLD_NOFGT` at 1920×1080 NV12 returns **9** configs on this
   Intel UHD 630 (`d3d11.h:10039` is the profile GUID).

`MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS` made no measurable difference here
(38.4 vs 38.9 ms at 10.4 s); the **manager is what enables DXVA**. Keep the flag anyway,
as BUI does.

### 11.6 Recommendation for Odin

**Use the D3D manager with RGB32 output and a staging readback.**

* One `ID3D11Device` + `IMFDXGIDeviceManager` per process (or per worker), created once
  (~65 ms), shared by all source readers. `SetMultithreadProtected(TRUE)` because readers
  can live on different workers.
* Per reader: `MF_SOURCE_READER_ENABLE_ADVANCED_VIDEO_PROCESSING = 1`,
  `MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS = 1`,
  `SetUnknown(MF_SOURCE_READER_D3D_MANAGER, manager)`.
* Output stays **`MFVideoFormat_RGB32` at 640×H**. RGB32 and NV12 measure the same
  end-to-end, and RGB32 avoids a CPU YUV→RGB pass; the GPU video processor does the
  conversion.
* Readback: `IMFDXGIBuffer::GetResource(IID_ID3D11Texture2D)` → cached staging texture
  (`USAGE.STAGING`, `CPUAccessFlags {.READ}`, same `Format`/`Width`/`Height`) →
  `CopySubresourceRegion(staging, 0, 0,0,0, tex, sub, nil)` → `Map(.READ)` → copy
  `width*4` per row → `Unmap`. **Do not use `Lock2D` when the manager is set.**
* Expected scrub numbers on this machine for 1080p H.264 at 640×360:
  **~16–19 ms** per keyframe seek, **~40 ms** for a 24-frame preroll, **~24 ms** average
  over mixed targets, **~1.8 ms/frame** when decoding forward. That is 3–4× faster than
  the 131–157 ms CPU path and faster than the ~49 ms Rust figure.
* Fallback: if `D3D11CreateDevice` or `ResetDevice` fails (RDP session, VM, no video
  device), create readers without the manager and keep the §4 path (~130–160 ms).

The readback proc (this is the compiled version; `IID_ID3D11Texture2D` and the interface
declarations are above):

```odin
Staging :: struct {
	tex:    ^d3d11.ITexture2D,
	width:  u32,
	height: u32,
	format: dxgi.FORMAT,
}

readback :: proc(
	device: ^d3d11.IDevice,
	ctx: ^d3d11.IDeviceContext,
	staging: ^Staging,
	sample: ^IMFSample,
	out: []u8,               // width * height * 4, BGRX, top-down
	w, h: u32,
) -> bool {
	buffer: ^IMFMediaBuffer
	if !succeeded(sample->GetBufferByIndex(0, &buffer)) { return false }
	defer buffer->Release()

	raw_dxgi: rawptr
	if !succeeded(buffer->QueryInterface(&IID_IMFDXGIBuffer, &raw_dxgi)) { return false }
	dxgi_buffer := cast(^IMFDXGIBuffer)raw_dxgi
	defer dxgi_buffer->Release()

	raw_tex: rawptr
	if !succeeded(dxgi_buffer->GetResource(&IID_ID3D11Texture2D, &raw_tex)) { return false }
	tex := cast(^d3d11.ITexture2D)raw_tex
	defer tex->Release()

	desc: d3d11.TEXTURE2D_DESC
	tex->GetDesc(&desc)

	if staging.tex == nil || staging.width != desc.Width ||
	   staging.height != desc.Height || staging.format != desc.Format {
		if staging.tex != nil { _ = staging.tex->Release(); staging.tex = nil }
		sd := d3d11.TEXTURE2D_DESC {
			Width          = desc.Width,
			Height         = desc.Height,
			MipLevels      = 1,
			ArraySize      = 1,
			Format         = desc.Format,
			SampleDesc     = dxgi.SAMPLE_DESC{Count = 1},
			Usage          = .STAGING,
			CPUAccessFlags = {.READ},
		}
		if !succeeded(device->CreateTexture2D(&sd, nil, &staging.tex)) { return false }
		staging.width, staging.height, staging.format = desc.Width, desc.Height, desc.Format
	}

	sub: u32
	if !succeeded(dxgi_buffer->GetSubresourceIndex(&sub)) { return false }
	ctx->CopySubresourceRegion(staging.tex, 0, 0, 0, 0, tex, sub, nil)

	mapped: d3d11.MAPPED_SUBRESOURCE
	if !succeeded(ctx->Map(staging.tex, 0, .READ, {}, &mapped)) { return false }
	defer ctx->Unmap(staging.tex, 0)

	row_bytes := int(w) * 4
	for row in 0 ..< int(h) {
		src := mem.byte_slice(rawptr(uintptr(mapped.pData) + uintptr(mapped.RowPitch * u32(row))), row_bytes)
		copy(out[row * row_bytes:], src)
	}
	return true
}
```

### 11.7 If you ever need NV12

RGB32 is preferred, but if a consumer wants NV12 (e.g. to skip the RGB readback for a GPU
upload), the measured facts are:

* Buffer: `IMFDXGIBuffer` over `DXGI_FORMAT_NV12`, or `IMF2DBuffer` with `pitch` and
  `GetContiguousLength` when no manager is set.
* Layout: Y at offset 0, `pitch` bytes per row, `plane_h` rows; UV at
  `pitch * plane_h`, interleaved U/V, `pitch` bytes per row, `plane_h/2` rows. `plane_h`
  is the **coded height** from `ID3D11Texture2D::GetDesc().Height` (1088 for 1080p), which
  can exceed the frame height; the extra rows are padding.
* Staging readback is required with the manager (1.8 ms/frame at 640×360); `Lock2D` is
  ~15.7 ms/frame.
* The native type carries no `MF_MT_YUV_MATRIX`/`MF_MT_VIDEO_NOMINAL_RANGE` for this file.
  The video processor's default for ≥720p is **BT.709 limited range (16–235)** (the RGB
  output matched ffmpeg within ~1–3 %), so use the BT.709 limited-range integer
  conversion: `R = 1.164*(Y-16) + 1.793*(V-128)`,
  `G = 1.164*(Y-16) - 0.213*(U-128) - 0.533*(V-128)`,
  `B = 1.164*(Y-16) + 2.112*(U-128)`, clamped to 0–255. Read the attributes when present
  and fall back to BT.709/limited for height ≥ 720, BT.601/limited below.

### 11.8 Colour caveat

The hardware video processor is not bit-identical to the software XVP path or ffmpeg:

| Comparison (frame at 10.4 s, 640×360) | RMSE | MAE | PSNR |
| --- | --- | --- | --- |
| GPU RGB32 vs CPU MF RGB32 | 2.8 % | 0.87 % (~2.2 levels) | 31.0 dB |
| GPU RGB32 vs `ffmpeg -ss 10.4` | 3.0 % | — | — |
| CPU MF RGB32 vs ffmpeg | 1.1 % | — | — |

Channel means match to ~2 %, and a ±1 pixel shift test made the error worse (no geometry
offset), so this is chroma-upsampling/filter difference, not a range or matrix error.
Visually fine for scrubbing; do not expect pixel parity with the FFmpeg filmstrip.

### 11.9 Release order with the manager

```
samples / buffers (incl. IMFDXGIBuffer, IMF2DBuffer) -> Release first
IMFSourceReader                                      -> Release per file
IMFDXGIDeviceManager                                 -> Release after every reader
ID3D11DeviceContext / ID3D11Device                   -> Release last
MFShutdown / CoUninitialize                          -> after all of the above
```

`IMFDXGIDeviceManager::ResetDevice` AddRefs the device, so the manager keeps it alive; BUI
releases its own device reference right after `ResetDevice` (`movie_mf.c:95`). Keep the
device/context in Odin anyway because the staging readback needs them.

### 11.10 Probe sources added

* `.build/mf-probe/mf_probe9.cpp` — configuration matrix, buffer kind, DXVA capability.
* `.build/mf-probe/mf_probe10.cpp` — Lock2D vs contiguous vs staging.
* `.build/mf-probe/mf_probe11.cpp` — primitive isolation + GPU BMP dump.
* `.build/mf-probe/mf_probe12.cpp` — final scrub matrix, GPU/reader init cost.
* `.build/mf-probe/mf_probe13.cpp` — 300-seek reuse, cached vs per-frame staging, 1080p
  NV12 plane layout.
* `.build/mf-probe/mf_probe14.cpp` — clean RGB32 vs NV12 comparison.
* `.build/mf-probe/odin-gpu/mf_gpu.odin` — validated Odin declarations + end-to-end run
  (hash matches the C++ GPU path: `4e32b64ea4bf74a9`).

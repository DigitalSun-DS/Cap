package main

import "core:fmt"
import "core:os"
import "core:os/os2"
import "core:sync"
import "core:thread"
import "core:time"

import win32 "core:sys/windows"

import "bui"

import "base:runtime"

DIAG_STALL_MS :: 3500.0
DIAG_RECOVER_MS :: 800.0

Diag_Stage :: enum {
	Idle,
	Click,
	Toggle_Play,
	Play_From,
	Play_From_Audio,
	Play_From_Player,
	Pause,
	Pause_Sync,
	Pause_Audio,
	Pause_Player,
	Audio_Stop,
	Audio_Stop_Device,
	Audio_Stop_Kill,
	Audio_Stop_Join,
	Audio_Play,
	Audio_Play_Stop,
	Audio_Play_Spawn,
	Audio_Play_Wait,
	Audio_Play_Start,
	Player_Play,
	Player_Pause,
}

diag_ready: bool
diag_mutex: sync.Mutex
diag_log_file: ^os2.File
diag_origin: time.Tick
diag_dir: string
diag_stage: i32
diag_heartbeat_ms: u64
diag_watchdog_file: ^os2.File
diag_watchdog_mutex: sync.Mutex
diag_watchdog: ^thread.Thread
diag_watchdog_stop: b32
diag_watchdog_stalling: bool
diag_watchdog_dumped: bool
diag_old_wndproc: win32.WNDPROC
diag_subclass_hwnd: win32.HWND
diag_state_counter: u32

GUITHREADINFO :: struct {
	cbSize:         u32,
	flags:          u32,
	hwndActive:     win32.HWND,
	hwndFocus:      win32.HWND,
	hwndCapture:    win32.HWND,
	hwndMenuOwner:  win32.HWND,
	hwndMoveSize:   win32.HWND,
	hwndCaret:      win32.HWND,
	rcCaret:        win32.RECT,
}

foreign import diag_user32 "system:user32.lib"
@(default_calling_convention = "system")
foreign diag_user32 {
	GetGUIThreadInfo :: proc(idThread: u32, pgui: ^GUITHREADINFO) -> win32.BOOL ---
}

diag_stage_name :: proc(stage: Diag_Stage) -> string {
	switch stage {
	case .Idle:              return "idle"
	case .Click:             return "click"
	case .Toggle_Play:       return "toggle-play"
	case .Play_From:         return "play-from"
	case .Play_From_Audio:   return "play-from/audio"
	case .Play_From_Player:  return "play-from/player"
	case .Pause:             return "pause"
	case .Pause_Sync:        return "pause/sync"
	case .Pause_Audio:       return "pause/audio-stop"
	case .Pause_Player:      return "pause/player"
	case .Audio_Stop:        return "audio-stop"
	case .Audio_Stop_Device: return "audio-stop/device"
	case .Audio_Stop_Kill:   return "audio-stop/kill"
	case .Audio_Stop_Join:   return "audio-stop/join"
	case .Audio_Play:        return "audio-play"
	case .Audio_Play_Stop:   return "audio-play/stop-old"
	case .Audio_Play_Spawn:  return "audio-play/spawn"
	case .Audio_Play_Wait:   return "audio-play/prebuffer"
	case .Audio_Play_Start:  return "audio-play/start"
	case .Player_Play:       return "player-play"
	case .Player_Pause:      return "player-pause"
	}
	return "unknown"
}

diag_now_ms :: proc() -> f64 {
	return time.duration_milliseconds(time.tick_since(diag_origin))
}

diag_path :: proc(name: string) -> string {
	return fmt.aprintf("%s\\%s", diag_dir, name)
}

diag_enabled: bool

diag_configure :: proc(enabled: bool) {
	diag_enabled = enabled
}

diag_init :: proc() {
	if diag_ready {
		return
	}
	if !diag_enabled {
		return
	}
	env := os.get_env("APPDATA")
	defer if env != "" {
		delete(env)
	}
	root := env
	if root == "" {
		root = "."
	}
	diag_dir = fmt.aprintf("%s\\CapOdin", root)
	_ = os.make_directory(diag_dir)
	log_path := diag_path("diagnostics.log")
	watchdog_path := diag_path("watchdog.log")
	diag_log_file, _ = os2.open(log_path, {.Write, .Create, .Trunc})
	diag_watchdog_file, _ = os2.open(watchdog_path, {.Write, .Create, .Trunc})
	delete(log_path)
	delete(watchdog_path)
	if diag_log_file == nil && diag_watchdog_file == nil {
		delete(diag_dir)
		diag_dir = ""
		return
	}
	diag_origin = time.tick_now()
	diag_ready = true
	stamp_buf: [64]u8
	stamp := time.to_string_hms(time.now(), stamp_buf[:])
	diag_log("--- Cap Studio diagnostics %s ---", stamp)
	diag_log("log dir %s", diag_dir)
	diag_watchdog = thread.create(diag_watchdog_worker)
	if diag_watchdog != nil {
		thread.start(diag_watchdog)
	}
}

diag_shutdown :: proc() {
	if !diag_ready {
		return
	}
	sync.atomic_store(&diag_watchdog_stop, true)
	if diag_watchdog != nil {
		thread.join(diag_watchdog)
		thread.destroy(diag_watchdog)
		diag_watchdog = nil
	}
	diag_log("--- diagnostics stop ---")
	sync.lock(&diag_mutex)
	if diag_log_file != nil {
		os2.close(diag_log_file)
		diag_log_file = nil
	}
	sync.unlock(&diag_mutex)
	sync.lock(&diag_watchdog_mutex)
	if diag_watchdog_file != nil {
		os2.close(diag_watchdog_file)
		diag_watchdog_file = nil
	}
	sync.unlock(&diag_watchdog_mutex)
	if diag_dir != "" {
		delete(diag_dir)
		diag_dir = ""
	}
	diag_ready = false
}

diag_log :: proc(format: string, args: ..any) {
	if !diag_ready || diag_log_file == nil {
		return
	}
	sync.lock(&diag_mutex)
	defer sync.unlock(&diag_mutex)
	if diag_log_file == nil {
		return
	}
	text := fmt.aprintf(format, ..args)
	defer delete(text)
	line := fmt.aprintf("%10.2f ms [%5d] %s\n", diag_now_ms(), win32.GetCurrentThreadId(), text)
	defer delete(line)
	_, _ = os2.write(diag_log_file, transmute([]u8)line)
}

diag_mark_ui :: proc() {
	if diag_ready {
		sync.atomic_store(&diag_heartbeat_ms, u64(diag_now_ms()))
	}
}

diag_mark_stage :: proc(stage: Diag_Stage) {
	if !diag_ready {
		return
	}
	value := i32(stage)
	if sync.atomic_load(&diag_stage) == value {
		return
	}
	sync.atomic_store(&diag_stage, value)
	diag_log("stage %s", diag_stage_name(stage))
}

diag_stage_text :: proc() -> string {
	return diag_stage_name(Diag_Stage(int(sync.atomic_load(&diag_stage))))
}

diag_watchdog_log :: proc(format: string, args: ..any) {
	if !diag_ready || diag_watchdog_file == nil {
		return
	}
	sync.lock(&diag_watchdog_mutex)
	defer sync.unlock(&diag_watchdog_mutex)
	if diag_watchdog_file == nil {
		return
	}
	text := fmt.aprintf(format, ..args)
	defer delete(text)
	line := fmt.aprintf("%10.2f ms [%5d] %s\n", diag_now_ms(), win32.GetCurrentThreadId(), text)
	defer delete(line)
	_, _ = os2.write(diag_watchdog_file, transmute([]u8)line)
}

diag_write_dump :: proc() {
	if diag_dir == "" {
		return
	}
	path := fmt.aprintf("%s\\hang-%d.dmp", diag_dir, time.time_to_unix_nano(time.now()))
	defer delete(path)
	wide := win32.utf8_to_utf16_alloc(path, context.allocator)
	defer delete(wide)
	if len(wide) == 0 {
		diag_watchdog_log("dump: could not convert %s", path)
		return
	}
	handle := win32.CreateFileW(
		win32.LPCWSTR(raw_data(wide)),
		win32.GENERIC_WRITE,
		0,
		nil,
		win32.CREATE_ALWAYS,
		win32.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if handle == win32.INVALID_HANDLE_VALUE {
		diag_watchdog_log("dump: CreateFile failed error=%d", win32.GetLastError())
		return
	}
	defer win32.CloseHandle(handle)
	ok := win32.MiniDumpWriteDump(
		win32.GetCurrentProcess(),
		win32.GetCurrentProcessId(),
		handle,
		win32.MINIDUMP_TYPE.WithThreadInfo,
		nil,
		nil,
		nil,
	)
	if ok {
		diag_watchdog_log("dump: %s", path)
	} else {
		diag_watchdog_log("dump: MiniDumpWriteDump failed error=%d", win32.GetLastError())
	}
}

diag_watchdog_worker :: proc(t: ^thread.Thread) {
	context = runtime.default_context()
	for !bool(sync.atomic_load(&diag_watchdog_stop)) {
		time.sleep(250 * time.Millisecond)
		now := diag_now_ms()
		last := f64(sync.atomic_load(&diag_heartbeat_ms))
		age := max(now - last, 0)
		if age >= DIAG_STALL_MS {
			if !diag_watchdog_stalling {
				diag_watchdog_stalling = true
				diag_watchdog_log(
					"UI STALL %.1f ms lastHeartbeat=%.1fms stage=%s",
					age,
					last,
					diag_stage_text(),
				)
				if !diag_watchdog_dumped {
					diag_watchdog_dumped = true
					diag_write_dump()
				}
			} else {
				diag_watchdog_log("UI STILL STALLED %.1f ms stage=%s", age, diag_stage_text())
			}
		} else if age <= DIAG_RECOVER_MS && diag_watchdog_stalling {
			diag_watchdog_stalling = false
			diag_watchdog_dumped = false
			diag_log("watchdog: UI recovered (heartbeat age %.1f ms)", age)
			diag_watchdog_log("UI recovered age=%.1f ms", age)
		}
	}
}

diag_mouse_x :: proc(lp: win32.LPARAM) -> i32 {
	return i32(i16(u16(lp & 0xFFFF)))
}

diag_mouse_y :: proc(lp: win32.LPARAM) -> i32 {
	return i32(i16(u16((lp >> 16) & 0xFFFF)))
}

diag_window_proc :: proc "system" (
	hwnd: win32.HWND,
	msg: win32.UINT,
	wparam: win32.WPARAM,
	lparam: win32.LPARAM,
) -> win32.LRESULT {
	context = runtime.default_context()
	switch msg {
	case win32.WM_LBUTTONDOWN:
		diag_log("win LBUTTONDOWN %d,%d", diag_mouse_x(lparam), diag_mouse_y(lparam))
	case win32.WM_LBUTTONUP:
		diag_log("win LBUTTONUP %d,%d", diag_mouse_x(lparam), diag_mouse_y(lparam))
	case win32.WM_ACTIVATE:
		diag_log("win ACTIVATE state=%d", u16(wparam & 0xFFFF))
	case win32.WM_SETFOCUS:
		diag_log("win SETFOCUS")
	case win32.WM_KILLFOCUS:
		diag_log("win KILLFOCUS")
	case win32.WM_CAPTURECHANGED:
		diag_log("win CAPTURECHANGED new=%v", rawptr(uintptr(lparam)))
	case win32.WM_MOUSEACTIVATE:
		diag_log("win MOUSEACTIVATE")
	}
	return win32.CallWindowProcW(diag_old_wndproc, hwnd, msg, wparam, lparam)
}

apply_window_theme :: proc(win: ^bui.BKWindow, dark: bool) {
	if win == nil {
		return
	}
	hwnd := win32.HWND(bui.BK_window_handle(win))
	if hwnd == nil {
		return
	}
	immersive := win32.BOOL(0)
	if dark {
		immersive = win32.BOOL(1)
	}
	_ = win32.DwmSetWindowAttribute(
		hwnd,
		u32(win32.DWMWINDOWATTRIBUTE.DWMWA_USE_IMMERSIVE_DARK_MODE),
		&immersive,
		u32(size_of(immersive)),
	)
	border := win32.DWORD(dark ? 0x00202020 : 0x00C8C8C8)
	_ = win32.DwmSetWindowAttribute(
		hwnd,
		u32(win32.DWMWINDOWATTRIBUTE.DWMWA_BORDER_COLOR),
		&border,
		u32(size_of(border)),
	)
}

diag_subclass_window :: proc(win: ^bui.BKWindow) {
	if !diag_ready || win == nil {
		return
	}
	hwnd := win32.HWND(bui.BK_window_handle(win))
	if hwnd == nil || hwnd == diag_subclass_hwnd {
		return
	}
	if diag_subclass_hwnd != nil {
		diag_log("subclass: ignoring second window %v", rawptr(hwnd))
		return
	}
	old := win32.SetWindowLongPtrW(
		hwnd,
		win32.GWLP_WNDPROC,
		win32.LONG_PTR(transmute(uintptr)diag_window_proc),
	)
	diag_old_wndproc = transmute(win32.WNDPROC)old
	diag_subclass_hwnd = hwnd
	diag_log("subclass window hwnd=%v", rawptr(hwnd))
}

diag_window_state :: proc(win: ^bui.BKWindow) {
	if !diag_ready || win == nil {
		return
	}
	hwnd := win32.HWND(bui.BK_window_handle(win))
	fg := win32.GetForegroundWindow()
	pt: win32.POINT
	_ = win32.GetCursorPos(&pt)
	info: GUITHREADINFO
	info.cbSize = size_of(GUITHREADINFO)
	fg_thread := win32.GetWindowThreadProcessId(fg, nil)
	_ = GetGUIThreadInfo(fg_thread, &info)
	diag_log(
		"winstate app=%v fg=%v cursor=%d,%d active=%v focus=%v capture=%v playing=%v",
		rawptr(hwnd),
		rawptr(fg),
		pt.x,
		pt.y,
		rawptr(info.hwndActive),
		rawptr(info.hwndFocus),
		rawptr(info.hwndCapture),
		editor.transport.playing,
	)
}


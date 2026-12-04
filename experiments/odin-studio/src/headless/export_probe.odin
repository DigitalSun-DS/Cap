package headless

import "core:fmt"
import "core:math"
import "core:time"

import "../child"
import "../ffmpeg"

audio_rms_db :: proc(path: string) -> (db: f64, seconds: f64, ok: bool) {
	args := []string{
		ffmpeg.ffmpeg_path(),
		"-hide_banner",
		"-loglevel", "error",
		"-i", path,
		"-vn",
		"-ac", "1",
		"-ar", "8000",
		"-f", "s16le",
		"-",
	}
	process, started, spawn_err := child.spawn(args)
	if !started {
		fmt.eprintfln("export truth: audio pipe: %s", spawn_err)
		delete(spawn_err)
		return 0, 0, false
	}
	defer child.close(&process)

	sum: f64
	count: int
	buffer: [8192]u8
	misses := 0
	for {
		has_data, exited := child.poll(&process)
		if has_data {
			misses = 0
			n, _ := child.read(&process, buffer[:])
			samples := n / 2
			for index in 0 ..< samples {
				value := i16(u16(buffer[index * 2]) | u16(buffer[index * 2 + 1]) << 8)
				sum += f64(value) * f64(value)
				count += 1
			}
		}
		if exited {
			break
		}
		if !has_data {
			if misses < 64 {
				time.sleep(0)
				misses += 1
			} else {
				time.sleep(1 * time.Millisecond)
			}
		}
	}
	if count == 0 {
		return 0, 0, false
	}
	rms := math.sqrt(sum / f64(count)) / 32768.0
	return 20 * math.log10(max(rms, 1e-9)), f64(count) / 8000, true
}

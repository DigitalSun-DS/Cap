package recorder

import "core:os"

import "queue"
import "wav"

Frame_Queue :: queue.Frame_Queue
Queue_Entry :: queue.Queue_Entry

CAPTURE_QUEUE_SLOTS :: queue.CAPTURE_QUEUE_SLOTS
CAPTURE_QUEUE_BUFFERS :: queue.CAPTURE_QUEUE_BUFFERS

frame_queue_init :: queue.frame_queue_init
frame_queue_destroy :: queue.frame_queue_destroy
frame_queue_push :: queue.frame_queue_push
frame_queue_take :: queue.frame_queue_take
frame_queue_release :: queue.frame_queue_release
frame_queue_claim :: queue.frame_queue_claim
frame_queue_finish :: queue.frame_queue_finish
frame_queue_finished :: queue.frame_queue_finished

write_wav :: proc(
	path: string,
	samples: []i16,
	channels: u16 = AUDIO_CHANNELS,
	sample_rate: u32 = AUDIO_SAMPLE_RATE,
) -> os.Error {
	return wav.write_wav(path, samples, channels, sample_rate)
}

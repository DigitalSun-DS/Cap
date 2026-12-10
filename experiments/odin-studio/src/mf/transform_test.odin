package mf

import "core:testing"

@(test)
test_decoder_sample_count_keeps_batch_headroom :: proc(t: ^testing.T) {
	testing.expect_value(t, decoder_sample_count(6), u32(10))
	testing.expect_value(t, decoder_sample_count(1), u32(5))
	testing.expect_value(t, decoder_sample_count(8), u32(12))
	testing.expect_value(t, decoder_sample_count(0), u32(4))
	testing.expect_value(t, decoder_sample_count(100), u32(32))
}

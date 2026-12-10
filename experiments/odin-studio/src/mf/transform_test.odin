package mf

import "core:testing"

@(test)
test_decoder_output_sample_count_is_five :: proc(t: ^testing.T) {
	testing.expect_value(t, decoder_output_sample_count(), u32(5))
}

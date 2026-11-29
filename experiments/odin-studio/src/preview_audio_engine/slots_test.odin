package preview_audio_engine

import "core:testing"

expect_near :: proc(t: ^testing.T, actual, expected: f64, label: string) {
	testing.expectf(t, abs(actual - expected) < 1e-9, "%s: got %v, want %v", label, actual, expected)
}

expect_equal :: proc(t: ^testing.T, actual, expected: int, label: string) {
	testing.expectf(t, actual == expected, "%s: got %d, want %d", label, actual, expected)
}

expect_bool :: proc(t: ^testing.T, actual, expected: bool, label: string) {
	testing.expectf(t, actual == expected, "%s: got %v, want %v", label, actual, expected)
}

@(test)
test_inactive_slot_valid :: proc(t: ^testing.T) {
	slot, ok := inactive_slot(0)
	expect_equal(t, slot, 1, "active 0 leaves slot 1 inactive")
	expect_bool(t, ok, true, "active 0 is valid")
	slot, ok = inactive_slot(1)
	expect_equal(t, slot, 0, "active 1 leaves slot 0 inactive")
	expect_bool(t, ok, true, "active 1 is valid")
}

@(test)
test_inactive_slot_invalid :: proc(t: ^testing.T) {
	slot, ok := inactive_slot(NONE)
	expect_equal(t, slot, NONE, "a negative active has no inactive slot")
	expect_bool(t, ok, false, "a negative active is rejected")
	slot, ok = inactive_slot(SLOTS)
	expect_equal(t, slot, NONE, "an out-of-range active has no inactive slot")
	expect_bool(t, ok, false, "an out-of-range active is rejected")
	slot, ok = inactive_slot(99)
	expect_equal(t, slot, NONE, "a far out-of-range active has no inactive slot")
	expect_bool(t, ok, false, "a far out-of-range active is rejected")
}

@(test)
test_activation_ready_closed :: proc(t: ^testing.T) {
	testing.expect(t, !activation_ready(false, 1, false), "a closed reader blocks even a full buffer")
	testing.expect(t, !activation_ready(false, 1, true), "a closed reader blocks even at eof")
}

@(test)
test_activation_ready_buffer :: proc(t: ^testing.T) {
	testing.expect(t, !activation_ready(true, 0, false), "an empty buffer blocks")
	testing.expect(t, !activation_ready(true, 0.005, false), "a low buffer blocks")
	testing.expect(
		t,
		!activation_ready(true, MIN_ACTIVATION_BUFFERED, false),
		"the minimum buffer is exclusive",
	)
	testing.expect(
		t,
		activation_ready(true, MIN_ACTIVATION_BUFFERED * 2, false),
		"a buffer over the minimum activates",
	)
}

@(test)
test_activation_ready_eof :: proc(t: ^testing.T) {
	testing.expect(t, activation_ready(true, 0, true), "eof bypasses the buffer gate")
	testing.expect(
		t,
		activation_ready(true, MIN_ACTIVATION_BUFFERED, true),
		"eof activates at the minimum buffer",
	)
}

@(test)
test_activate_swap :: proc(t: ^testing.T) {
	old, next, ok := activate(0, 1, true, 0.5, false)
	expect_equal(t, old, 0, "slot 0 stays the old session")
	expect_equal(t, next, 1, "slot 1 becomes the next session")
	expect_bool(t, ok, true, "a ready pending session activates")
	old, next, ok = activate(1, 0, true, 0.5, false)
	expect_equal(t, old, 1, "slot 1 stays the old session")
	expect_equal(t, next, 0, "slot 0 becomes the next session")
	expect_bool(t, ok, true, "the reverse swap activates")
}

@(test)
test_activate_requires_buffer :: proc(t: ^testing.T) {
	old, next, ok := activate(0, 1, false, 1, false)
	expect_equal(t, old, NONE, "a closed reader returns no old slot")
	expect_equal(t, next, 0, "a closed reader keeps the active slot")
	expect_bool(t, ok, false, "a closed reader cannot activate")
	old, next, ok = activate(0, 1, true, MIN_ACTIVATION_BUFFERED, false)
	expect_equal(t, old, NONE, "low buffer returns no old slot")
	expect_equal(t, next, 0, "low buffer keeps the active slot")
	expect_bool(t, ok, false, "low buffer cannot activate")
	old, next, ok = activate(0, 1, true, 0, true)
	expect_equal(t, old, 0, "eof activates the old slot")
	expect_equal(t, next, 1, "eof activates the next slot")
	expect_bool(t, ok, true, "eof activates without a buffer")
}

@(test)
test_activate_rejects_invalid_slots :: proc(t: ^testing.T) {
	old, next, ok := activate(0, 0, true, 1, false)
	expect_equal(t, old, NONE, "identical slots are rejected")
	expect_equal(t, next, 0, "identical slots keep the active slot")
	expect_bool(t, ok, false, "identical slots cannot activate")
	old, next, ok = activate(NONE, 0, true, 1, false)
	expect_equal(t, old, NONE, "an invalid active slot is rejected")
	expect_equal(t, next, NONE, "an invalid active slot is returned unchanged")
	expect_bool(t, ok, false, "an invalid active slot cannot activate")
	old, next, ok = activate(0, SLOTS, true, 1, false)
	expect_equal(t, old, NONE, "an invalid pending slot is rejected")
	expect_equal(t, next, 0, "an invalid pending slot keeps the active slot")
	expect_bool(t, ok, false, "an invalid pending slot cannot activate")
}

@(test)
test_position_signed :: proc(t: ^testing.T) {
	expect_near(
		t,
		clock_position(10, 48000, 480, true, 48000),
		10.99,
		"a signed read above latency moves forward",
	)
	expect_near(t, clock_position(10, 24000, 480, true, 48000), 10.49, "a half-second read")
	expect_near(
		t,
		clock_position(10, 0, 480, true, 48000),
		9.99,
		"a signed read below latency moves backward",
	)
	expect_near(
		t,
		clock_position(0, 0, 480, true, 48000),
		-0.01,
		"a signed offset can be negative",
	)
	expect_near(t, clock_position(10, 480, 480, true, 48000), 10.0, "a signed read at latency")
}

@(test)
test_position_unsigned :: proc(t: ^testing.T) {
	expect_near(
		t,
		clock_position(5, 960, 480, false, 48000),
		5.01,
		"an unsigned read past latency subtracts it",
	)
	expect_near(t, clock_position(5, 480, 480, false, 48000), 5.0, "an unsigned read at latency clamps")
	expect_near(t, clock_position(5, 100, 480, false, 48000), 5.0, "an unsigned read below latency clamps")
	expect_near(t, clock_position(5, 0, 480, false, 48000), 5.0, "a zero read clamps")
}

@(test)
test_position_zero_rate :: proc(t: ^testing.T) {
	expect_near(t, clock_position(3.5, 48000, 480, true, 0), 3.5, "a signed zero rate guards")
	expect_near(t, clock_position(3.5, 48000, 480, false, 0), 3.5, "an unsigned zero rate guards")
}

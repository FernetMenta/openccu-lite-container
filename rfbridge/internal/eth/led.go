// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)
package eth

// LED bits of the command 3 payload (E-13, spec section 15). piVCCU's hb_rf_eth.c keeps one byte,
// gpio_value, with the LED lines as bits and sends it as the one payload byte of command 3
// (hb_rf_eth_send_gpio). Bit 0 is the red, bit 1 the green and bit 2 the blue line (the gpio chip
// has the three lines "HB-RF-ETH HM_RED", "HM_GREEN", "HM_BLUE" in this order). A set bit is a lit LED:
// the vendor LED class driver (rpi_rf_mod_led.c) writes 1 for brightness above 0.
const (
	LEDRed   byte = 1 << 0
	LEDGreen byte = 1 << 1
	LEDBlue  byte = 1 << 2
)

// LEDPayload returns the payload byte of command 3 for the setting "on" or "off". "on" is the state
// the vendor stack gives a module after start: red and green lit, blue dark (rpi_rf_mod_led.c creates
// red and green with the trigger default-on and blue with none). "off" clears all three. Any other
// setting (the empty string) returns ok false: nothing is sent.
func LEDPayload(setting string) (b byte, ok bool) {
	switch setting {
	case "on":
		return LEDRed | LEDGreen, true
	case "off":
		return 0, true
	}
	return 0, false
}

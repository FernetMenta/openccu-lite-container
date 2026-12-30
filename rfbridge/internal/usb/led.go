// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package usb

// LED lines of the HB-RF-USB-2 (spec section 15, O-11). piVCCU's hb_rf_usb_2.c exposes GPIO.1 to
// GPIO.3 of the CP2102N as the lines "R_LED", "G_LED" and "B_LED" (hb_rf_usb_2_gpio_names), in
// this order (hb_rf_usb_2_get_led_gpio_index returns gc.base for red, +1 for green, +2 for blue).
// It writes them with the latch mask LED_GPIO_MASK = BIT(1)|BIT(2)|BIT(3) = 0x0E and the state
// gpio_value << 1. A set line is a lit LED (rpi_rf_mod_led.c writes 1 for brightness above 0).
// At probe the vendor driver starts with gpio_value 0x03: red and green lit, blue dark.
// Only CP2102N parts (chip type 0x20 to 0x22) have the lines (U-33).

// LEDLatch returns the latch mask and state for the setting "on" or "off". "on" is the vendor
// stack's state after start: red and green lit, blue dark. "off" clears the three lines. Any other
// setting (the empty string) returns ok false: nothing is written.
func LEDLatch(setting string) (mask, state byte, ok bool) {
	switch setting {
	case "on":
		return gpioLEDs, gpioRed | gpioGreen, true
	case "off":
		return gpioLEDs, 0, true
	}
	return 0, 0, false
}

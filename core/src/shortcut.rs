//! Pure modifier-key gesture recognizer (double-tap, single-tap, hold-to-talk)
//! and macOS hardware modifier mask helpers.
//!
//! Pure safe Rust (`#[forbid(unsafe_code)]`), stack-allocated `#[repr(C)]` state.

pub const HOLD_TOLERANCE: f64 = 0.01;

#[repr(u8)]
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub enum GestureOutput {
    None = 0,
    Start = 1,
    Stop = 2,
    Cancel = 3,
}

/// Device-dependent modifier bit for one physical key (left/right reported separately).
pub const fn device_mask(key_code: u16) -> Option<usize> {
    match key_code {
        55 => Some(0x08),   // left ⌘
        54 => Some(0x10),   // right ⌘
        58 => Some(0x20),   // left ⌥
        61 => Some(0x40),   // right ⌥
        56 => Some(0x02),   // left ⇧
        60 => Some(0x04),   // right ⇧
        59 => Some(0x01),   // left ⌃
        62 => Some(0x2000), // right ⌃
        _ => None,
    }
}

/// Combined left+right device bits for the modifier family of `key_code`.
pub const fn device_pair_mask(key_code: u16) -> Option<usize> {
    match key_code {
        54 | 55 => Some(0x08 | 0x10),
        58 | 61 => Some(0x20 | 0x40),
        56 | 60 => Some(0x02 | 0x04),
        59 | 62 => Some(0x01 | 0x2000),
        _ => None,
    }
}

/// Whether physical modifier `key_code` is down given `raw_flags` and its generic modifier flag.
pub const fn is_key_down(key_code: u16, raw_flags: usize, generic_flag_present: bool) -> bool {
    if !generic_flag_present {
        return false;
    }
    if let (Some(mask), Some(pair)) = (device_mask(key_code), device_pair_mask(key_code)) {
        if (raw_flags & pair) != 0 {
            return (raw_flags & mask) != 0;
        }
    }
    true
}

/// Pure double-tap / single-tap / hold-to-talk state machine.
#[repr(C)]
#[derive(Copy, Clone, Debug)]
pub struct TapGesture {
    pub max_tap: f64,
    pub max_gap: f64,
    pub hold_delay: f64,
    down_at: f64,
    last_tap_up: f64,
    down_key_code: u16,
    pub hold_active: bool,
    has_down_at: bool,
    has_down_key_code: bool,
    spoiled: bool,
    has_last_tap_up: bool,
    started_on_down: bool,
}

impl Default for TapGesture {
    fn default() -> Self {
        Self::new()
    }
}

impl TapGesture {
    pub const fn new() -> Self {
        Self {
            max_tap: 0.35,
            max_gap: 0.45,
            hold_delay: 0.40,
            hold_active: false,
            has_down_at: false,
            down_at: 0.0,
            has_down_key_code: false,
            down_key_code: 0,
            spoiled: false,
            has_last_tap_up: false,
            last_tap_up: 0.0,
            started_on_down: false,
        }
    }

    pub const fn is_pressed(&self) -> bool {
        self.has_down_at
    }

    pub fn trigger_down(&mut self, t: f64, key_code: Option<u16>, active: bool) -> GestureOutput {
        if self.has_down_at {
            if let (true, Some(code)) = (self.has_down_key_code, key_code) {
                if self.down_key_code == code {
                    self.has_down_at = false;
                    self.has_down_key_code = false;
                    self.spoiled = false;
                    self.hold_active = false;
                    self.started_on_down = false;
                } else {
                    self.spoiled = true;
                    self.has_last_tap_up = false;
                    return GestureOutput::None;
                }
            } else {
                self.spoiled = true;
                self.has_last_tap_up = false;
                return GestureOutput::None;
            }
        }
        self.has_down_at = true;
        self.down_at = t;
        match key_code {
            Some(c) => {
                self.has_down_key_code = true;
                self.down_key_code = c;
            }
            None => {
                self.has_down_key_code = false;
                self.down_key_code = 0;
            }
        }
        self.spoiled = false;
        self.started_on_down = false;
        if !active && self.has_last_tap_up && (t - self.last_tap_up <= self.max_gap) {
            self.has_last_tap_up = false;
            self.started_on_down = true;
            return GestureOutput::Start;
        }
        GestureOutput::None
    }

    pub fn trigger_up(&mut self, t: f64, active: bool) -> GestureOutput {
        if !self.has_down_at {
            return GestureOutput::None;
        }
        let down = self.down_at;
        self.has_down_at = false;
        self.has_down_key_code = false;
        if self.started_on_down {
            self.started_on_down = false;
            self.has_last_tap_up = false;
            return GestureOutput::None;
        }
        if self.hold_active {
            self.hold_active = false;
            self.has_last_tap_up = false;
            return GestureOutput::Stop;
        }
        if self.spoiled || t - down > self.max_tap {
            self.has_last_tap_up = false;
            return GestureOutput::None;
        }
        if active {
            self.has_last_tap_up = false;
            return GestureOutput::Stop;
        }
        self.has_last_tap_up = true;
        self.last_tap_up = t;
        GestureOutput::None
    }

    pub fn other_input(&mut self) -> GestureOutput {
        if self.has_down_at {
            self.spoiled = true;
        }
        self.has_last_tap_up = false;
        if self.hold_active || self.started_on_down {
            self.hold_active = false;
            self.started_on_down = false;
            return GestureOutput::Cancel;
        }
        GestureOutput::None
    }

    pub fn hold_check(&mut self, t: f64, active: bool) -> GestureOutput {
        if !self.has_down_at
            || self.spoiled
            || active
            || self.hold_active
            || self.started_on_down
            || t - self.down_at < self.hold_delay - HOLD_TOLERANCE
        {
            return GestureOutput::None;
        }
        self.hold_active = true;
        self.has_last_tap_up = false;
        GestureOutput::Start
    }

    pub fn reset(&mut self) {
        self.has_down_at = false;
        self.has_down_key_code = false;
        self.spoiled = false;
        self.has_last_tap_up = false;
        self.hold_active = false;
        self.started_on_down = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn double_tap_and_hold() {
        let mut g = TapGesture::new();
        assert_eq!(g.trigger_down(0.0, Some(54), false), GestureOutput::None);
        assert_eq!(g.trigger_up(0.1, false), GestureOutput::None);
        assert_eq!(g.trigger_down(0.3, Some(54), false), GestureOutput::Start);
        assert_eq!(g.trigger_up(0.38, true), GestureOutput::None);
        assert_eq!(g.trigger_down(5.0, Some(54), true), GestureOutput::None);
        assert_eq!(g.trigger_up(5.1, true), GestureOutput::Stop);

        let mut h = TapGesture::new();
        assert_eq!(h.trigger_down(0.0, Some(54), false), GestureOutput::None);
        assert_eq!(h.hold_check(0.40, false), GestureOutput::Start);
        assert_eq!(h.trigger_up(1.0, true), GestureOutput::Stop);
    }

    #[test]
    fn modifier_masks() {
        assert_eq!(device_mask(54), Some(0x10));
        assert_eq!(device_mask(55), Some(0x08));
        assert!(is_key_down(54, 0x100110, true));
        assert!(!is_key_down(54, 0x100108, true));
        assert!(is_key_down(54, 0x100000, true));
    }
}

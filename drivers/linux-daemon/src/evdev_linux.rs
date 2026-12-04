use std::path::Path;

/// Linux `input_event` synchronization event type (`EV_SYN`).
pub const EV_SYN: u16 = 0;
/// Linux `input_event` key press/release event type (`EV_KEY`).
pub const EV_KEY: u16 = 1;
/// Linux `SYN_REPORT` code terminating an input frame.
pub const SYN_REPORT: u16 = 0;

/// Linux `evdev` keycode for Backspace (`KEY_BACKSPACE`).
pub const KEY_BACKSPACE: u16 = 14;
/// Linux `evdev` keycode for Left Ctrl (`KEY_LEFTCTRL`).
pub const KEY_LEFTCTRL: u16 = 29;
/// Linux `evdev` keycode for Semicolon (`KEY_SEMICOLON`).
pub const KEY_SEMICOLON: u16 = 39;
/// Linux `evdev` keycode for V (`KEY_V`).
pub const KEY_V: u16 = 47;
/// Linux `evdev` keycode for Space (`KEY_SPACE`).
pub const KEY_SPACE: u16 = 57;
/// Linux `evdev` keycode for Left Arrow (`KEY_LEFT`).
pub const KEY_LEFT: u16 = 105;

/// ABI-compatible Linux kernel `struct input_event` payload for `/dev/uinput`.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LinuxInputEvent {
    pub tv_sec: i64,
    pub tv_usec: i64,
    pub kind: u16,
    pub code: u16,
    pub value: i32,
}

impl LinuxInputEvent {
    /// Constructs a synthetic synchronization or key event frame with zero timestamps
    /// (the kernel populates timestamps on `write` to `/dev/uinput`).
    pub const fn new(kind: u16, code: u16, value: i32) -> Self {
        Self {
            tv_sec: 0,
            tv_usec: 0,
            kind,
            code,
            value,
        }
    }
}

/// Builds a 4-event `/dev/uinput` press + `SYN_REPORT` + release + `SYN_REPORT` frame.
pub fn build_uinput_key_tap(code: u16) -> [LinuxInputEvent; 4] {
    [
        LinuxInputEvent::new(EV_KEY, code, 1),
        LinuxInputEvent::new(EV_SYN, SYN_REPORT, 0),
        LinuxInputEvent::new(EV_KEY, code, 0),
        LinuxInputEvent::new(EV_SYN, SYN_REPORT, 0),
    ]
}

/// Maps common Linux `evdev` keycodes onto ASCII trigger characters.
pub fn translate_linux_evdev_key(code: u16, shift: bool) -> Option<char> {
    let ch = match code {
        2..=11 => {
            let unshifted = b"1234567890";
            let shifted = b"!@#$%^&*()";
            let idx = (code - 2) as usize;
            return Some(if shift { shifted[idx] } else { unshifted[idx] } as char);
        }
        16 => 'q',
        17 => 'w',
        18 => 'e',
        19 => 'r',
        20 => 't',
        21 => 'y',
        22 => 'u',
        23 => 'i',
        24 => 'o',
        25 => 'p',
        30 => 'a',
        31 => 's',
        32 => 'd',
        33 => 'f',
        34 => 'g',
        35 => 'h',
        36 => 'j',
        37 => 'k',
        38 => 'l',
        39 => return Some(if shift { ':' } else { ';' }),
        44 => 'z',
        45 => 'x',
        46 => 'c',
        47 => 'v',
        48 => 'b',
        49 => 'n',
        50 => 'm',
        57 => return Some(' '),
        _ => return None,
    };
    Some(if shift { ch.to_ascii_uppercase() } else { ch })
}

/// Read-only check returning `true` when `/dev/uinput` exists on the Linux host.
pub fn uinput_device_exists() -> bool {
    Path::new("/dev/uinput").exists()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn evdev_keycode_translation_and_uinput_tap_frame() {
        assert_eq!(translate_linux_evdev_key(KEY_SEMICOLON, false), Some(';'));
        assert_eq!(translate_linux_evdev_key(KEY_SEMICOLON, true), Some(':'));
        assert_eq!(translate_linux_evdev_key(KEY_SPACE, false), Some(' '));
        assert_eq!(translate_linux_evdev_key(30, false), Some('a'));
        assert_eq!(translate_linux_evdev_key(30, true), Some('A'));

        let frame = build_uinput_key_tap(KEY_BACKSPACE);
        assert_eq!(frame.len(), 4);
        assert_eq!(frame[0], LinuxInputEvent::new(EV_KEY, KEY_BACKSPACE, 1));
        assert_eq!(frame[1], LinuxInputEvent::new(EV_SYN, SYN_REPORT, 0));
        assert_eq!(frame[2], LinuxInputEvent::new(EV_KEY, KEY_BACKSPACE, 0));
        assert_eq!(frame[3], LinuxInputEvent::new(EV_SYN, SYN_REPORT, 0));
    }
}

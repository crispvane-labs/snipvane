use text_expander_desktop::DesktopError;

use crate::KeybdInputRecord;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MouseInput {
    pub dx: i32,
    pub dy: i32,
    pub mouse_data: u32,
    pub dw_flags: u32,
    pub time: u32,
    pub dw_extra_info: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct KeybdInput {
    pub w_vk: u16,
    pub w_scan: u16,
    pub dw_flags: u32,
    pub time: u32,
    pub dw_extra_info: usize,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct HardwareInput {
    pub u_msg: u32,
    pub w_param_l: u16,
    pub w_param_h: u16,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub union InputUnion {
    pub mi: MouseInput,
    pub ki: KeybdInput,
    pub hi: HardwareInput,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Win32Input {
    pub input_type: u32,
    pub union_data: InputUnion,
}

impl From<&KeybdInputRecord> for Win32Input {
    fn from(record: &KeybdInputRecord) -> Self {
        Self {
            input_type: crate::INPUT_KEYBOARD,
            union_data: InputUnion {
                ki: KeybdInput {
                    w_vk: record.vk,
                    w_scan: record.scan,
                    dw_flags: record.flags,
                    time: 0,
                    dw_extra_info: record.extra_info as usize,
                },
            },
        }
    }
}

/// Returns `std::mem::size_of::<Win32Input>()` (40 bytes on 64-bit x86_64/ARM64 Windows).
pub fn win32_input_struct_size() -> usize {
    std::mem::size_of::<Win32Input>()
}

#[cfg(target_os = "windows")]
mod native {
    use text_expander_desktop::DesktopError;

    use super::Win32Input;
    use crate::KeybdInputRecord;

    #[link(name = "user32")]
    extern "system" {
        fn SendInput(c_inputs: u32, p_inputs: *const Win32Input, cb_size: i32) -> u32;
    }

    pub fn send_win32_inputs(records: &[KeybdInputRecord]) -> Result<u32, DesktopError> {
        if records.is_empty() {
            return Ok(0);
        }
        let inputs: Vec<Win32Input> = records.iter().map(Win32Input::from).collect();
        let count = u32::try_from(inputs.len())
            .map_err(|_| DesktopError::Driver("SendInput batch exceeds u32::MAX".to_string()))?;
        let cb_size = i32::try_from(std::mem::size_of::<Win32Input>())
            .map_err(|_| DesktopError::Driver("Win32Input size overflow".to_string()))?;

        // SAFETY: `inputs` is a contiguous initialized slice of `count` `Win32Input` structs
        // matching `user32!SendInput` C ABI layout (`INPUT`).
        let sent = unsafe { SendInput(count, inputs.as_ptr(), cb_size) };
        if sent != count {
            return Err(DesktopError::Driver(format!(
                "Win32 SendInput injected {sent}/{count} events (UIPI elevated target or desktop lock may have blocked injection)"
            )));
        }
        Ok(sent)
    }
}

#[cfg(not(target_os = "windows"))]
mod native {
    use text_expander_desktop::DesktopError;

    use crate::KeybdInputRecord;

    pub fn send_win32_inputs(records: &[KeybdInputRecord]) -> Result<u32, DesktopError> {
        let _ = records.len();
        Err(DesktopError::Driver(
            "Win32 SendInput requires Windows".to_string(),
        ))
    }
}

/// Dispatches `KeybdInputRecord` structs to `user32!SendInput` on Windows (or returns an explicit
/// driver error on non-Windows hosts).
pub fn send_win32_inputs(records: &[KeybdInputRecord]) -> Result<u32, DesktopError> {
    native::send_win32_inputs(records)
}

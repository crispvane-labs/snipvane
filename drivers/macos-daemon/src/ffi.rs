use text_expander_desktop::DesktopError;

#[cfg(target_os = "macos")]
mod native {
    use std::ffi::{c_ulong, c_void};

    use text_expander_desktop::DesktopError;

    use crate::{
        K_CG_EVENT_SOURCE_USER_DATA, K_CG_SESSION_EVENT_TAP, MACOS_MAX_UNICODE_CHUNK_UTF16,
    };

    type CGEventRef = *mut c_void;
    type CGEventSourceRef = *const c_void;
    type CFTypeRef = *const c_void;

    #[link(name = "Carbon", kind = "framework")]
    extern "C" {
        fn IsSecureEventInputEnabled() -> u8;
    }

    #[link(name = "ApplicationServices", kind = "framework")]
    extern "C" {
        fn AXIsProcessTrusted() -> u8;
    }

    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        fn CGEventCreateKeyboardEvent(
            source: CGEventSourceRef,
            virtual_key: u16,
            key_down: bool,
        ) -> CGEventRef;
        fn CGEventKeyboardSetUnicodeString(
            event: CGEventRef,
            string_length: c_ulong,
            unicode_string: *const u16,
        );
        fn CGEventSetIntegerValueField(event: CGEventRef, field: u32, value: i64);
        fn CGEventSetFlags(event: CGEventRef, flags: u64);
        fn CGEventPost(tap: u32, event: CGEventRef);
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        fn CFRelease(cf: CFTypeRef);
    }

    struct OwnedCgEvent(CGEventRef);

    impl Drop for OwnedCgEvent {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: `self.0` was created by `CGEventCreateKeyboardEvent` and is non-null.
                unsafe { CFRelease(self.0.cast()) };
            }
        }
    }

    /// Queries Carbon's read-only secure event input indicator (`IsSecureEventInputEnabled`).
    pub fn is_secure_event_input_enabled() -> bool {
        // SAFETY: `IsSecureEventInputEnabled` takes no arguments and reads kernel/HIToolbox state.
        unsafe { IsSecureEventInputEnabled() != 0 }
    }

    /// Queries Accessibility trust without opening any OS permission prompt.
    pub fn is_accessibility_trusted_readonly() -> bool {
        // SAFETY: `AXIsProcessTrusted` is read-only and never invokes TCC prompt dialogs.
        unsafe { AXIsProcessTrusted() != 0 }
    }

    /// Creates, tags (`kCGEventSourceUserData`), and posts a synthetic macOS `CGEvent`.
    pub fn post_cg_key_event(
        virtual_key: u16,
        key_down: bool,
        flags: Option<u64>,
        unicode_utf16: Option<&[u16]>,
        user_data_tag: u64,
    ) -> Result<(), DesktopError> {
        if !is_accessibility_trusted_readonly() {
            return Err(DesktopError::Driver(
                "macOS Accessibility permission is required before posting synthetic CGEvents"
                    .to_string(),
            ));
        }

        if let Some(units) = unicode_utf16 {
            if units.len() > MACOS_MAX_UNICODE_CHUNK_UTF16 {
                return Err(DesktopError::Driver(format!(
                    "CGEvent UTF-16 slice exceeds {MACOS_MAX_UNICODE_CHUNK_UTF16} units"
                )));
            }
        }

        // SAFETY: Passing null source uses the system default event source and returns an owned CGEventRef.
        let event_ptr =
            unsafe { CGEventCreateKeyboardEvent(std::ptr::null(), virtual_key, key_down) };
        if event_ptr.is_null() {
            return Err(DesktopError::Driver(
                "CGEventCreateKeyboardEvent returned null".to_string(),
            ));
        }
        let owned = OwnedCgEvent(event_ptr);

        // SAFETY: `owned.0` is a valid non-null CGEventRef for the lifetime of this call.
        unsafe {
            CGEventSetIntegerValueField(owned.0, K_CG_EVENT_SOURCE_USER_DATA, user_data_tag as i64);
            if let Some(flag_mask) = flags {
                CGEventSetFlags(owned.0, flag_mask);
            }
            if let Some(units) = unicode_utf16 {
                CGEventKeyboardSetUnicodeString(owned.0, units.len() as c_ulong, units.as_ptr());
            }
            CGEventPost(K_CG_SESSION_EVENT_TAP, owned.0);
        }

        Ok(())
    }
}

#[cfg(not(target_os = "macos"))]
mod native {
    use text_expander_desktop::DesktopError;

    pub fn is_secure_event_input_enabled() -> bool {
        false
    }

    pub fn is_accessibility_trusted_readonly() -> bool {
        false
    }

    pub fn post_cg_key_event(
        _virtual_key: u16,
        _key_down: bool,
        _flags: Option<u64>,
        _unicode_utf16: Option<&[u16]>,
        _user_data_tag: u64,
    ) -> Result<(), DesktopError> {
        Err(DesktopError::Driver(
            "CoreGraphics event posting requires macOS".to_string(),
        ))
    }
}

/// Returns `true` when macOS Secure Event Input (`IsSecureEventInputEnabled()`) is active.
pub fn is_secure_event_input_enabled() -> bool {
    native::is_secure_event_input_enabled()
}

/// Returns `true` when macOS Accessibility permission (`AXIsProcessTrusted()`) is already granted.
/// Never triggers the macOS permission prompt (`AXIsProcessTrustedWithOptions`).
pub fn is_accessibility_trusted_readonly() -> bool {
    native::is_accessibility_trusted_readonly()
}

/// Posts a single tagged `CGEvent` on macOS (or returns a driver error on non-macOS hosts).
pub fn post_cg_key_event(
    virtual_key: u16,
    key_down: bool,
    flags: Option<u64>,
    unicode_utf16: Option<&[u16]>,
    user_data_tag: u64,
) -> Result<(), DesktopError> {
    native::post_cg_key_event(virtual_key, key_down, flags, unicode_utf16, user_data_tag)
}

use unicode_segmentation::UnicodeSegmentation;
use zeroize::Zeroize;

/// Bounded, volatile in-memory keystroke ring buffer.
///
/// Keystrokes are never written to disk, crash reports, or network storage, and are
/// explicitly zeroized when cleared or dropped.
#[derive(Debug)]
pub struct VolatileKeystrokeBuffer {
    buf: String,
    max_chars: usize,
    last_input_ms: Option<u64>,
    idle_timeout_ms: u64,
}

impl VolatileKeystrokeBuffer {
    /// Default bounded window (64 Unicode scalar values).
    pub const DEFAULT_MAX_CHARS: usize = 64;
    /// Default idle expiration window (5 seconds).
    pub const DEFAULT_IDLE_TIMEOUT_MS: u64 = 5_000;

    pub fn new(max_chars: usize, idle_timeout_ms: u64) -> Self {
        Self {
            buf: String::with_capacity(max_chars.min(256)),
            max_chars: max_chars.max(1),
            last_input_ms: None,
            idle_timeout_ms,
        }
    }

    /// Clears the buffer if the elapsed time since the previous keystroke exceeds `idle_timeout_ms`.
    pub fn clear_if_expired(&mut self, now_ms: u64) {
        if let Some(prev) = self.last_input_ms {
            if now_ms.saturating_sub(prev) > self.idle_timeout_ms {
                self.clear();
            }
        }
    }

    /// Pushes one character into the bounded buffer, evicting oldest characters when full.
    pub fn push_char(&mut self, ch: char, now_ms: u64) {
        self.clear_if_expired(now_ms);
        self.buf.push(ch);
        self.last_input_ms = Some(now_ms);
        self.trim_to_max_chars();
    }

    /// Removes the most recent grapheme cluster, which is what Backspace deletes in a text field.
    pub fn backspace(&mut self) {
        if let Some((start, _)) = self.buf.grapheme_indices(true).next_back() {
            self.buf.truncate(start);
        }
    }

    /// Zeroizes and clears all buffered keystrokes.
    pub fn clear(&mut self) {
        self.buf.zeroize();
        self.buf.clear();
        self.last_input_ms = None;
    }

    /// Replaces the buffer with `text` (trimmed to `max_chars`) so post-expansion
    /// matching knows the caret is mid-phrase rather than at start-of-line.
    pub fn seed_from_str(&mut self, text: &str, now_ms: u64) {
        self.clear();
        self.buf.push_str(text);
        self.last_input_ms = Some(now_ms);
        self.trim_to_max_chars();
    }

    pub fn as_str(&self) -> &str {
        &self.buf
    }

    pub fn len(&self) -> usize {
        self.buf.chars().count()
    }

    pub fn is_empty(&self) -> bool {
        self.buf.is_empty()
    }

    fn trim_to_max_chars(&mut self) {
        let count = self.buf.chars().count();
        if count > self.max_chars {
            let drop_count = count - self.max_chars;
            if let Some((byte_idx, _)) = self.buf.char_indices().nth(drop_count) {
                self.buf.drain(..byte_idx);
            }
        }
    }
}

impl Default for VolatileKeystrokeBuffer {
    fn default() -> Self {
        Self::new(Self::DEFAULT_MAX_CHARS, Self::DEFAULT_IDLE_TIMEOUT_MS)
    }
}

impl Drop for VolatileKeystrokeBuffer {
    fn drop(&mut self) {
        self.buf.zeroize();
        self.last_input_ms = None;
    }
}

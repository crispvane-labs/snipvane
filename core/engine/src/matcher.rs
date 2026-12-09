use std::collections::HashMap;

use unicode_segmentation::UnicodeSegmentation;
use uuid::Uuid;

use crate::macro_eval::{evaluate_replacement, render, ExpandedOutput, MacroContext, Rendered};
use crate::model::{CaseMode, PlatformKind, Snippet, TriggerBoundary, UserPreferences};
use crate::ring_buffer::VolatileKeystrokeBuffer;
use crate::EngineError;

/// Expansion command returned to the native OS driver when a trigger matches.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExpansionAction {
    pub snippet_id: Uuid,
    pub trigger: String,
    /// Number of grapheme clusters to delete via backspace before inserting `insert_text`.
    pub delete_graphemes: usize,
    pub insert_text: String,
    /// Number of grapheme clusters to move the cursor left after insertion.
    pub cursor_back_graphemes: usize,
}

/// Undo command returned when the user presses Backspace immediately after an expansion.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UndoAction {
    pub delete_graphemes: usize,
    pub restore_text: String,
}

#[derive(Debug, Clone)]
struct UndoRecord {
    inserted_graphemes: usize,
    original_typed: String,
}

/// Deterministic cross-platform trigger matching state machine.
#[derive(Debug, Default)]
pub struct TriggerEngine {
    snippets: Vec<Snippet>,
    snippets_by_trigger: HashMap<String, String>,
    preferences: UserPreferences,
    buffer: VolatileKeystrokeBuffer,
    paused: bool,
    secure_field: bool,
    active_app: Option<String>,
    active_platform: PlatformKind,
    last_undo: Option<UndoRecord>,
}

impl TriggerEngine {
    pub fn new(preferences: UserPreferences) -> Self {
        Self {
            snippets: Vec::new(),
            snippets_by_trigger: HashMap::new(),
            preferences,
            buffer: VolatileKeystrokeBuffer::default(),
            paused: false,
            secure_field: false,
            active_app: None,
            active_platform: PlatformKind::Unknown,
            last_undo: None,
        }
    }

    /// Replaces the active snippet catalog (ignoring deleted or disabled entries for lookup).
    pub fn load_snippets(&mut self, snippets: Vec<Snippet>) {
        self.snippets_by_trigger.clear();
        for s in &snippets {
            if s.enabled && !s.deleted && !s.trigger.is_empty() {
                self.snippets_by_trigger
                    .insert(s.trigger.clone(), s.replacement.clone());
            }
        }
        self.snippets = snippets;
        // Prefer longest trigger first when multiple triggers share a suffix.
        self.snippets.sort_by(|a, b| {
            b.trigger
                .chars()
                .count()
                .cmp(&a.trigger.chars().count())
                .then_with(|| a.trigger.cmp(&b.trigger))
        });
    }

    pub fn set_preferences(&mut self, preferences: UserPreferences) {
        self.preferences = preferences;
    }

    pub fn set_paused(&mut self, paused: bool) {
        self.paused = paused;
        if paused {
            self.reset_context();
        }
    }

    /// Automatically disables matching and zeroes buffered keystrokes in password/secure fields.
    pub fn set_secure_field(&mut self, secure: bool) {
        self.secure_field = secure;
        if secure {
            self.reset_context();
        }
    }

    pub fn set_active_app(&mut self, app_id: Option<String>) {
        if self.active_app != app_id {
            self.active_app = app_id;
            self.reset_context();
        }
    }

    pub fn set_active_platform(&mut self, platform: PlatformKind) {
        if self.active_platform != platform {
            self.active_platform = platform;
            self.reset_context();
        }
    }

    /// Clears the volatile keystroke ring buffer and pending undo state (call on focus or mouse change).
    pub fn reset_context(&mut self) {
        self.buffer.clear();
        self.last_undo = None;
    }

    /// Evaluates a snippet directly by `trigger` for 1-click Snippet Pickers (Web Vault PWA,
    /// visionOS floating window, iPadOS quick picker, Cross-Browser popup, and Android XR panels),
    /// respecting `enabled`, `!deleted`, `platform_exclusions`, and `app_exclusions`.
    pub fn expand_by_trigger(
        &self,
        trigger: &str,
        macro_ctx: &MacroContext,
    ) -> Result<Option<ExpandedOutput>, EngineError> {
        if trigger.is_empty() || self.secure_field || self.is_global_app_excluded() {
            return Ok(None);
        }

        let available = || self.snippets.iter().filter(|s| self.is_available(s));
        let Some(snippet) = available().find(|s| s.trigger == trigger).or_else(|| {
            available().find(|s| {
                s.case_mode != CaseMode::Exact && s.trigger.to_lowercase() == trigger.to_lowercase()
            })
        }) else {
            return Ok(None);
        };

        let expanded =
            evaluate_replacement(&snippet.replacement, macro_ctx, &self.snippets_by_trigger)?;
        Ok(Some(expanded))
    }

    /// Processes one key. It can consist of several Unicode scalar values, as `👋🏽` does.
    pub fn process_key(
        &mut self,
        key: &str,
        now_ms: u64,
        macro_ctx: &MacroContext,
    ) -> Result<Option<ExpansionAction>, EngineError> {
        let mut scalars = key.chars();
        let Some(last) = scalars.next_back() else {
            return Ok(None);
        };
        for ch in scalars {
            self.buffer.push_char(ch, now_ms);
        }
        self.process_char(last, now_ms, macro_ctx)
    }

    /// Processes a single committed Unicode scalar character and returns an expansion action if triggered.
    pub fn process_char(
        &mut self,
        ch: char,
        now_ms: u64,
        macro_ctx: &MacroContext,
    ) -> Result<Option<ExpansionAction>, EngineError> {
        if self.paused || self.secure_field || self.is_global_app_excluded() {
            self.buffer.clear();
            self.last_undo = None;
            return Ok(None);
        }

        // Typing any subsequent character invalidates single-step undo of a prior expansion.
        self.last_undo = None;
        self.buffer.push_char(ch, now_ms);

        let is_delimiter = self.preferences.delimiter_chars.contains(ch);
        let buf = self.buffer.as_str().to_string();

        let Some((snippet, matched_raw, trailing_delim)) = self.find_match(&buf, ch, is_delimiter)
        else {
            return Ok(None);
        };

        let mut rendered = render(&snippet.replacement, macro_ctx, &self.snippets_by_trigger)?;
        apply_case_mode(&mut rendered, &matched_raw, snippet.case_mode);
        let mut original_typed = matched_raw;

        if let Some(delim) = trailing_delim {
            rendered.end_mut().push(delim);
            original_typed.push(delim);
        }

        let delete_graphemes = original_typed.graphemes(true).count();
        let expanded = ExpandedOutput::from(rendered);
        let inserted_graphemes = expanded.text.graphemes(true).count();

        // Seed buffer with text now preceding the caret so Delimiter does not treat an
        // empty buffer as start-of-line and falsely re-trigger mid-phrase.
        let drop_chars = original_typed.chars().count();
        let prefix_before_match: String = {
            let chars: Vec<char> = buf.chars().collect();
            if chars.len() >= drop_chars {
                chars[..chars.len() - drop_chars].iter().collect()
            } else {
                String::new()
            }
        };
        let inserted_before_cursor = {
            let graphemes: Vec<&str> = expanded.text.graphemes(true).collect();
            let keep = graphemes
                .len()
                .saturating_sub(expanded.cursor_back_graphemes);
            graphemes[..keep].concat()
        };
        let combined = format!("{prefix_before_match}{inserted_before_cursor}");

        let action = ExpansionAction {
            snippet_id: snippet.id,
            trigger: snippet.trigger.clone(),
            delete_graphemes,
            insert_text: expanded.text,
            cursor_back_graphemes: expanded.cursor_back_graphemes,
        };

        self.buffer.seed_from_str(&combined, now_ms);
        if self.preferences.undo_on_backspace && action.cursor_back_graphemes == 0 {
            self.last_undo = Some(UndoRecord {
                inserted_graphemes,
                original_typed,
            });
        }

        Ok(Some(action))
    }

    /// Handles Backspace. Returns `Some(UndoAction)` if pressed immediately after an expansion.
    pub fn process_backspace(&mut self) -> Option<UndoAction> {
        if self.paused || self.secure_field {
            self.reset_context();
            return None;
        }

        if let Some(undo) = self.last_undo.take() {
            self.buffer.clear();
            // Host OS already deleted 1 grapheme when the user pressed Backspace;
            // delete the remaining `inserted_graphemes - 1` graphemes and restore trigger.
            let delete_graphemes = undo.inserted_graphemes.saturating_sub(1);
            return Some(UndoAction {
                delete_graphemes,
                restore_text: undo.original_typed,
            });
        }

        self.buffer.backspace();
        None
    }

    /// Finds the snippet completed by the last character. The longest trigger wins. Between triggers of the same
    /// length, the one spelled exactly as typed beats one that only matches when case is ignored.
    fn find_match(
        &self,
        buf: &str,
        last_ch: char,
        is_delimiter: bool,
    ) -> Option<(&Snippet, String, Option<char>)> {
        let mut best: Option<(&Snippet, String, Option<char>)> = None;
        for snippet in &self.snippets {
            if let Some((found, ..)) = &best {
                if snippet.trigger.chars().count() < found.trigger.chars().count() {
                    break;
                }
            }
            if snippet.trigger.is_empty() || !self.is_available(snippet) {
                continue;
            }

            let (typed, trailing_delim) = match snippet.boundary {
                TriggerBoundary::WordBoundary if !is_delimiter => continue,
                TriggerBoundary::WordBoundary => {
                    (&buf[..buf.len() - last_ch.len_utf8()], Some(last_ch))
                }
                TriggerBoundary::Immediate | TriggerBoundary::Delimiter => (buf, None),
            };
            let Some((prefix, matched_raw)) =
                match_suffix(typed, &snippet.trigger, snippet.case_mode)
            else {
                continue;
            };
            match snippet.boundary {
                TriggerBoundary::Immediate => {}
                TriggerBoundary::Delimiter => {
                    // Strict whitespace/start only — punctuation must not arm Delimiter
                    // (keeps URLs like `https://jj` and `hello.jj` from expanding).
                    if !is_preceded_by_whitespace_or_start(prefix) {
                        continue;
                    }
                }
                TriggerBoundary::WordBoundary => {
                    if !is_preceded_by_boundary(prefix, &self.preferences.delimiter_chars) {
                        continue;
                    }
                }
            }

            if matched_raw == snippet.trigger {
                return Some((snippet, matched_raw, trailing_delim));
            }
            best.get_or_insert((snippet, matched_raw, trailing_delim));
        }
        best
    }

    fn is_available(&self, snippet: &Snippet) -> bool {
        snippet.enabled
            && !snippet.deleted
            && !self.is_snippet_platform_excluded(snippet)
            && !self.is_snippet_app_excluded(snippet)
    }

    fn is_global_app_excluded(&self) -> bool {
        let Some(active) = &self.active_app else {
            return false;
        };
        self.preferences
            .global_app_exclusions
            .iter()
            .any(|pattern| active.eq_ignore_ascii_case(pattern))
    }

    fn is_snippet_app_excluded(&self, snippet: &Snippet) -> bool {
        let Some(active) = &self.active_app else {
            return false;
        };
        snippet
            .app_exclusions
            .iter()
            .any(|pattern| active.eq_ignore_ascii_case(pattern))
    }

    fn is_snippet_platform_excluded(&self, snippet: &Snippet) -> bool {
        self.active_platform != PlatformKind::Unknown
            && snippet.platform_exclusions.contains(&self.active_platform)
    }
}

fn is_preceded_by_boundary(prefix: &str, delimiters: &str) -> bool {
    match prefix.chars().next_back() {
        None => true,
        Some(prev) => prev.is_whitespace() || delimiters.contains(prev),
    }
}

fn is_preceded_by_whitespace_or_start(prefix: &str) -> bool {
    match prefix.chars().next_back() {
        None => true,
        Some(prev) => prev.is_whitespace(),
    }
}

fn match_suffix<'a>(
    haystack: &'a str,
    trigger: &str,
    case_mode: CaseMode,
) -> Option<(&'a str, String)> {
    match case_mode {
        CaseMode::Exact => {
            if haystack.ends_with(trigger) {
                let split_at = haystack.len() - trigger.len();
                Some((&haystack[..split_at], trigger.to_string()))
            } else {
                None
            }
        }
        CaseMode::CaseInsensitive | CaseMode::PropagateCase => {
            let trig_chars: usize = trigger.chars().count();
            let hay_chars: usize = haystack.chars().count();
            if hay_chars < trig_chars {
                return None;
            }
            let start_char_idx = hay_chars - trig_chars;
            let split_at = haystack
                .char_indices()
                .nth(start_char_idx)
                .map(|(i, _)| i)
                .unwrap_or(0);
            let candidate = &haystack[split_at..];
            if candidate.to_lowercase() == trigger.to_lowercase() {
                Some((&haystack[..split_at], candidate.to_string()))
            } else {
                None
            }
        }
    }
}

/// Case changes can alter the length of the text (`ß` becomes `SS`), so each side of the caret is changed on its own.
fn apply_case_mode(rendered: &mut Rendered, typed_trigger: &str, mode: CaseMode) {
    if mode != CaseMode::PropagateCase {
        return;
    }

    let letters: Vec<char> = typed_trigger
        .chars()
        .filter(|c| c.is_alphabetic())
        .collect();
    if letters.len() > 1 && letters.iter().all(|c| c.is_uppercase()) {
        rendered.before_caret = rendered.before_caret.to_uppercase();
        rendered.after_caret = rendered
            .after_caret
            .as_ref()
            .map(|text| text.to_uppercase());
    } else if letters.first().is_some_and(|c| c.is_uppercase()) {
        let text = if rendered.before_caret.is_empty() {
            rendered.end_mut()
        } else {
            &mut rendered.before_caret
        };
        if let Some(first) = text.chars().next() {
            let capitalized: String = first.to_uppercase().collect();
            text.replace_range(..first.len_utf8(), &capitalized);
        }
    }
}

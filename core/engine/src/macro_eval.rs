use std::collections::HashMap;

use unicode_segmentation::UnicodeSegmentation;

use crate::EngineError;

/// Default maximum recursion depth when expanding nested `{{snippet:<trigger>}}` tokens.
pub const MAX_MACRO_DEPTH: usize = 5;

/// Limits for one expansion. Depth alone does not stop snippets that nest each other many times per level.
const MAX_NESTED_REFERENCES: usize = 1_000;
const MAX_EXPANDED_BYTES: usize = 4 * 1_024 * 1_024;

/// Cursor placement token stripped during expansion.
pub const CURSOR_TOKEN: &str = "$|";

/// Context supplied by the native host driver when evaluating snippet macros.
#[derive(Debug, Clone)]
pub struct MacroContext {
    pub date_str: String,
    pub time_str: String,
    pub clipboard_text: Option<String>,
    pub max_depth: usize,
}

impl Default for MacroContext {
    fn default() -> Self {
        Self {
            date_str: String::new(),
            time_str: String::new(),
            clipboard_text: None,
            max_depth: MAX_MACRO_DEPTH,
        }
    }
}

/// Final rendered replacement text and relative cursor adjustment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExpandedOutput {
    pub text: String,
    /// Number of grapheme clusters to move the caret left from the end of `text`.
    pub cursor_back_graphemes: usize,
}

/// Rendered replacement text, split where `$|` puts the caret.
#[derive(Debug, Default)]
pub(crate) struct Rendered {
    pub before_caret: String,
    /// `None` if the replacement has no `$|`, so the caret stays at the end.
    pub after_caret: Option<String>,
}

impl Rendered {
    pub fn end_mut(&mut self) -> &mut String {
        self.after_caret.as_mut().unwrap_or(&mut self.before_caret)
    }

    fn len(&self) -> usize {
        self.before_caret.len() + self.after_caret.as_ref().map_or(0, String::len)
    }
}

impl From<Rendered> for ExpandedOutput {
    fn from(rendered: Rendered) -> Self {
        let after_caret = rendered.after_caret.unwrap_or_default();
        Self {
            cursor_back_graphemes: after_caret.graphemes(true).count(),
            text: rendered.before_caret + &after_caret,
        }
    }
}

/// Evaluates macro placeholders and `$|` cursor placement with recursion protection.
pub fn evaluate_replacement(
    template: &str,
    ctx: &MacroContext,
    snippets_by_trigger: &HashMap<String, String>,
) -> Result<ExpandedOutput, EngineError> {
    Ok(render(template, ctx, snippets_by_trigger)?.into())
}

pub(crate) fn render(
    template: &str,
    ctx: &MacroContext,
    snippets_by_trigger: &HashMap<String, String>,
) -> Result<Rendered, EngineError> {
    let mut renderer = Renderer {
        ctx,
        snippets_by_trigger,
        max_depth: ctx.max_depth.min(MAX_MACRO_DEPTH),
        open_triggers: Vec::new(),
        nested_references: 0,
        output: Rendered::default(),
    };
    renderer.expand(template)?;
    Ok(renderer.output)
}

struct Renderer<'a> {
    ctx: &'a MacroContext,
    snippets_by_trigger: &'a HashMap<String, String>,
    max_depth: usize,
    open_triggers: Vec<&'a str>,
    nested_references: usize,
    output: Rendered,
}

impl<'a> Renderer<'a> {
    fn expand(&mut self, input: &str) -> Result<(), EngineError> {
        let mut rest = input;
        while let Some(start) = rest.find("{{") {
            self.push_template_text(&rest[..start])?;
            let from_tag = &rest[start..];
            let Some(end) = from_tag.find("}}") else {
                return self.push_template_text(from_tag);
            };
            let tag = &from_tag[..end + 2];

            match from_tag[2..end].trim() {
                "date" => self.push_text(&self.ctx.date_str)?,
                "time" => self.push_text(&self.ctx.time_str)?,
                "clipboard" => {
                    if let Some(clip) = &self.ctx.clipboard_text {
                        self.push_text(clip)?;
                    }
                }
                token => match token.strip_prefix("snippet:") {
                    Some(nested) => self.expand_nested(nested.trim(), tag)?,
                    None => self.push_template_text(tag)?,
                },
            }
            rest = &from_tag[end + 2..];
        }
        self.push_template_text(rest)
    }

    fn expand_nested(&mut self, trigger: &str, tag: &str) -> Result<(), EngineError> {
        if self.open_triggers.len() >= self.max_depth || self.open_triggers.contains(&trigger) {
            return Err(EngineError::MacroRecursionLimit {
                trigger: trigger.to_string(),
                max_depth: self.max_depth,
            });
        }
        self.nested_references += 1;
        if self.nested_references > MAX_NESTED_REFERENCES {
            return Err(EngineError::ExpansionTooLarge);
        }

        let snippets = self.snippets_by_trigger;
        let Some((trigger, template)) = snippets.get_key_value(trigger) else {
            return self.push_template_text(tag);
        };
        self.open_triggers.push(trigger);
        self.expand(template)?;
        self.open_triggers.pop();
        Ok(())
    }

    /// Adds text written in a snippet. The first `$|` places the caret, and any others are dropped.
    fn push_template_text(&mut self, text: &str) -> Result<(), EngineError> {
        for (index, part) in text.split(CURSOR_TOKEN).enumerate() {
            if index > 0 {
                self.output.after_caret.get_or_insert_default();
            }
            self.push_text(part)?;
        }
        Ok(())
    }

    /// Adds text as it is. In text from the clipboard, `$|` means nothing.
    fn push_text(&mut self, text: &str) -> Result<(), EngineError> {
        if self.output.len() + text.len() > MAX_EXPANDED_BYTES {
            return Err(EngineError::ExpansionTooLarge);
        }
        self.output.end_mut().push_str(text);
        Ok(())
    }
}

use std::collections::HashMap;

use unicode_segmentation::UnicodeSegmentation;

use crate::EngineError;

/// Default maximum recursion depth when expanding nested `{{snippet:<trigger>}}` tokens.
pub const MAX_MACRO_DEPTH: usize = 5;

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

/// Evaluates macro placeholders and `$|` cursor placement with recursion protection.
pub fn evaluate_replacement(
    template: &str,
    ctx: &MacroContext,
    snippets_by_trigger: &HashMap<String, String>,
) -> Result<ExpandedOutput, EngineError> {
    let max_depth = ctx.max_depth.min(MAX_MACRO_DEPTH.max(1));
    let mut visited = Vec::new();
    let rendered = expand_recursive(
        template,
        ctx,
        snippets_by_trigger,
        0,
        max_depth,
        &mut visited,
    )?;

    if let Some(cursor_byte_idx) = rendered.find(CURSOR_TOKEN) {
        let prefix = &rendered[..cursor_byte_idx];
        let after_token = &rendered[cursor_byte_idx + CURSOR_TOKEN.len()..];
        let cleaned_suffix = after_token.replace(CURSOR_TOKEN, "");
        let cursor_back_graphemes = cleaned_suffix.graphemes(true).count();
        let mut final_text = String::with_capacity(prefix.len() + cleaned_suffix.len());
        final_text.push_str(prefix);
        final_text.push_str(&cleaned_suffix);
        Ok(ExpandedOutput {
            text: final_text,
            cursor_back_graphemes,
        })
    } else {
        Ok(ExpandedOutput {
            text: rendered,
            cursor_back_graphemes: 0,
        })
    }
}

fn expand_recursive(
    input: &str,
    ctx: &MacroContext,
    snippets_by_trigger: &HashMap<String, String>,
    depth: usize,
    max_depth: usize,
    stack: &mut Vec<String>,
) -> Result<String, EngineError> {
    let mut out = String::with_capacity(input.len());
    let mut cursor = 0;

    while let Some(rel_start) = input[cursor..].find("{{") {
        let start = cursor + rel_start;
        out.push_str(&input[cursor..start]);

        let tag_search_start = start + 2;
        let Some(rel_end) = input[tag_search_start..].find("}}") else {
            out.push_str(&input[start..]);
            return Ok(out);
        };

        let end = tag_search_start + rel_end;
        let token = input[tag_search_start..end].trim();

        match token {
            "date" => out.push_str(&ctx.date_str),
            "time" => out.push_str(&ctx.time_str),
            "clipboard" => {
                if let Some(clip) = &ctx.clipboard_text {
                    out.push_str(clip);
                }
            }
            _ if token.starts_with("snippet:") => {
                let nested_trigger = token["snippet:".len()..].trim();
                if depth >= max_depth || stack.iter().any(|item| item == nested_trigger) {
                    return Err(EngineError::MacroRecursionLimit {
                        trigger: nested_trigger.to_string(),
                        max_depth,
                    });
                }

                if let Some(nested_template) = snippets_by_trigger.get(nested_trigger) {
                    stack.push(nested_trigger.to_string());
                    let nested = expand_recursive(
                        nested_template,
                        ctx,
                        snippets_by_trigger,
                        depth + 1,
                        max_depth,
                        stack,
                    )?;
                    stack.pop();
                    out.push_str(&nested);
                } else {
                    out.push_str(&input[start..end + 2]);
                }
            }
            _ => out.push_str(&input[start..end + 2]),
        }

        cursor = end + 2;
    }

    out.push_str(&input[cursor..]);
    Ok(out)
}

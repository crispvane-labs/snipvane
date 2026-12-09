//! Types into a simulated text field through the engine and checks what ends up in it.

use text_expander_engine::{
    CaseMode, ExpansionAction, HlcTimestamp, MacroContext, Snippet, TriggerBoundary, TriggerEngine,
    UserPreferences,
};
use unicode_segmentation::UnicodeSegmentation;

/// A text field in which Backspace removes one grapheme cluster, as the engine's counts assume.
#[derive(Default)]
struct TextField {
    before: String,
    after: String,
}

impl TextField {
    fn type_text(&mut self, text: &str) {
        self.before.push_str(text);
    }

    fn delete_backward(&mut self, count: usize) -> String {
        let start = self
            .before
            .grapheme_indices(true)
            .rev()
            .take(count)
            .last()
            .map_or(self.before.len(), |(index, _)| index);
        self.before.split_off(start)
    }

    fn move_left(&mut self, count: usize) {
        let moved = self.delete_backward(count);
        self.after.insert_str(0, &moved);
    }

    /// Returns the text the expansion replaced.
    fn apply(&mut self, action: &ExpansionAction) -> String {
        let deleted = self.delete_backward(action.delete_graphemes);
        self.type_text(&action.insert_text);
        self.move_left(action.cursor_back_graphemes);
        deleted
    }

    /// The text with the caret as `‸`.
    fn rendered(&self) -> String {
        format!("{}‸{}", self.before, self.after)
    }
}

struct Typist {
    engine: TriggerEngine,
    field: TextField,
    context: MacroContext,
    expansions: usize,
}

impl Typist {
    fn new(snippets: Vec<Snippet>) -> Self {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        engine.load_snippets(snippets);
        Self {
            engine,
            field: TextField::default(),
            context: MacroContext::default(),
            expansions: 0,
        }
    }

    /// Types `text`, where `⌫` is the Backspace key, and returns the field's content.
    fn type_keys(&mut self, text: &str) -> String {
        for ch in text.chars() {
            if ch == '⌫' {
                self.field.delete_backward(1);
                if let Some(undo) = self.engine.process_backspace() {
                    self.field.delete_backward(undo.delete_graphemes);
                    self.field.type_text(&undo.restore_text);
                }
                continue;
            }
            self.field.type_text(&ch.to_string());
            if let Some(action) = self.engine.process_char(ch, 1, &self.context).unwrap() {
                let deleted = self.field.apply(&action);
                assert!(
                    deleted
                        .to_lowercase()
                        .starts_with(&action.trigger.to_lowercase()),
                    "expanding {:?} deleted {deleted:?}",
                    action.trigger
                );
                self.expansions += 1;
            }
        }
        self.field.rendered()
    }
}

fn snippet(
    trigger: &str,
    replacement: &str,
    boundary: TriggerBoundary,
    case_mode: CaseMode,
) -> Snippet {
    let mut snippet = Snippet::new(trigger, replacement, HlcTimestamp::new(1, 0, "dev-a"));
    snippet.boundary = boundary;
    snippet.case_mode = case_mode;
    snippet
}

use CaseMode::{CaseInsensitive, Exact, PropagateCase};
use TriggerBoundary::{Delimiter, Immediate, WordBoundary};

#[test]
fn the_caret_is_right_when_a_delimiter_completed_the_trigger() {
    let typed = |replacement: &str| {
        Typist::new(vec![snippet(";n", replacement, WordBoundary, Exact)]).type_keys(";n ")
    };
    assert_eq!(typed("Item: $| tail"), "Item: ‸ tail ");
    assert_eq!(typed("Dear $|"), "Dear ‸ ");
    assert_eq!(typed("$|end"), "‸end ");
}

#[test]
fn the_caret_is_right_when_changing_case_changes_the_length() {
    let mut typist = Typist::new(vec![snippet(
        ";st",
        "straße $|groß",
        Immediate,
        PropagateCase,
    )]);
    assert_eq!(typist.type_keys(";ST"), "STRASSE ‸GROSS");

    let mut typist = Typist::new(vec![snippet(";sz", "$|ßa", Immediate, PropagateCase)]);
    assert_eq!(typist.type_keys(";Sz"), "‸SSa");
}

#[test]
fn a_caret_marker_in_the_clipboard_is_ordinary_text() {
    let mut typist = Typist::new(vec![
        snippet(";q", "> {{clipboard}}", Immediate, Exact),
        snippet(";r", "{{clipboard}} $|end", Immediate, Exact),
    ]);
    typist.context.clipboard_text = Some("cost: $|5".to_string());
    assert_eq!(typist.type_keys(";q"), "> cost: $|5‸");
    typist.field = TextField::default();
    assert_eq!(typist.type_keys(";r"), "cost: $|5 ‸end");
}

#[test]
fn only_the_first_caret_marker_counts_even_across_nested_snippets() {
    let mut typist = Typist::new(vec![
        snippet(";in", "[$|]", Immediate, Exact),
        snippet(";out", "a{{snippet:;in}}b$|c", Immediate, Exact),
    ]);
    assert_eq!(typist.type_keys(";out"), "a[‸]bc");
}

#[test]
fn snippets_that_multiply_each_other_are_refused() {
    // Four levels with 12 references each would insert the innermost text 20,736 times.
    let mut snippets = vec![snippet(";x0", "0123456789", Immediate, Exact)];
    for level in 1..=4 {
        let replacement = format!("{{{{snippet:;x{}}}}}", level - 1).repeat(12);
        snippets.push(snippet(
            &format!(";x{level}"),
            &replacement,
            Immediate,
            Exact,
        ));
    }
    let mut engine = TriggerEngine::new(UserPreferences::default());
    engine.load_snippets(snippets);
    let context = MacroContext::default();
    assert!(engine.expand_by_trigger(";x4", &context).is_err());
    assert_eq!(
        engine
            .expand_by_trigger(";x1", &context)
            .unwrap()
            .unwrap()
            .text
            .len(),
        120
    );
}

#[test]
fn a_huge_clipboard_is_refused_when_it_is_repeated() {
    let mut engine = TriggerEngine::new(UserPreferences::default());
    engine.load_snippets(vec![
        snippet(";once", "{{clipboard}}", Immediate, Exact),
        snippet(";many", &"{{clipboard}}".repeat(900), Immediate, Exact),
    ]);
    let context = MacroContext {
        clipboard_text: Some("x".repeat(100_000)),
        ..MacroContext::default()
    };
    assert!(engine.expand_by_trigger(";once", &context).is_ok());
    assert!(engine.expand_by_trigger(";many", &context).is_err());
}

#[test]
fn the_trigger_spelled_exactly_as_typed_wins() {
    let snippets = || {
        vec![
            snippet(";HI", "ignores case", Immediate, CaseInsensitive),
            snippet(";hi", "exact", Immediate, Exact),
        ]
    };
    assert_eq!(Typist::new(snippets()).type_keys(";hi"), "exact‸");
    assert_eq!(Typist::new(snippets()).type_keys(";HI"), "ignores case‸");
    assert_eq!(Typist::new(snippets()).type_keys(";Hi"), "ignores case‸");

    let mut engine = TriggerEngine::new(UserPreferences::default());
    engine.load_snippets(snippets());
    let picked = engine
        .expand_by_trigger(";hi", &MacroContext::default())
        .unwrap()
        .unwrap();
    assert_eq!(picked.text, "exact");
}

#[test]
fn backspace_removes_a_whole_character_from_the_buffer() {
    let mut typist = Typist::new(vec![snippet("ab", "AB", Immediate, Exact)]);
    for character in ["👍🏽", "e\u{301}", "👨‍👩‍👧"] {
        typist.field = TextField::default();
        typist.engine.reset_context();
        assert_eq!(typist.type_keys(&format!("a{character}⌫b")), "AB‸");
    }
}

/// A small generator, so that a failure can be repeated.
struct Random(u64);

impl Random {
    fn below(&mut self, limit: usize) -> usize {
        self.0 = self
            .0
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        ((self.0 >> 33) as usize) % limit
    }
}

#[test]
fn bursts_of_random_typing_only_ever_replace_the_trigger() {
    let snippets = || {
        vec![
            snippet(";a", "Alpha", Immediate, Exact),
            snippet(";ab", "Beta $| b", WordBoundary, CaseInsensitive),
            snippet(";abc", "straße$|", Delimiter, PropagateCase),
            snippet("b", "👨‍👩‍👧", WordBoundary, Exact),
            snippet("é", "e\u{301}$|\u{301}", Immediate, Exact),
            snippet("👋🏽", "hello", Immediate, Exact),
            snippet("你好", "您好$|！", Immediate, Exact),
        ]
    };
    let keys = [
        ';', 'a', 'b', 'c', 'A', 'B', 'C', ' ', '.', '\n', 'é', '👋', '🏽', '你', '好', 'x', '⌫',
    ];
    let mut expansions = 0;
    for seed in 0..200 {
        let mut random = Random(seed);
        let mut typist = Typist::new(snippets());
        for _ in 0..300 {
            let key = keys[random.below(keys.len())];
            typist.type_keys(&key.to_string());
        }
        expansions += typist.expansions;
    }
    assert!(
        expansions > 4_000,
        "only {expansions} expansions were tested"
    );
}

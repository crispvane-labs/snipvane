pub mod macro_eval;
pub mod matcher;
pub mod model;
pub mod ring_buffer;

pub use macro_eval::{
    evaluate_replacement, ExpandedOutput, MacroContext, CURSOR_TOKEN, MAX_MACRO_DEPTH,
};
pub use matcher::{ExpansionAction, TriggerEngine, UndoAction};
pub use model::{
    AccountSyncMeta, CaseMode, ConflictRecord, HlcTimestamp, PlatformKind, Snippet,
    TriggerBoundary, UserPreferences,
};
pub use ring_buffer::VolatileKeystrokeBuffer;

use thiserror::Error;

/// Errors returned by the trigger matching and macro evaluation engine.
#[derive(Debug, Error)]
pub enum EngineError {
    #[error("macro nesting exceeded maximum depth ({max_depth}) for trigger `{trigger}`")]
    MacroRecursionLimit { trigger: String, max_depth: usize },
    #[error("the replacement would insert too much text")]
    ExpansionTooLarge,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_hlc(wall_ms: u64, dev: &str) -> HlcTimestamp {
        HlcTimestamp::new(wall_ms, 0, dev)
    }

    #[test]
    fn word_boundary_trigger_expands_with_delimiter_and_undo() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let snippet = Snippet::new(";btw", "by the way", test_hlc(100, "dev-a"));
        engine.load_snippets(vec![snippet]);

        let ctx = MacroContext::default();
        for (i, ch) in ";btw".chars().enumerate() {
            let res = engine.process_char(ch, i as u64 * 10, &ctx).unwrap();
            assert!(res.is_none());
        }

        let action = engine
            .process_char(' ', 50, &ctx)
            .unwrap()
            .expect("expected expansion on trailing space");
        assert_eq!(action.delete_graphemes, 5);
        assert_eq!(action.insert_text, "by the way ");

        let undo = engine
            .process_backspace()
            .expect("expected undo action immediately after expansion");
        assert_eq!(undo.delete_graphemes, "by the way ".chars().count() - 1);
        assert_eq!(undo.restore_text, ";btw ");
    }

    #[test]
    fn immediate_trigger_and_cursor_token() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut snippet = Snippet::new(":tag", "<p>$|<p>", test_hlc(100, "dev-a"));
        snippet.boundary = TriggerBoundary::Immediate;
        engine.load_snippets(vec![snippet]);

        let ctx = MacroContext::default();
        for ch in [':', 't', 'a'] {
            assert!(engine.process_char(ch, 10, &ctx).unwrap().is_none());
        }
        let action = engine.process_char('g', 10, &ctx).unwrap().unwrap();
        assert_eq!(action.delete_graphemes, 4);
        assert_eq!(action.insert_text, "<p><p>");
        assert_eq!(action.cursor_back_graphemes, 3);
    }

    #[test]
    fn secure_field_blocks_expansion_and_clears_buffer() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut snippet = Snippet::new(";pw", "not-allowed", test_hlc(100, "dev-a"));
        snippet.boundary = TriggerBoundary::Immediate;
        engine.load_snippets(vec![snippet]);

        let ctx = MacroContext::default();
        engine.process_char(';', 1, &ctx).unwrap();
        engine.set_secure_field(true);
        assert!(engine.process_char('p', 2, &ctx).unwrap().is_none());
        assert!(engine.process_char('w', 3, &ctx).unwrap().is_none());
        engine.set_secure_field(false);
        assert!(engine.process_char('w', 4, &ctx).unwrap().is_none());
    }

    #[test]
    fn propagate_case_adapts_title_and_upper() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut snippet = Snippet::new(";ty", "thank you", test_hlc(100, "dev-a"));
        snippet.boundary = TriggerBoundary::Immediate;
        snippet.case_mode = CaseMode::PropagateCase;
        engine.load_snippets(vec![snippet]);

        let ctx = MacroContext::default();
        engine.process_char(';', 1, &ctx).unwrap();
        engine.process_char('T', 2, &ctx).unwrap();
        let title = engine.process_char('y', 3, &ctx).unwrap().unwrap();
        assert_eq!(title.insert_text, "Thank you");

        engine.process_char(';', 4, &ctx).unwrap();
        engine.process_char('T', 5, &ctx).unwrap();
        let upper = engine.process_char('Y', 6, &ctx).unwrap().unwrap();
        assert_eq!(upper.insert_text, "THANK YOU");
    }

    #[test]
    fn nested_macro_cycle_returns_error() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut a = Snippet::new(";a", "{{snippet:;b}}", test_hlc(1, "dev-a"));
        a.boundary = TriggerBoundary::Immediate;
        let mut b = Snippet::new(";b", "{{snippet:;a}}", test_hlc(1, "dev-a"));
        b.boundary = TriggerBoundary::Immediate;
        engine.load_snippets(vec![a, b]);

        let ctx = MacroContext::default();
        engine.process_char(';', 1, &ctx).unwrap();
        let err = engine.process_char('a', 2, &ctx).unwrap_err();
        assert!(matches!(err, EngineError::MacroRecursionLimit { .. }));
    }

    #[test]
    fn grapheme_clusters_counted_accurately() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut s = Snippet::new("👋🏽", "hello", test_hlc(1, "dev-a"));
        s.boundary = TriggerBoundary::Immediate;
        engine.load_snippets(vec![s]);

        let ctx = MacroContext::default();
        engine.process_char('👋', 1, &ctx).unwrap();
        let action = engine.process_char('🏽', 2, &ctx).unwrap().unwrap();
        assert_eq!(action.delete_graphemes, 1);
    }

    #[test]
    fn platform_exclusions_respect_chromeos_googlebook_and_harmonyos() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut s = Snippet::new(";os", "matched", test_hlc(10, "dev-cb"));
        s.boundary = TriggerBoundary::Immediate;
        s.platform_exclusions = vec![PlatformKind::ChromeOs, PlatformKind::HarmonyOs];
        engine.load_snippets(vec![s]);

        let ctx = MacroContext::default();

        engine.set_active_platform(PlatformKind::ChromeOs);
        for ch in [';', 'o', 's'] {
            assert!(engine.process_char(ch, 1, &ctx).unwrap().is_none());
        }

        engine.set_active_platform(PlatformKind::HarmonyOs);
        for ch in [';', 'o', 's'] {
            assert!(engine.process_char(ch, 2, &ctx).unwrap().is_none());
        }

        engine.set_active_platform(PlatformKind::GoogleBook);
        engine.process_char(';', 3, &ctx).unwrap();
        engine.process_char('o', 4, &ctx).unwrap();
        let expanded = engine.process_char('s', 5, &ctx).unwrap().unwrap();
        assert_eq!(expanded.insert_text, "matched");

        let meta = AccountSyncMeta::new_for_platform("ohos-1", "MatePad", PlatformKind::HarmonyOs);
        assert_eq!(meta.platform, PlatformKind::HarmonyOs);
        assert_eq!(
            PlatformKind::from_str_lossy("AluminiumOS"),
            PlatformKind::GoogleBook
        );
    }

    #[test]
    fn delimiter_requires_whitespace_or_start_and_seeds_buffer_after_expand() {
        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut snippet = Snippet::new("jj", "Alex Citizen", test_hlc(100, "dev-a"));
        snippet.boundary = TriggerBoundary::Delimiter;
        engine.load_snippets(vec![snippet]);

        let ctx = MacroContext::default();

        // Start-of-buffer and whitespace-preceded triggers expand.
        engine.process_char('j', 1, &ctx).unwrap();
        let hit = engine.process_char('j', 2, &ctx).unwrap().unwrap();
        assert_eq!(hit.insert_text, "Alex Citizen");

        // After expansion, typing the trigger again without a space must not re-fire.
        engine.process_char('j', 3, &ctx).unwrap();
        assert!(engine.process_char('j', 4, &ctx).unwrap().is_none());

        engine.reset_context();
        for (i, ch) in "Hi jj".chars().enumerate() {
            let res = engine.process_char(ch, 10 + i as u64, &ctx).unwrap();
            if i + 1 == 5 {
                assert_eq!(res.unwrap().insert_text, "Alex Citizen");
            } else {
                assert!(res.is_none());
            }
        }

        // Punctuation is not a Delimiter leading boundary (URLs / dotted phrases).
        engine.reset_context();
        for (i, ch) in "hello.jj".chars().enumerate() {
            assert!(
                engine
                    .process_char(ch, 100 + i as u64, &ctx)
                    .unwrap()
                    .is_none(),
                "unexpected expansion at index {i}"
            );
        }
        engine.reset_context();
        for (i, ch) in "https://jj".chars().enumerate() {
            assert!(
                engine
                    .process_char(ch, 200 + i as u64, &ctx)
                    .unwrap()
                    .is_none(),
                "unexpected expansion at index {i}"
            );
        }
    }

    #[test]
    fn extended_platform_aliases_and_expand_by_trigger() {
        assert_eq!(
            PlatformKind::from_str_lossy("visionos"),
            PlatformKind::VisionOs
        );
        assert_eq!(
            PlatformKind::from_str_lossy("android_xr"),
            PlatformKind::AndroidXr
        );
        assert_eq!(
            PlatformKind::from_str_lossy("firefox"),
            PlatformKind::WebExtension
        );
        assert_eq!(PlatformKind::from_str_lossy("pwa"), PlatformKind::WebPwa);
        assert_eq!(PlatformKind::from_str_lossy("FreeBSD"), PlatformKind::Bsd);
        assert_eq!(PlatformKind::from_str_lossy("SteamOS"), PlatformKind::Linux);
        assert_eq!(
            PlatformKind::from_str_lossy("GrapheneOS"),
            PlatformKind::Android
        );
        assert_eq!(
            PlatformKind::from_str_lossy("FireOS"),
            PlatformKind::Android
        );
        assert_eq!(PlatformKind::from_str_lossy("DeX"), PlatformKind::Android);

        let mut engine = TriggerEngine::new(UserPreferences::default());
        let mut s = Snippet::new(";pick", "Hello $|{{date}}", test_hlc(10, "vision-1"));
        s.platform_exclusions = vec![PlatformKind::Bsd];
        s.app_exclusions = vec!["secret-notes".to_string()];
        engine.load_snippets(vec![s]);

        let ctx = MacroContext {
            date_str: "2026-12-04".to_string(),
            ..MacroContext::default()
        };

        engine.set_active_platform(PlatformKind::VisionOs);
        let picked = engine
            .expand_by_trigger(";PICK", &ctx)
            .unwrap()
            .expect("expected direct expansion for visionOS picker");
        assert_eq!(picked.text, "Hello 2026-12-04");
        assert_eq!(picked.cursor_back_graphemes, 10);

        engine.set_active_app(Some("secret-notes".to_string()));
        assert!(engine.expand_by_trigger(";pick", &ctx).unwrap().is_none());

        engine.set_active_app(None);
        engine.set_active_platform(PlatformKind::Bsd);
        assert!(engine.expand_by_trigger(";pick", &ctx).unwrap().is_none());
    }
}

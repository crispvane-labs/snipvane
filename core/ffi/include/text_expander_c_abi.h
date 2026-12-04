#ifndef TEXT_EXPANDER_C_ABI_H
#define TEXT_EXPANDER_C_ABI_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct TextExpanderCore TextExpanderCore;

typedef enum TxpPlatformId {
    TXP_PLATFORM_UNKNOWN = 0,
    TXP_PLATFORM_ANDROID = 1,
    TXP_PLATFORM_IPADOS = 2,
    TXP_PLATFORM_MACOS = 3,
    TXP_PLATFORM_IOS = 4,
    TXP_PLATFORM_WINDOWS = 5,
    TXP_PLATFORM_LINUX = 6,
    TXP_PLATFORM_CHROMEOS = 7,
    TXP_PLATFORM_GOOGLEBOOK = 8,
    TXP_PLATFORM_HARMONYOS = 9,
    TXP_PLATFORM_VISIONOS = 10,
    TXP_PLATFORM_ANDROIDXR = 11,
    TXP_PLATFORM_WEB_EXTENSION = 12,
    TXP_PLATFORM_WEB_PWA = 13,
    TXP_PLATFORM_BSD = 14
} TxpPlatformId;

TextExpanderCore *txp_core_open_vault(const char *db_path, const char *device_id);
TextExpanderCore *txp_core_open_in_memory(const char *device_id);
void txp_core_free(TextExpanderCore *ptr);

int32_t txp_core_set_paused(TextExpanderCore *ptr, bool paused);
int32_t txp_core_set_secure_field(TextExpanderCore *ptr, bool secure);
int32_t txp_core_set_active_app(TextExpanderCore *ptr, const char *app_id_utf8);
int32_t txp_core_set_active_platform(TextExpanderCore *ptr, uint32_t platform_id);
int32_t txp_core_reset_context(TextExpanderCore *ptr);

char *txp_core_upsert_snippet_json(
    TextExpanderCore *ptr,
    const char *snippet_json_utf8,
    uint64_t now_ms
);
int32_t txp_core_delete_snippet(
    TextExpanderCore *ptr,
    const char *snippet_id_utf8,
    uint64_t now_ms
);
char *txp_core_list_snippets_json(TextExpanderCore *ptr, bool include_deleted);

char *txp_core_process_char_json(
    TextExpanderCore *ptr,
    const char *ch_utf8,
    uint64_t now_ms,
    const char *date_utf8,
    const char *time_utf8,
    const char *clipboard_utf8
);

char *txp_core_process_backspace_json(TextExpanderCore *ptr);

char *txp_core_expand_by_trigger_json(
    TextExpanderCore *ptr,
    const char *trigger_utf8,
    const char *date_utf8,
    const char *time_utf8,
    const char *clipboard_utf8
);

void txp_string_free(char *s);

#ifdef __cplusplus
}
#endif

#endif /* TEXT_EXPANDER_C_ABI_H */

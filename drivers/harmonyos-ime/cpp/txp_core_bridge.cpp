#include "txp_core_bridge.hpp"

namespace txp {

namespace {

std::optional<std::string> take_rust_string(char *raw) {
    if (raw == nullptr) {
        return std::nullopt;
    }
    std::string out(raw);
    txp_string_free(raw);
    return out;
}

} // namespace

void CoreDeleter::operator()(TextExpanderCore *ptr) const noexcept {
    if (ptr != nullptr) {
        txp_core_free(ptr);
    }
}

TxpCoreBridge::TxpCoreBridge(TextExpanderCore *raw) : core_(raw) {}

std::optional<TxpCoreBridge> TxpCoreBridge::OpenVault(const std::string &db_path,
                                                      const std::string &device_id) {
    TextExpanderCore *raw = txp_core_open_vault(db_path.c_str(), device_id.c_str());
    if (raw == nullptr) {
        return std::nullopt;
    }
    return TxpCoreBridge(raw);
}

std::optional<TxpCoreBridge> TxpCoreBridge::OpenInMemory(const std::string &device_id) {
    TextExpanderCore *raw = txp_core_open_in_memory(device_id.c_str());
    if (raw == nullptr) {
        return std::nullopt;
    }
    return TxpCoreBridge(raw);
}

bool TxpCoreBridge::SetPlatform(TxpPlatformId platform_id) {
    return txp_core_set_active_platform(core_.get(), static_cast<uint32_t>(platform_id)) == 0;
}

bool TxpCoreBridge::SetPaused(bool paused) {
    return txp_core_set_paused(core_.get(), paused) == 0;
}

bool TxpCoreBridge::SetSecureField(bool secure) {
    return txp_core_set_secure_field(core_.get(), secure) == 0;
}

bool TxpCoreBridge::SetActiveApp(const std::optional<std::string> &app_id) {
    const char *c_app = app_id.has_value() ? app_id->c_str() : nullptr;
    return txp_core_set_active_app(core_.get(), c_app) == 0;
}

bool TxpCoreBridge::ResetContext() {
    return txp_core_reset_context(core_.get()) == 0;
}

std::optional<std::string> TxpCoreBridge::UpsertSnippetJson(const std::string &snippet_json,
                                                            uint64_t now_ms) {
    return take_rust_string(txp_core_upsert_snippet_json(core_.get(), snippet_json.c_str(), now_ms));
}

int32_t TxpCoreBridge::DeleteSnippet(const std::string &snippet_id, uint64_t now_ms) {
    return txp_core_delete_snippet(core_.get(), snippet_id.c_str(), now_ms);
}

std::optional<std::string> TxpCoreBridge::ListSnippetsJson(bool include_deleted) {
    return take_rust_string(txp_core_list_snippets_json(core_.get(), include_deleted));
}

std::optional<std::string> TxpCoreBridge::ProcessCharJson(
    const std::string &ch_utf8,
    uint64_t now_ms,
    const std::string &date_utf8,
    const std::string &time_utf8,
    const std::optional<std::string> &clipboard_utf8) {
    const char *c_clip = clipboard_utf8.has_value() ? clipboard_utf8->c_str() : nullptr;
    return take_rust_string(txp_core_process_char_json(
        core_.get(),
        ch_utf8.c_str(),
        now_ms,
        date_utf8.c_str(),
        time_utf8.c_str(),
        c_clip));
}

std::optional<std::string> TxpCoreBridge::ProcessBackspaceJson() {
    return take_rust_string(txp_core_process_backspace_json(core_.get()));
}

std::optional<std::string> TxpCoreBridge::ExpandByTriggerJson(
    const std::string &trigger_utf8,
    const std::string &date_utf8,
    const std::string &time_utf8,
    const std::optional<std::string> &clipboard_utf8) {
    const char *c_clip = clipboard_utf8.has_value() ? clipboard_utf8->c_str() : nullptr;
    return take_rust_string(txp_core_expand_by_trigger_json(
        core_.get(),
        trigger_utf8.c_str(),
        date_utf8.c_str(),
        time_utf8.c_str(),
        c_clip));
}

} // namespace txp

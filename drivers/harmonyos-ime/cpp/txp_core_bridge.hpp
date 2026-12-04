#ifndef TXP_CORE_BRIDGE_HPP
#define TXP_CORE_BRIDGE_HPP

#include <cstdint>
#include <memory>
#include <optional>
#include <string>

#include "text_expander_c_abi.h"

namespace txp {

struct CoreDeleter {
    void operator()(TextExpanderCore *ptr) const noexcept;
};

/// C++17 RAII wrapper over the Rust `core/ffi` C ABI used by HarmonyOS NAPI bindings
/// and native desktop tests without AOSP/GMS dependencies.
class TxpCoreBridge {
  public:
    static std::optional<TxpCoreBridge> OpenVault(const std::string &db_path,
                                                  const std::string &device_id);
    static std::optional<TxpCoreBridge> OpenInMemory(const std::string &device_id);

    bool SetPlatform(TxpPlatformId platform_id);
    bool SetPaused(bool paused);
    bool SetSecureField(bool secure);
    bool SetActiveApp(const std::optional<std::string> &app_id);
    bool ResetContext();

    std::optional<std::string> UpsertSnippetJson(const std::string &snippet_json,
                                                 uint64_t now_ms);
    int32_t DeleteSnippet(const std::string &snippet_id, uint64_t now_ms);
    std::optional<std::string> ListSnippetsJson(bool include_deleted);

    std::optional<std::string> ProcessCharJson(const std::string &ch_utf8,
                                               uint64_t now_ms,
                                               const std::string &date_utf8,
                                               const std::string &time_utf8,
                                               const std::optional<std::string> &clipboard_utf8);
    std::optional<std::string> ProcessBackspaceJson();
    std::optional<std::string> ExpandByTriggerJson(const std::string &trigger_utf8,
                                                   const std::string &date_utf8,
                                                   const std::string &time_utf8,
                                                   const std::optional<std::string> &clipboard_utf8);

  private:
    explicit TxpCoreBridge(TextExpanderCore *raw);
    std::unique_ptr<TextExpanderCore, CoreDeleter> core_;
};

} // namespace txp

#endif /* TXP_CORE_BRIDGE_HPP */

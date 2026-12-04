#include <cstdlib>
#include <iostream>
#include <optional>
#include <string>

#include "txp_core_bridge.hpp"

#define TXP_CHECK(cond)                                                                           \
    do {                                                                                          \
        if (!(cond)) {                                                                            \
            std::cerr << "CHECK FAILED at " << __FILE__ << ":" << __LINE__ << ": " #cond << "\n"; \
            return 1;                                                                             \
        }                                                                                         \
    } while (0)

int main() {
    auto maybe_bridge = txp::TxpCoreBridge::OpenInMemory("ohos-cpp-host");
    TXP_CHECK(maybe_bridge.has_value());
    txp::TxpCoreBridge bridge = std::move(*maybe_bridge);

    TXP_CHECK(bridge.SetPlatform(TXP_PLATFORM_HARMONYOS));

    auto snippet_id = bridge.UpsertSnippetJson(
        R"({"trigger":";hi","replacement":"hello {{clipboard}}","boundary":"WordBoundary","case_mode":"PropagateCase","app_exclusions":["com.huawei.passwordvault"]})",
        100);
    TXP_CHECK(snippet_id.has_value() && !snippet_id->empty());

    auto excluded_id = bridge.UpsertSnippetJson(
        R"({"trigger":";noohos","replacement":"hidden","boundary":"Immediate","platform_exclusions":["HarmonyOs"]})",
        101);
    TXP_CHECK(excluded_id.has_value());

    // Verify HarmonyOS platform exclusion blocks `;noohos`.
    TXP_CHECK(!bridge.ExpandByTriggerJson(";noohos", "2026-12-04", "13:30", std::nullopt).has_value());

    // Verify blocked password-vault bundle suppresses expansion.
    TXP_CHECK(bridge.SetActiveApp("com.huawei.passwordvault"));
    TXP_CHECK(!bridge.ExpandByTriggerJson(";hi", "2026-12-04", "13:30", std::string("MatePad")).has_value());
    TXP_CHECK(bridge.SetActiveApp("com.example.notes"));

    // Verify secure password field suppresses char-by-char matching.
    TXP_CHECK(bridge.SetSecureField(true));
    TXP_CHECK(!bridge.ProcessCharJson(";", 200, "2026-12-04", "13:30", std::nullopt).has_value());
    TXP_CHECK(bridge.SetSecureField(false));

    // Type `;Hi ` to verify WordBoundary + PropagateCase + clipboard macro over live Rust dylib.
    TXP_CHECK(!bridge.ProcessCharJson(";", 300, "2026-12-04", "13:30", std::string("MatePad")).has_value());
    TXP_CHECK(!bridge.ProcessCharJson("H", 301, "2026-12-04", "13:30", std::string("MatePad")).has_value());
    TXP_CHECK(!bridge.ProcessCharJson("i", 302, "2026-12-04", "13:30", std::string("MatePad")).has_value());
    auto hit = bridge.ProcessCharJson(" ", 303, "2026-12-04", "13:30", std::string("MatePad"));
    TXP_CHECK(hit.has_value());
    TXP_CHECK(hit->find("Hello MatePad ") != std::string::npos);

    // Backspace immediately after expansion triggers undo restoration.
    auto undo = bridge.ProcessBackspaceJson();
    TXP_CHECK(undo.has_value());
    TXP_CHECK(undo->find(";Hi ") != std::string::npos);

    // Delete snippet and confirm active snippet list no longer shows it.
    TXP_CHECK(bridge.DeleteSnippet(*snippet_id, 400) == 1);
    auto listed = bridge.ListSnippetsJson(false);
    TXP_CHECK(listed.has_value());
    TXP_CHECK(listed->find(";hi") == std::string::npos);

    std::cout << "C++17 <-> Rust C ABI HarmonyOS bridge test PASSED.\n";
    return 0;
}

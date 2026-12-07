#include <napi/native_api.h>

#include <memory>
#include <mutex>
#include <string>

#include "txp_core_bridge.hpp"

namespace {

std::mutex g_bridge_mutex;
std::unique_ptr<txp::TxpCoreBridge> g_bridge;

std::string ReadStringArg(napi_env env, napi_value val) {
    size_t len = 0;
    napi_get_value_string_utf8(env, val, nullptr, 0, &len);
    std::string out(len, '\0');
    if (len > 0) {
        napi_get_value_string_utf8(env, val, &out[0], len + 1, &len);
    }
    return out;
}

napi_value MakeNullableString(napi_env env, const std::optional<std::string> &opt) {
    napi_value result = nullptr;
    if (!opt.has_value()) {
        napi_get_null(env, &result);
        return result;
    }
    napi_create_string_utf8(env, opt->c_str(), opt->size(), &result);
    return result;
}

napi_value NapiOpenVault(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    bool ok = false;
    if (argc >= 2) {
        std::string db_path = ReadStringArg(env, argv[0]);
        std::string device_id = ReadStringArg(env, argv[1]);
        std::lock_guard<std::mutex> lock(g_bridge_mutex);
        auto created = db_path.empty() ? txp::TxpCoreBridge::OpenInMemory(device_id)
                                       : txp::TxpCoreBridge::OpenVault(db_path, device_id);
        if (created.has_value()) {
            g_bridge = std::make_unique<txp::TxpCoreBridge>(std::move(*created));
            ok = g_bridge->SetPlatform(TXP_PLATFORM_HARMONYOS);
        }
    }

    napi_value ret = nullptr;
    napi_get_boolean(env, ok, &ret);
    return ret;
}

napi_value NapiSetSecureField(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    bool secure = false;
    if (argc >= 1) {
        napi_get_value_bool(env, argv[0], &secure);
    }
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    bool ok = g_bridge ? g_bridge->SetSecureField(secure) : false;
    napi_value ret = nullptr;
    napi_get_boolean(env, ok, &ret);
    return ret;
}

napi_value NapiSetActiveApp(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    std::optional<std::string> app_id;
    if (argc >= 1) {
        napi_valuetype vtype = napi_undefined;
        napi_typeof(env, argv[0], &vtype);
        if (vtype == napi_string) {
            app_id = ReadStringArg(env, argv[0]);
        }
    }
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    bool ok = g_bridge ? g_bridge->SetActiveApp(app_id) : false;
    napi_value ret = nullptr;
    napi_get_boolean(env, ok, &ret);
    return ret;
}

napi_value NapiResetContext(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    bool ok = g_bridge ? g_bridge->ResetContext() : false;
    napi_value ret = nullptr;
    napi_get_boolean(env, ok, &ret);
    return ret;
}

napi_value NapiUpsertSnippetJson(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 2) {
        return MakeNullableString(env, std::nullopt);
    }
    std::string json = ReadStringArg(env, argv[0]);
    int64_t now_ms = 0;
    napi_get_value_int64(env, argv[1], &now_ms);
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (!g_bridge) {
        return MakeNullableString(env, std::nullopt);
    }
    return MakeNullableString(env, g_bridge->UpsertSnippetJson(json, static_cast<uint64_t>(now_ms)));
}

napi_value NapiDeleteSnippet(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    int32_t code = -1;
    if (argc >= 2) {
        std::string id = ReadStringArg(env, argv[0]);
        int64_t now_ms = 0;
        napi_get_value_int64(env, argv[1], &now_ms);
        std::lock_guard<std::mutex> lock(g_bridge_mutex);
        if (g_bridge) {
            code = g_bridge->DeleteSnippet(id, static_cast<uint64_t>(now_ms));
        }
    }
    napi_value ret = nullptr;
    napi_create_int32(env, code, &ret);
    return ret;
}

napi_value NapiListSnippetsJson(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    bool include_deleted = false;
    if (argc >= 1) {
        napi_get_value_bool(env, argv[0], &include_deleted);
    }
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (!g_bridge) {
        return MakeNullableString(env, std::nullopt);
    }
    return MakeNullableString(env, g_bridge->ListSnippetsJson(include_deleted));
}

napi_value NapiProcessCharJson(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value argv[5];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 4) {
        return MakeNullableString(env, std::nullopt);
    }
    std::string ch = ReadStringArg(env, argv[0]);
    int64_t now_ms = 0;
    napi_get_value_int64(env, argv[1], &now_ms);
    std::string date_str = ReadStringArg(env, argv[2]);
    std::string time_str = ReadStringArg(env, argv[3]);
    std::optional<std::string> clip;
    if (argc >= 5) {
        napi_valuetype vtype = napi_undefined;
        napi_typeof(env, argv[4], &vtype);
        if (vtype == napi_string) {
            clip = ReadStringArg(env, argv[4]);
        }
    }
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (!g_bridge) {
        return MakeNullableString(env, std::nullopt);
    }
    return MakeNullableString(
        env, g_bridge->ProcessCharJson(ch, static_cast<uint64_t>(now_ms), date_str, time_str, clip));
}

napi_value NapiProcessBackspaceJson(napi_env env, napi_callback_info /*info*/) {
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (!g_bridge) {
        return MakeNullableString(env, std::nullopt);
    }
    return MakeNullableString(env, g_bridge->ProcessBackspaceJson());
}

napi_value NapiExpandByTriggerJson(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 3) {
        return MakeNullableString(env, std::nullopt);
    }
    std::string trig = ReadStringArg(env, argv[0]);
    std::string date_str = ReadStringArg(env, argv[1]);
    std::string time_str = ReadStringArg(env, argv[2]);
    std::optional<std::string> clip;
    if (argc >= 4) {
        napi_valuetype vtype = napi_undefined;
        napi_typeof(env, argv[3], &vtype);
        if (vtype == napi_string) {
            clip = ReadStringArg(env, argv[3]);
        }
    }
    std::lock_guard<std::mutex> lock(g_bridge_mutex);
    if (!g_bridge) {
        return MakeNullableString(env, std::nullopt);
    }
    return MakeNullableString(env, g_bridge->ExpandByTriggerJson(trig, date_str, time_str, clip));
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"openVault", nullptr, NapiOpenVault, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setSecureField", nullptr, NapiSetSecureField, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setActiveApp", nullptr, NapiSetActiveApp, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resetContext", nullptr, NapiResetContext, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"upsertSnippetJson", nullptr, NapiUpsertSnippetJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"deleteSnippet", nullptr, NapiDeleteSnippet, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"listSnippetsJson", nullptr, NapiListSnippetsJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"processCharJson", nullptr, NapiProcessCharJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"processBackspaceJson", nullptr, NapiProcessBackspaceJson, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"expandByTriggerJson", nullptr, NapiExpandByTriggerJson, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module txpOhosModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "txp_ohos_napi",
    .nm_priv = nullptr,
    .reserved = {nullptr},
};

extern "C" __attribute__((constructor)) void RegisterTxpOhosNapiModule(void) {
    napi_module_register(&txpOhosModule);
}

} // namespace

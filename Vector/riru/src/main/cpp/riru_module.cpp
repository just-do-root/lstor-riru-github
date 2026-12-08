// SPDX-License-Identifier: GPL-3.0-or-later
//
// Riru (API v26, Riru >= 26.1.7) loader for the Vector framework.
//
// This file replaces Vector's former Zygisk entry point (module.cpp). The injection logic is the
// same as upstream's: decide per process whether to inject, fetch the framework DEX and the
// obfuscation map from the daemon over Binder, then hand control to the Java side
// (org.matrix.vector.core.Main#forkCommon). Only the way Zygote calls us has changed.
//
// Differences between the Zygisk and the Riru calling convention that matter here:
//
//  * Riru calls us from *inside* the hooked JNI methods Zygote.nativeForkAndSpecialize,
//    nativeForkSystemServer and nativeSpecializeAppProcess. The "Pre" callbacks run in Zygote
//    before the fork and receive POINTERS to the arguments, so they can be modified in place.
//    The "Post" callbacks run in the child (res == 0) and receive no arguments at all, which is
//    why everything Post needs is copied into this object during Pre.
//  * There is no JNIEnv at load time (onModuleLoaded has no parameters), so the env of the current
//    callback is passed down instead of being stored in a member.
//  * Zygisk's DLCLOSE_MODULE_LIBRARY option is riru_set_unload_allowed(). Riru resets the flag on
//    every fork; the default is "do not unload".
//  * Riru cannot inject into an already running system_server, so there is no "late inject".

#include <common/config.h>
#include <common/logging.h>
#include <core/context.h>
#include <core/native_api.h>
#include <elf/elf_image.h>
#include <elf/symbol_cache.h>
#include <jni/jni_bridge.h>
#include <sys/system_properties.h>
#include <unistd.h>

#include <map>
#include <memory>
#include <string>

#include "ipc_bridge.h"

// riru.h is vendored here from RikkaApps/Riru (riru/src/main/cpp/include_riru/riru.h) and
// committed as part of this source tree. It is included last because it wraps its own includes
// in extern "C".
#define RIRU_MODULE
#include <riru.h>

namespace vector::native::module {

// --- Process UID constants -------------------------------------------------------------------
// https://android.googlesource.com/platform/system/core/+/master/libcutils/include/private/android_filesystem_config.h
constexpr int FIRST_ISOLATED_UID = 99000;
constexpr int LAST_ISOLATED_UID = 99999;
constexpr int FIRST_APP_ZYGOTE_ISOLATED_UID = 90000;
constexpr int LAST_APP_ZYGOTE_ISOLATED_UID = 98999;
constexpr int SHARED_RELRO_UID = 1037;
constexpr int PER_USER_RANGE = 100000;

// Defined via CMake generated macros (see riru/build.gradle.kts).
constexpr uid_t kHostPackageUid = INJECTED_PACKAGE_UID;
const char *const kHostPackageName = INJECTED_PACKAGE_NAME;
const char *const kManagerPackageName = MANAGER_PACKAGE_NAME;
constexpr uid_t GID_INET = 3003;

constexpr int kRiruApiVersion = 26;

using obfuscation_map_t = std::map<std::string, std::string>;

// A minimal ConfigBridge that keeps the obfuscation map in memory.
class ConfigImpl : public ConfigBridge {
public:
    inline static void Init() { instance_ = std::make_unique<ConfigImpl>(); }
    virtual obfuscation_map_t &obfuscation_map() override { return obfuscation_map_; }
    virtual void obfuscation_map(obfuscation_map_t m) override { obfuscation_map_ = std::move(m); }

private:
    ConfigImpl() = default;
    friend std::unique_ptr<ConfigImpl> std::make_unique<ConfigImpl>();
    obfuscation_map_t obfuscation_map_;
};

static std::string ToStdString(JNIEnv *env, jstring s) {
    if (!s) return {};
    lsplant::JUTFString utf(env, s);
    return utf.get() ? std::string(utf.get()) : std::string();
}

/**
 * The Riru-side counterpart of upstream's Zygisk VectorModule. It still derives from
 * vector::native::Context to reuse DEX loading, ART hooking and JNI hooking from `native/`.
 */
class VectorModule : public vector::native::Context {
public:
    /// Creates the module object plus the Context / ConfigBridge singletons. Called once, in Zygote.
    static void Install();

    void PreApp(JNIEnv *env, jint *uid, jintArray *gids, jstring *nice_name, bool is_child_zygote,
                jstring *app_data_dir);
    void PostApp(JNIEnv *env);
    void PostSystemServer(JNIEnv *env);

protected:
    void LoadDex(JNIEnv *env, PreloadedDex &&dex) override;
    void SetupEntryClass(JNIEnv *env) override;

private:
    VectorModule() = default;

    /// Tells Riru whether this library may be dlclose()d in the current (child) process.
    void SetAllowUnload(bool unload);

    const lsplant::InitInfo init_info_{
        .inline_hooker =
            [](auto target, auto replace) {
                void *backup = nullptr;
                return HookInline(target, replace, &backup) == 0 ? backup : nullptr;
            },
        .inline_unhooker = [](auto target) { return UnhookInline(target) == 0; },
        .art_symbol_resolver =
            [](auto symbol) { return ElfSymbolCache::GetArt()->getSymbAddress(symbol); },
        .art_symbol_prefix_resolver =
            [](auto symbol) { return ElfSymbolCache::GetArt()->getSymbPrefixFirstAddress(symbol); },
        .generated_class_name = "Vector_",
        .generated_source_name = "Dobby",
    };

    // Per-fork state, written in Pre (Zygote) and read in Post (child). fork() copies it.
    bool should_inject_ = false;
    bool is_manager_app_ = false;
    bool has_app_data_dir_ = false;
    std::string nice_name_;
    std::string app_data_dir_;
};

static VectorModule *g_module = nullptr;

// =============================================================================================
// VectorModule
// =============================================================================================

void VectorModule::Install() {
    if (g_module) return;
    g_module = new VectorModule();
    instance_.reset(g_module);  // Context singleton, owns g_module
    ConfigImpl::Init();         // ConfigBridge singleton
    LOGD("Vector Riru module loaded (Riru API {})", kRiruApiVersion);
}

void VectorModule::LoadDex(JNIEnv *env, PreloadedDex &&dex) {
    LOGV("Loading framework DEX into memory (size: {}).", dex.size());

    // Bug fix: dex.data()/dex.size() are only meaningful if the mmap() inside PreloadedDex's
    // constructor actually succeeded (e.g. it fails if the fd was already invalid, or under
    // memory pressure). Without this check, a failed mapping silently falls through to
    // NewDirectByteBuffer(nullptr, 0); most ART builds hand back null for that and the existing
    // dex_buffer check below would catch it, but relying on that implementation detail across
    // different ART/Android versions is fragile. Fail explicitly and early instead.
    if (!dex) {
        LOGE("DEX mapping is invalid (mmap failed), aborting load.");
        return;
    }

    auto classloader_class = lsplant::JNI_FindClass(env, "java/lang/ClassLoader");
    if (!classloader_class) {
        LOGE("Failed to find java.lang.ClassLoader");
        return;
    }
    auto getsyscl_mid = lsplant::JNI_GetStaticMethodID(
        env, classloader_class.get(), "getSystemClassLoader", "()Ljava/lang/ClassLoader;");
    auto system_classloader =
        lsplant::JNI_CallStaticObjectMethod(env, classloader_class.get(), getsyscl_mid);
    if (!system_classloader) {
        LOGE("Failed to get SystemClassLoader");
        return;
    }

    auto byte_buffer_class = lsplant::JNI_FindClass(env, "java/nio/ByteBuffer");
    if (!byte_buffer_class) {
        LOGE("Failed to find java.nio.ByteBuffer");
        return;
    }
    auto dex_buffer =
        lsplant::ScopedLocalRef(env, env->NewDirectByteBuffer(dex.data(), dex.size()));
    if (!dex_buffer) {
        LOGE("Failed to create DirectByteBuffer for DEX.");
        return;
    }

    auto in_memory_cl_class = lsplant::JNI_FindClass(env, "dalvik/system/InMemoryDexClassLoader");
    if (!in_memory_cl_class) {
        LOGE("Failed to find InMemoryDexClassLoader.");
        return;
    }
    auto init_mid = lsplant::JNI_GetMethodID(env, in_memory_cl_class.get(), "<init>",
                                             "(Ljava/nio/ByteBuffer;Ljava/lang/ClassLoader;)V");
    if (!init_mid) {
        LOGE("Failed to find InMemoryDexClassLoader constructor.");
        return;
    }

    auto new_cl =
        lsplant::ScopedLocalRef(env, env->NewObject(in_memory_cl_class.get(), init_mid,
                                                    dex_buffer.get(), system_classloader.get()));
    if (env->ExceptionCheck() || !new_cl) {
        LOGE("Failed to create InMemoryDexClassLoader instance.");
        env->ExceptionClear();
        return;
    }

    inject_class_loader_ = env->NewGlobalRef(new_cl.get());
    LOGV("Framework ClassLoader created successfully.");
}

void VectorModule::SetupEntryClass(JNIEnv *env) {
    if (!inject_class_loader_) {
        LOGE("Cannot setup entry class: ClassLoader is null.");
        return;
    }

    const auto &obfs_map = ConfigBridge::GetInstance()->obfuscation_map();
    std::string entry_class_name;
    entry_class_name = obfs_map.at("org.matrix.vector.core.") + "Main";

    auto entry_class = this->FindClassFromLoader(env, inject_class_loader_, entry_class_name);
    if (!entry_class) {
        LOGE("Failed to find entry class '{}' in the loaded DEX.", entry_class_name.c_str());
        return;
    }

    entry_class_ = lsplant::JNI_NewGlobalRef(env, entry_class);
    LOGV("Framework entry class '{}' located.", entry_class_name.c_str());
}

void VectorModule::SetAllowUnload(bool unload) {
    // Riru reads this flag after Post and dlclose()s the library iff it is non-zero.
    riru_set_unload_allowed(unload ? 1 : 0);

    if (unload) {
        LOGD("Allowing Riru to unload the module library.");
        // The library is about to be unmapped: the static unique_ptr must not delete our object
        // from a destructor that runs while (or after) the code is gone.
        if (instance_.release() != nullptr) {
            LOGD("Module context singleton released.");
        }
    } else {
        LOGD("Preventing Riru from unloading the module library.");
    }
}

void VectorModule::PreApp(JNIEnv *env, jint *uid, jintArray *gids, jstring *nice_name,
                          bool is_child_zygote, jstring *app_data_dir) {
    // Reset the state for this fork.
    should_inject_ = false;
    is_manager_app_ = false;
    has_app_data_dir_ = false;
    nice_name_.clear();
    app_data_dir_.clear();

    if (!uid) return;

    // --- Manager app handling -----------------------------------------------------------------
    // The manager runs "parasitically" inside the host package (com.android.shell, uid 2000).
    // It is recognised by that uid plus the manager's package name as process name. It needs
    // internet access, so GID_INET is added to its group list.
    if (*uid == static_cast<jint>(kHostPackageUid) && nice_name && *nice_name && gids && *gids) {
        if (ToStdString(env, *nice_name) == kManagerPackageName) {
            LOGI("Manager app detected. Granting internet permissions.");
            is_manager_app_ = true;

            int original_gids_count = env->GetArrayLength(*gids);
            jintArray new_gids = env->NewIntArray(original_gids_count + 1);
            if (env->ExceptionCheck() || !new_gids) {
                LOGE("Failed to create new GID array for manager.");
                env->ExceptionClear();
                is_manager_app_ = false;
            } else {
                jint *gids_array = env->GetIntArrayElements(*gids, nullptr);
                env->SetIntArrayRegion(new_gids, 0, original_gids_count, gids_array);
                env->ReleaseIntArrayElements(*gids, gids_array, JNI_ABORT);

                jint inet_gid = GID_INET;
                env->SetIntArrayRegion(new_gids, original_gids_count, 1, &inet_gid);

                // Zygote.forkAndSpecialize keeps using the array it passed in after the native
                // call returns: NetworkUtils.setAllowNetworkingForProcess(containsInetGid(gids))
                // gates the whole process (socket() fails with EPERM otherwise). So the first
                // slot of the ORIGINAL array is overwritten as well; it has no other use once
                // specialization is done.
                if (original_gids_count > 0) {
                    env->SetIntArrayRegion(*gids, 0, 1, &inet_gid);
                }

                *nice_name = env->NewStringUTF(INJECTED_PACKAGE_NAME);
                *gids = new_gids;
            }
        }
    }

    // --- Injection decision -------------------------------------------------------------------
    nice_name_ = ToStdString(env, nice_name ? *nice_name : nullptr);

    if (!app_data_dir || !*app_data_dir) {
        LOGD("Skipping injection for '{}': no app_data_dir.", nice_name_.c_str());
        return;
    }
    has_app_data_dir_ = true;
    app_data_dir_ = ToStdString(env, *app_data_dir);

    if (is_child_zygote) {
        LOGD("Skipping injection for '{}': is a child zygote.", nice_name_.c_str());
        return;
    }

    const uid_t app_id = *uid % PER_USER_RANGE;
    if ((app_id >= FIRST_ISOLATED_UID && app_id <= LAST_ISOLATED_UID) ||
        (app_id >= FIRST_APP_ZYGOTE_ISOLATED_UID && app_id <= LAST_APP_ZYGOTE_ISOLATED_UID) ||
        app_id == SHARED_RELRO_UID) {
        LOGV("Skipping injection for '{}': is an isolated process (UID: {}).", nice_name_.c_str(),
             app_id);
        return;
    }

    should_inject_ = true;
    LOGV("Process '{}' (UID: {}) is marked for injection.", nice_name_.c_str(), *uid);
}

void VectorModule::PostApp(JNIEnv *env) {
    if (!should_inject_) {
        SetAllowUnload(true);
        return;
    }

    auto &ipc_bridge = IPCBridge::GetInstance();
    ipc_bridge.Initialize(env);

    // For the manager the process name was temporarily the host package; restore the real one.
    const std::string &process_name = is_manager_app_ ? std::string(kManagerPackageName) : nice_name_;
    jstring j_name = env->NewStringUTF(process_name.c_str());
    jstring j_dir = has_app_data_dir_ ? env->NewStringUTF(app_data_dir_.c_str()) : nullptr;

    auto cleanup = [&] {
        if (j_name) env->DeleteLocalRef(j_name);
        if (j_dir) env->DeleteLocalRef(j_dir);
    };

    LOGD("Asking the daemon about '{}'.", process_name.c_str());
    auto binder = ipc_bridge.RequestAppBinder(env, j_name);
    if (!binder) {
        LOGD("Not injecting '{}': the daemon has no binder for it.", process_name.c_str());
        cleanup();
        SetAllowUnload(true);
        return;
    }

    auto [dex_fd, dex_size] = ipc_bridge.FetchFrameworkDex(env, binder.get());
    if (dex_fd < 0) {
        LOGE("Failed to fetch framework DEX for '{}'.", process_name.c_str());
        cleanup();
        SetAllowUnload(true);
        return;
    }

    auto obfs_map = ipc_bridge.FetchObfuscationMap(env, binder.get());
    ConfigBridge::GetInstance()->obfuscation_map(std::move(obfs_map));

    {
        PreloadedDex dex(dex_fd, dex_size);
        this->LoadDex(env, std::move(dex));
    }
    close(dex_fd);

    this->InitArtHooker(env, init_info_);
    this->InitHooks(env);
    this->SetupEntryClass(env);

    bool entered = this->FindAndCall(
        env, "forkCommon", "(ZZLjava/lang/String;Ljava/lang/String;Landroid/os/IBinder;)V",
        JNI_FALSE, JNI_FALSE, j_name, j_dir, binder.get());

    if (entered) {
        LOGV("Injected Vector framework into '{}'.", process_name.c_str());
    } else {
        LOGE("Framework entry failed in '{}'; this process runs without Xposed.",
             process_name.c_str());
    }
    cleanup();
    // The ART and JNI hooks were installed before the entry ran and their trampolines point into
    // this library, so it must never be unloaded from here on.
    SetAllowUnload(false);
}

void VectorModule::PostSystemServer(JNIEnv *env) {
    LOGI("System server process detected. Attempting injection.");

    auto &ipc_bridge = IPCBridge::GetInstance();
    ipc_bridge.Initialize(env);

    // Some ZTE devices need argv[0] to be "system_server" after modification.
    if (__system_property_find("ro.vendor.product.ztename")) {
        LOGV("Applying ZTE-specific workaround: setting argv[0] to system_server.");
        auto process_class = lsplant::ScopedLocalRef(env, env->FindClass("android/os/Process"));
        if (process_class) {
            auto set_argv0_mid =
                env->GetStaticMethodID(process_class.get(), "setArgV0", "(Ljava/lang/String;)V");
            auto name_str = lsplant::ScopedLocalRef(env, env->NewStringUTF("system_server"));
            if (set_argv0_mid && name_str) {
                env->CallStaticVoidMethod(process_class.get(), set_argv0_mid, name_str.get());
            }
        }
        if (env->ExceptionCheck()) {
            LOGW("Exception occurred during ZTE workaround.");
            env->ExceptionClear();
        }
    }

    // Riru always forks a fresh system_server, so this is never a late injection and the daemon
    // rendezvous goes through the real `serial` service (see daemon SystemServerService).
    constexpr bool is_late_inject = false;
    std::string bridge_service_name = "serial";
    auto system_binder = ipc_bridge.RequestSystemServerBinder(env, bridge_service_name);
    if (!system_binder) {
        LOGE("Failed to get system server IPC binder. Aborting injection.");
        SetAllowUnload(true);
        return;
    }

    auto manager_binder = ipc_bridge.RequestManagerBinderFromSystemServer(env, system_binder.get());
    jobject effective_binder = manager_binder ? manager_binder.get() : system_binder.get();

    auto [dex_fd, dex_size] = ipc_bridge.FetchFrameworkDex(env, effective_binder);
    if (dex_fd < 0) {
        LOGE("Failed to fetch framework DEX for system_server.");
        SetAllowUnload(true);
        return;
    }

    auto obfs_map = ipc_bridge.FetchObfuscationMap(env, effective_binder);
    ConfigBridge::GetInstance()->obfuscation_map(std::move(obfs_map));

    {
        PreloadedDex dex(dex_fd, dex_size);
        this->LoadDex(env, std::move(dex));
    }
    close(dex_fd);

    ipc_bridge.HookBridge(env);

    this->InitArtHooker(env, init_info_);
    this->InitHooks(env);
    this->SetupEntryClass(env);

    // Bug fix: forkCommon's `binder` parameter is a non-null Kotlin IBinder (Main.kt immediately
    // does IFrameworkService.Stub.asInterface(binder) and hands it to a non-nullable parameter).
    // Passing manager_binder here unconditionally would hand it a null reference whenever
    // RequestManagerBinderFromSystemServer() failed while the system binder still succeeded,
    // crashing system_server right as the framework is entered. Use the same effective_binder
    // fallback already used above for the DEX/obfuscation-map/hook-bridge requests.
    auto system_name = lsplant::ScopedLocalRef(env, env->NewStringUTF("system"));
    bool entered = this->FindAndCall(
        env, "forkCommon", "(ZZLjava/lang/String;Ljava/lang/String;Landroid/os/IBinder;)V",
        JNI_TRUE, static_cast<jboolean>(is_late_inject), system_name.get(),
        static_cast<jstring>(nullptr), effective_binder);

    if (entered) {
        LOGI("Injected Vector framework into system_server.");
    } else {
        LOGE("Framework entry failed in system_server; it runs without Xposed.");
    }
    SetAllowUnload(false);
}

}  // namespace vector::native::module

// =============================================================================================
// Riru entry points. Signatures are taken verbatim from riru.h (the *_v9 typedefs are the ones
// still used by API v26).
// =============================================================================================
namespace {

using vector::native::module::VectorModule;

void onModuleLoaded() { VectorModule::Install(); }

void forkAndSpecializePre(JNIEnv *env, jclass, jint *uid, jint *, jintArray *gids, jint *,
                          jobjectArray *, jint *, jstring *, jstring *niceName, jintArray *,
                          jintArray *, jboolean *is_child_zygote, jstring *, jstring *appDataDir,
                          jboolean *, jobjectArray *, jobjectArray *, jboolean *, jboolean *) {
    if (auto *m = vector::native::module::g_module)
        m->PreApp(env, uid, gids, niceName, is_child_zygote && *is_child_zygote, appDataDir);
}

void forkAndSpecializePost(JNIEnv *env, jclass, jint res) {
    if (res != 0) return;  // only the child (the new app process)
    if (auto *m = vector::native::module::g_module) m->PostApp(env);
}

void specializeAppProcessPre(JNIEnv *env, jclass, jint *uid, jint *, jintArray *gids, jint *,
                             jobjectArray *, jint *, jstring *, jstring *niceName,
                             jboolean *startChildZygote, jstring *, jstring *appDataDir,
                             jboolean *, jobjectArray *, jobjectArray *, jboolean *, jboolean *) {
    if (auto *m = vector::native::module::g_module)
        m->PreApp(env, uid, gids, niceName, startChildZygote && *startChildZygote, appDataDir);
}

void specializeAppProcessPost(JNIEnv *env, jclass) {
    if (auto *m = vector::native::module::g_module) m->PostApp(env);
}

void forkSystemServerPre(JNIEnv *, jclass, uid_t *, gid_t *, jintArray *, jint *, jobjectArray *,
                         jlong *, jlong *) {
    // Nothing to prepare: the system server is always a target.
}

void forkSystemServerPost(JNIEnv *env, jclass, jint res) {
    if (res != 0) return;  // only the child (system_server)
    if (auto *m = vector::native::module::g_module) m->PostSystemServer(env);
}

RiruVersionedModuleInfo g_module_info = {};

}  // namespace

extern "C" {

// Definitions of the symbols riru.h declares as extern when RIRU_MODULE is defined.
int riru_api_version = 0;
const char *riru_magisk_module_path = nullptr;
int *riru_allow_unload = nullptr;

// Riru looks this symbol up with dlsym(handle, "init") (rirud/module.cpp: LoadModule).
RIRU_EXPORT RiruVersionedModuleInfo *init(Riru *riru) {
    if (!riru || riru->riruApiVersion < vector::native::module::kRiruApiVersion) {
        // Returning nullptr makes Riru log "requires higher Riru version" and unload us.
        return nullptr;
    }
    riru_api_version = riru->riruApiVersion;
    riru_magisk_module_path = riru->magiskModulePath;
    riru_allow_unload = riru->allowUnload;

    g_module_info = {};
    g_module_info.moduleApiVersion = vector::native::module::kRiruApiVersion;
    auto &info = g_module_info.moduleInfo;
    info.supportHide = true;
    info.version = vector::native::kVersionCode;
    info.versionName = vector::native::kVersionName;
    info.onModuleLoaded = onModuleLoaded;
    info.forkAndSpecializePre = forkAndSpecializePre;
    info.forkAndSpecializePost = forkAndSpecializePost;
    info.forkSystemServerPre = forkSystemServerPre;
    info.forkSystemServerPost = forkSystemServerPost;
    info.specializeAppProcessPre = specializeAppProcessPre;
    info.specializeAppProcessPost = specializeAppProcessPost;
    return &g_module_info;
}

}  // extern "C"

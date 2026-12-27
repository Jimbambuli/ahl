/*
 * The audio HAL's process, as AOSP's main.cpp of the reference HAL (hardware/interfaces/audio/aidl/default/main.cpp): the config
 * service and one module per module of the audio policy configuration, the primary one on the desktop's sound server (ModuleDesktop).
 */

#define LOG_TAG "AHAL_Main"
#include <android-base/logging.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <cstdlib>
#include <ctime>

#include "core-impl/AudioPolicyConfigXmlConverter.h"
#include "core-impl/ChildInterface.h"
#include "core-impl/Config.h"
#include "core-impl/Module.h"
#include "Broker.h"
#include "ModuleDesktop.h"

using aidl::android::hardware::audio::core::ChildInterface;
using aidl::android::hardware::audio::core::Config;
using aidl::android::hardware::audio::core::Module;
using aidl::android::hardware::audio::core::internal::AudioPolicyConfigXmlConverter;

namespace {
ChildInterface<Module> createModule(const std::string& name, std::unique_ptr<Module::Configuration>&& config) {
    ChildInterface<Module> result;
    auto moduleType = Module::typeFromString(name);
    if (!moduleType.has_value()) {
        LOG(ERROR) << __func__ << ": module type \"" << name << "\" is not supported";
        return result;
    }
    // the primary module on the desktop's sound server, the others (remote submix, stub ...) as the reference HAL has them
    std::shared_ptr<Module> module = *moduleType == Module::Type::DEFAULT
            ? ndk::SharedRefBase::make<aidl::android::hardware::audio::core::ModuleDesktop>(std::move(config))
            : Module::createInstance(*moduleType, std::move(config));
    if (module == nullptr) return result;
    result = std::move(module);
    const std::string moduleFqn = std::string().append(Module::descriptor).append("/").append(name);
    if (AServiceManager_addService(result.getBinder(), moduleFqn.c_str()) != STATUS_OK) {
        LOG(ERROR) << __func__ << ": failed to register service for \"" << moduleFqn << "\"";
        return ChildInterface<Module>();
    }
    return result;
}
}  // namespace

int main() {
    std::srand(std::time(nullptr));   // random values are used in the implementation
    android::base::SetMinimumLogSeverity(android::base::DEBUG);
    ABinderProcess_setThreadPoolMaxThreadCount(16);
    ABinderProcess_startThreadPool();
    LOG(INFO) << "Init for Audio AIDL HAL";

    AudioPolicyConfigXmlConverter audioPolicyConverter{::android::audio_get_audio_policy_config_file()};
    auto config = ndk::SharedRefBase::make<Config>(audioPolicyConverter);
    const std::string configFqn = std::string().append(Config::descriptor).append("/default");
    if (AServiceManager_addService(config->asBinder().get(), configFqn.c_str()) != STATUS_OK) {
        LOG(ERROR) << "failed to register service for \"" << configFqn << "\"";
    }
    std::vector<ChildInterface<Module>> moduleInstances;
    auto configs(audioPolicyConverter.releaseModuleConfigs());
    for (std::pair<std::string, std::unique_ptr<Module::Configuration>>& configPair : *configs) {
        if (auto instance = createModule(configPair.first, std::move(configPair.second)); instance) {
            moduleInstances.push_back(std::move(instance));
        }
    }
    aidl::android::hardware::audio::core::ahl::watchAudioDevices();
    ABinderProcess_joinThreadPool();
    return EXIT_FAILURE;
}

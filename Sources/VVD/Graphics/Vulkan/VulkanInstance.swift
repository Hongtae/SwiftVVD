//
//  File: VulkanInstance.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

#if ENABLE_VULKAN
import Foundation
import Vulkan

func VK_MAKE_VERSION(_ major: UInt32, _ minor: UInt32, _ patch: UInt32) -> UInt32 {
    (((major) << 22) | ((minor) << 12) | (patch))
}

func VK_VERSION_MAJOR(_ version: UInt32) -> UInt32 {
    version >> 22
}

func VK_VERSION_MINOR(_ version: UInt32) -> UInt32 {
    (version >> 12) & 0x3ff 
}

func VK_VERSION_PATCH(_ version: UInt32) -> UInt32 {
    (version & 0xfff)
}

struct VulkanLayerProperties {
    let name: String
    let specVersion: UInt32
    let implementationVersion: UInt32
    let description: String
    let extensions: [String: UInt32]
}

struct VulkanValidationFeatures: OptionSet {
    let rawValue: UInt32

    static let coreValidation                   = VulkanValidationFeatures(rawValue: 1)
    static let synchronizationValidation        = VulkanValidationFeatures(rawValue: 1 << 1)
    static let bestPractices                    = VulkanValidationFeatures(rawValue: 1 << 2)
    static let debugPrintf                      = VulkanValidationFeatures(rawValue: 1 << 3)
    static let gpuAssisted                      = VulkanValidationFeatures(rawValue: 1 << 4)
    static let gpuAssistedReserveBindingSlot    = VulkanValidationFeatures(rawValue: 1 << 5)
}

nonisolated(unsafe)
private weak var vulkanDebugLogger: Logger? = nil

final class VulkanLogger: Logger, @unchecked Sendable {
    init() {
        super.init(category: "Vulkan", bind: false)
    }
}

private func debugUtilsMessengerCallback(messageSeverity: VkDebugUtilsMessageSeverityFlagBitsEXT,
                                         messageTypes: VkDebugUtilsMessageTypeFlagsEXT,
                                         pCallbackData: UnsafePointer<VkDebugUtilsMessengerCallbackDataEXT>?,
                                         pUserData: UnsafeMutableRawPointer?) -> VkBool32 {

    var logLevel: Log.Level = .info    
    var prefix = ""
    if (messageSeverity.rawValue & VK_DEBUG_UTILS_MESSAGE_SEVERITY_VERBOSE_BIT_EXT.rawValue) != 0 {
        prefix += ""
        logLevel = .verbose
    }
    if (messageSeverity.rawValue & VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT.rawValue) != 0 {
        prefix += "INFO: "
        logLevel = .info
    }
    if (messageSeverity.rawValue & VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT.rawValue) != 0 {
        prefix += "WARNING: "
        logLevel = .warning
    }
    if (messageSeverity.rawValue & VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT.rawValue) != 0 {
        prefix += "ERROR: "
        logLevel = .error
    }

    var type = ""
    if (messageTypes & UInt32(VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT.rawValue)) != 0 {
        type += ""
    }
    if (messageTypes & UInt32(VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT.rawValue)) != 0 {
        type += "VALIDATION-"
    }
    if (messageTypes & UInt32(VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT.rawValue)) != 0 {
        type += "PERFORMANCE-"
    }

    var mesgId: String = ""
    if let name = pCallbackData!.pointee.pMessageIdName {
        mesgId = String(cString: name)
    }
    let mesgIdNum = String(format:"0x%02x", pCallbackData!.pointee.messageIdNumber)
    let mesg = String(cString: pCallbackData!.pointee.pMessage)

    if let logger = vulkanDebugLogger {
        logger.log(level: logLevel, "[\(mesgId)](\(mesgIdNum)) \(mesg)")
    } else {
        Log.log(level: logLevel, "[VULKAN \(type)\(prefix)] [\(mesgId)](\(mesgIdNum)) \(mesg)")
    }

    if logLevel == .error {
        fatalError(mesg)
    }

    return VkBool32(VK_FALSE)
}

private let supportedCoreVersions = VK_MAKE_VERSION(1, 3, 0)...VK_MAKE_VERSION(1, 4, 0)

final class VulkanInstance {
    /// Physical devices below this core version are skipped.
    let minimumRequiredAPIVersion: UInt32
    /// Highest core version this instance declares in VkApplicationInfo.
    let targetAPIVersion: UInt32

    private(set) var layers: [String: VulkanLayerProperties]
    private(set) var extensions: [String: UInt32] // key: extension-name, value: spec-version
    private(set) var extensionSupportLayers: [String: [String]] // key: extension-name, value: layer-names(array)
    private(set) var physicalDevices: [VulkanPhysicalDeviceDescription]

    private(set) var instance: VkInstance
    private(set) var allocationCallbacks: UnsafePointer<VkAllocationCallbacks>?

    private var debugMessenger: VkDebugUtilsMessengerEXT?
    
    var extensionProc = VulkanInstanceExtensions()

    let debugLogger = VulkanLogger()

    private let tempBufferHolder = TemporaryBufferHolder(label: "VulkanInstance") // for allocated unsafe buffers

    init?(minimumRequiredAPIVersion: UInt32 = supportedCoreVersions.lowerBound,
          targetAPIVersion: UInt32 = supportedCoreVersions.upperBound,
          requiredLayers: [String] = [],
          optionalLayers: [String] = [],
          requiredExtensions: [String] = [],
          optionalExtensions: [String] = [],
          enableExtensionsForEnabledLayers: Bool = false,
          enableLayersForEnabledExtensions: Bool = false,
          enableValidation: Bool = false,
          enableDebugUtils: Bool = false,
          validationFeatures: VulkanValidationFeatures = [.coreValidation,
                                                          .synchronizationValidation],
          allocationCallbacks: VkAllocationCallbacks? = nil) {
        // Core API targets are major/minor versions; Vulkan ignores the patch.
        self.minimumRequiredAPIVersion = minimumRequiredAPIVersion - VK_VERSION_PATCH(minimumRequiredAPIVersion)
        self.targetAPIVersion = targetAPIVersion - VK_VERSION_PATCH(targetAPIVersion)
        guard supportedCoreVersions.contains(self.minimumRequiredAPIVersion),
              supportedCoreVersions.contains(self.targetAPIVersion),
              self.minimumRequiredAPIVersion <= self.targetAPIVersion else {
            Log.err("Unsupported Vulkan API version range.")
            return nil
        }
        var requiredLayers = requiredLayers
        var optionalLayers = optionalLayers
        var requiredExtensions = requiredExtensions
        var optionalExtensions = optionalExtensions

        vulkanDebugLogger = self.debugLogger

        var appInfo : VkApplicationInfo = VkApplicationInfo()
        appInfo.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
        appInfo.pNext = nil

        let tempHolder = TemporaryBufferHolder(label: "VulkanInstance.init")

        let applicationName = unsafePointerCopy(string: "VVD.Vulkan", holder: tempHolder)
        let engineName = unsafePointerCopy(string: "SwiftVVD", holder: tempHolder)

        appInfo.pApplicationName = applicationName
        appInfo.applicationVersion = VK_MAKE_VERSION(1, 0, 0)
        appInfo.pEngineName = engineName
        appInfo.engineVersion = VK_MAKE_VERSION(2, 0, 0)
        appInfo.apiVersion = self.targetAPIVersion

        var instanceVersion : UInt32 = 0
        var err: VkResult = VK_SUCCESS

        err = vkEnumerateInstanceVersion(&instanceVersion)
        if err == VK_SUCCESS {
            print(String(format: "Vulkan-Instance Version: %d.%d.%d (%d)",
                    VK_VERSION_MAJOR(instanceVersion),
                    VK_VERSION_MINOR(instanceVersion),
                    VK_VERSION_PATCH(instanceVersion),
                    instanceVersion))
        } else {
            print("vkEnumerateInstanceVersion failed: \(err)")
            return nil
        }

        // checking layers
        let availableLayers = { ()-> [VulkanLayerProperties] in
            var layers: [VulkanLayerProperties] = []
            var layerCount: UInt32 = 0
            vkEnumerateInstanceLayerProperties(&layerCount, nil)

            let rawLayers: [VkLayerProperties] = .init(unsafeUninitializedCapacity: Int(layerCount)) {
                buffer, initializedCount in
                vkEnumerateInstanceLayerProperties(&layerCount, buffer.baseAddress)
                initializedCount = Int(layerCount)
            }
            for layer in rawLayers {
                let prop = VulkanLayerProperties(
                    name: withUnsafeBytes(of: layer.layerName) {
                        String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                    },
                    specVersion: layer.specVersion,
                    implementationVersion: layer.implementationVersion,
                    description: withUnsafeBytes(of: layer.description) {
                        String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                    },
                    extensions: [:])
                layers.append(prop)                
            }
            return layers
        }()

        self.layers = .init(minimumCapacity: availableLayers.count)
        self.extensionSupportLayers = [:]

        let layerExtensionSpecMap = { (name: UnsafePointer<Int8>?)-> [String: UInt32] in
            var extensions: [String: UInt32] = [:]
            var extCount: UInt32 = 0
            let err = vkEnumerateInstanceExtensionProperties(name, &extCount, nil)
            if err == VK_SUCCESS {
                if extCount > 0 {
                    let rawExtensions: [VkExtensionProperties] = .init(unsafeUninitializedCapacity: Int(extCount)) {
                        buffer, initializedCount in
                        vkEnumerateInstanceExtensionProperties(name, &extCount, buffer.baseAddress)
                        initializedCount = Int(extCount)
                    }
                    for ext in rawExtensions {
                        let extensionName = withUnsafeBytes(of: ext.extensionName) {
                            String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                        }
                        extensions[extensionName] = ext.specVersion
                    }
                }
            } else {
                Log.err("vkEnumerateInstanceExtensionProperties failed: \(err)")
            }
            return extensions
        }

        for layer in availableLayers {
            let extensions = layer.name.withCString { layerExtensionSpecMap($0) }
            for ext in extensions.keys {
                if self.extensionSupportLayers[ext] == nil {
                    self.extensionSupportLayers[ext] = [layer.name]
                } else {
                    self.extensionSupportLayers[ext]?.append(layer.name)
                }
            }

            self.layers[layer.name] = VulkanLayerProperties(
                name: layer.name,
                specVersion: layer.specVersion,
                implementationVersion: layer.implementationVersion,
                description: layer.description,
                extensions: extensions)
        }
        // default ext
        self.extensions = layerExtensionSpecMap(nil)
        for ext in self.extensions.keys {
            if self.extensionSupportLayers[ext] == nil {
                self.extensionSupportLayers[ext] = []
            }
        }

        let printInfo = true
        if printInfo {
            Log.verbose("Vulkan available layers: \(self.layers.count)")
            for layer in self.layers.values {
                let spec = "\(VK_VERSION_MAJOR(layer.specVersion)).\(VK_VERSION_MINOR(layer.specVersion)).\(VK_VERSION_PATCH(layer.specVersion))"
                Log.verbose(" -- Layer: \(layer.name) (\"\(layer.description)\", spec:\(spec), implementation:\(layer.implementationVersion))")

                for ext in layer.extensions.keys.sorted() {
                    let specVersion = layer.extensions[ext]!
                    Log.verbose("  +-- Layer extension: \(ext) (Version: \(specVersion))")
                }
            }
            for ext in self.extensions.keys.sorted() {
                let specVersion = self.extensions[ext]!
                Log.verbose(" -- Instance extension: \(ext) (Version: \(specVersion))")
            }
        }

        if enableValidation {
            requiredLayers.append("VK_LAYER_KHRONOS_validation")
            requiredExtensions.append(VK_EXT_DEBUG_UTILS_EXTENSION_NAME)
            optionalExtensions.append(VK_EXT_DEVICE_ADDRESS_BINDING_REPORT_EXTENSION_NAME)
        } else if enableDebugUtils {
            requiredExtensions.append(VK_EXT_DEBUG_UTILS_EXTENSION_NAME)
            optionalExtensions.append(VK_EXT_DEVICE_ADDRESS_BINDING_REPORT_EXTENSION_NAME)
        }

        requiredExtensions.append(VK_KHR_SURFACE_EXTENSION_NAME)
#if VK_USE_PLATFORM_WIN32_KHR
        requiredExtensions.append(VK_KHR_WIN32_SURFACE_EXTENSION_NAME)
#endif
#if VK_USE_PLATFORM_ANDROID_KHR
        requiredExtensions.append(VK_KHR_ANDROID_SURFACE_EXTENSION_NAME)
#endif
#if VK_USE_PLATFORM_WAYLAND_KHR
        requiredExtensions.append(VK_KHR_WAYLAND_SURFACE_EXTENSION_NAME)
#endif

        // add layers for required extensions
        for ext in requiredExtensions {
            if let layers = self.extensionSupportLayers[ext] {
                if enableLayersForEnabledExtensions {
                    requiredLayers.append(contentsOf: layers)
                }
            } else {
                Log.warn("Instance extension: \(ext) not supported, but required.")
            }
        }
        // add layers for optional extensions,
        for ext in optionalExtensions {
            if let layers = self.extensionSupportLayers[ext] {
                if enableLayersForEnabledExtensions {
                    optionalLayers.append(contentsOf: layers)
                }
            } else {
                Log.warn("Instance extension: \(ext) not supported.")
            }
        }

        // setup layer, merge extension list
        var enabledLayers: [String] = []
        for layer in optionalLayers {
            if self.layers[layer] != nil {
                requiredLayers.append(layer)
            } else {
                Log.warn("Layer: \(layer) not supported.")
            }
        }
        for layer in requiredLayers {
            enabledLayers.append(layer)
            if self.layers[layer] == nil {
                Log.warn("Layer: \(layer) not supported, but required.")
            }
        }
        // setup instance extensions!
        var enabledExtensions: [String] = []
        if enableExtensionsForEnabledLayers {
            for item in enabledLayers {
                if let layer = self.layers[item] {
                    optionalExtensions.append(contentsOf: layer.extensions.keys)
                }
            }
        }
        // merge two extensions
        for ext in optionalExtensions {
            if self.extensionSupportLayers[ext] != nil {
                requiredExtensions.append(ext)
            }
        }
        enabledExtensions.append(contentsOf: requiredExtensions)

        var instanceCreateInfo: VkInstanceCreateInfo = VkInstanceCreateInfo()
        instanceCreateInfo.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
        if enabledExtensions.contains(VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME) {
            instanceCreateInfo.flags |= UInt32(VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR.rawValue)
        }
        instanceCreateInfo.pApplicationInfo = unsafePointerCopy(from: appInfo, holder: tempHolder)

        if enableValidation {
            var enabledFeatures: [VkValidationFeatureEnableEXT] = []
            var disabledFeatures: [VkValidationFeatureDisableEXT] = []
            var validationFeatures = validationFeatures
            if validationFeatures.contains(.gpuAssistedReserveBindingSlot) {
                if validationFeatures.intersection([.gpuAssisted, .debugPrintf]).isEmpty {
                    Log.warn("VulkanValidationFeatures.gpuAssistedReserveBindingSlot requires gpuAssisted or debugPrintf to be enabled. Enabling gpuAssisted.")
                    validationFeatures.insert(.gpuAssisted)
                }
            }

            if validationFeatures.contains(.coreValidation) == false {
                disabledFeatures.append(VK_VALIDATION_FEATURE_DISABLE_CORE_CHECKS_EXT)
            }
            if validationFeatures.contains(.synchronizationValidation) {
                enabledFeatures.append(VK_VALIDATION_FEATURE_ENABLE_SYNCHRONIZATION_VALIDATION_EXT)
            }
            if validationFeatures.contains(.bestPractices) {
                enabledFeatures.append(VK_VALIDATION_FEATURE_ENABLE_BEST_PRACTICES_EXT)
            }
            if validationFeatures.contains(.debugPrintf) {
                enabledFeatures.append(VK_VALIDATION_FEATURE_ENABLE_DEBUG_PRINTF_EXT)
            }
            if validationFeatures.contains(.gpuAssisted) {
                enabledFeatures.append(VK_VALIDATION_FEATURE_ENABLE_GPU_ASSISTED_EXT)
            }
            if validationFeatures.contains(.gpuAssistedReserveBindingSlot) {
                enabledFeatures.append(VK_VALIDATION_FEATURE_ENABLE_GPU_ASSISTED_RESERVE_BINDING_SLOT_EXT)
            }

            var validationFeaturesExt = VkValidationFeaturesEXT()
            validationFeaturesExt.sType = VK_STRUCTURE_TYPE_VALIDATION_FEATURES_EXT
            validationFeaturesExt.enabledValidationFeatureCount = UInt32(enabledFeatures.count)
            validationFeaturesExt.pEnabledValidationFeatures = unsafePointerCopy(collection: enabledFeatures, holder: tempHolder)
            validationFeaturesExt.disabledValidationFeatureCount = UInt32(disabledFeatures.count)
            validationFeaturesExt.pDisabledValidationFeatures = unsafePointerCopy(collection: disabledFeatures, holder: tempHolder)
            instanceCreateInfo.pNext = UnsafeRawPointer(unsafePointerCopy(from: validationFeaturesExt, holder: tempHolder))
        }

        if enabledLayers.count > 0 {
            instanceCreateInfo.enabledLayerCount = UInt32(enabledLayers.count)
            instanceCreateInfo.ppEnabledLayerNames = unsafePointerCopy(collection: enabledLayers.map {
                unsafePointerCopy(string: $0, holder: tempHolder)
            }, holder: tempHolder)
        }
        if enabledExtensions.count > 0 {
            instanceCreateInfo.enabledExtensionCount = UInt32(enabledExtensions.count)
            instanceCreateInfo.ppEnabledExtensionNames = unsafePointerCopy(collection: enabledExtensions.map {
                unsafePointerCopy(string: $0, holder: tempHolder)
            }, holder: tempHolder)
        }

        // create instance!
        self.physicalDevices = []

        if let cb = allocationCallbacks {
            self.allocationCallbacks = unsafePointerCopy(from: cb, holder: self.tempBufferHolder)
        }

        var instance: VkInstance?
        err = vkCreateInstance(&instanceCreateInfo, self.allocationCallbacks, &instance)
        if err != VK_SUCCESS {
            Log.err("vkCreateInstance failed: \(err)")
            return nil
        }

        self.instance = instance!

        if enabledLayers.isEmpty {
            Log.verbose("VkInstance enabled layers: None")
        } else {
            for (index, layer) in enabledLayers.enumerated() {
                Log.verbose("VkInstance enabled layer[\(index)]: \(layer)")
            }
        }
        if enabledExtensions.isEmpty {
            Log.verbose("VkInstance enabled extensions: None")
        } else {
            for (index, ext) in enabledExtensions.enumerated() {
                Log.verbose("VkInstance enabled extension[\(index)]: \(ext)")
            }
        }

        // load extensions
        self.extensionProc.load(instance: self.instance)

        if enabledExtensions.contains(VK_EXT_DEBUG_UTILS_EXTENSION_NAME) {
            var debugUtilsMessengerCreateInfo = VkDebugUtilsMessengerCreateInfoEXT()
            debugUtilsMessengerCreateInfo.sType = VK_STRUCTURE_TYPE_DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT
            debugUtilsMessengerCreateInfo.messageSeverity = UInt32(
                VK_DEBUG_UTILS_MESSAGE_SEVERITY_VERBOSE_BIT_EXT.rawValue |
                VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT.rawValue |
                VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT.rawValue |
                VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT.rawValue)

            debugUtilsMessengerCreateInfo.messageType = UInt32(
                VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT.rawValue |
                VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT.rawValue |
                VK_DEBUG_UTILS_MESSAGE_TYPE_PERFORMANCE_BIT_EXT.rawValue)

            if enabledExtensions.contains(VK_EXT_DEVICE_ADDRESS_BINDING_REPORT_EXTENSION_NAME) {
                debugUtilsMessengerCreateInfo.messageType |= UInt32(VK_DEBUG_UTILS_MESSAGE_TYPE_DEVICE_ADDRESS_BINDING_BIT_EXT.rawValue)
            }
            
            debugUtilsMessengerCreateInfo.pUserData = nil
            debugUtilsMessengerCreateInfo.pfnUserCallback = debugUtilsMessengerCallback

            err = self.extensionProc.vkCreateDebugUtilsMessengerEXT!(instance, &debugUtilsMessengerCreateInfo, self.allocationCallbacks, &self.debugMessenger)
            if err != VK_SUCCESS {
                Log.err("vkCreateDebugUtilsMessengerEXT failed: \(err)")
            }
        }

        // get physical device list
        var gpuCount: UInt32 = 0
        err = vkEnumeratePhysicalDevices(instance, &gpuCount, nil)
        if err != VK_SUCCESS {
            Log.err("vkEnumeratePhysicalDevices failed: \(err)")
        }
        if gpuCount > 0 {
            // enumerate devices
            var physicalDevices: [VkPhysicalDevice?] = .init(repeating: nil, count: Int(gpuCount))
            err = vkEnumeratePhysicalDevices(instance, &gpuCount, &physicalDevices)
            if err != VK_SUCCESS {
                Log.err("ERROR: vkEnumeratePhysicalDevices failed: \(err)")
                return nil
            }
            let minimum = self.minimumRequiredAPIVersion
            let minimumVersion = "\(VK_VERSION_MAJOR(minimum)).\(VK_VERSION_MINOR(minimum))"
            for device in physicalDevices {
                guard let device else { continue }
                var properties = VkPhysicalDeviceProperties()
                vkGetPhysicalDeviceProperties(device, &properties)
                guard properties.apiVersion >= minimum else {
                    let name = withUnsafeBytes(of: properties.deviceName) {
                        String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                    }
                    let version = properties.apiVersion
                    Log.warn("Skipping \(name): Vulkan \(VK_VERSION_MAJOR(version)).\(VK_VERSION_MINOR(version)); requires Vulkan \(minimumVersion).")
                    continue
                }
                let description = VulkanPhysicalDeviceDescription(
                    device: device, effectiveAPIVersion: min(self.targetAPIVersion, properties.apiVersion))
                self.physicalDevices.append(description)
            }
            guard !self.physicalDevices.isEmpty else {
                Log.err("No physical device supports Vulkan \(minimumVersion) or later.")
                return nil
            }
        } else {
            Log.err("No Vulkan GPU found")
            return nil
        }
        // sort deviceList order by Type/NumQueues/Memory
        self.physicalDevices.sort {
            lhs, rhs in
            if lhs.devicePriority == rhs.devicePriority {
                if lhs.numGCQueues == rhs.numGCQueues {
                    return lhs.deviceMemory > rhs.deviceMemory
                }
                return lhs.numGCQueues > rhs.numGCQueues
            }
            return lhs.devicePriority > rhs.devicePriority
        }

        for (index, device) in self.physicalDevices.enumerated() {
            Log.verbose("PhysicalDevice[\(index)]: \(device)")
        }
    }

    deinit {
        if let messenger = self.debugMessenger {
            self.extensionProc.vkDestroyDebugUtilsMessengerEXT?(self.instance, messenger, self.allocationCallbacks)
        }
        vkDestroyInstance(self.instance, self.allocationCallbacks)
    }

    func makeDevice(identifier: String? = nil,
                    requiredFeatures: GraphicsDeviceFeatures = [],
                    optionalFeatures: GraphicsDeviceFeatures = [],
                    requiredExtensions: [String] = [],
                    optionalExtensions: [String] = [],
                    pipelineCache: (any PipelineCacheStorage)? = nil) -> VulkanGraphicsDevice? {
        for device in self.physicalDevices {
            if let identifier, device.registryID != identifier { continue }
            if let vgd = VulkanGraphicsDevice(instance: self,
                                              physicalDevice: device,
                                              requiredExtensions: requiredExtensions,
                                              optionalExtensions: optionalExtensions,
                                              requiredFeatures: requiredFeatures,
                                              optionalFeatures: optionalFeatures,
                                              pipelineCache: pipelineCache) {
                return vgd
            }
        }
        return nil
    }
}
#endif //if ENABLE_VULKAN

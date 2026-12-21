# Vulkan SDK components

SwiftVVD distributes the following Vulkan 1.4.357 components. The
[LunarG SDK notice](LICENSES/Vulkan-SDK.txt) describes how the SDK components
are licensed. See also the SDK license listings for
[Linux](https://vulkan.lunarg.com/doc/view/1.4.357.1/linux/licenses.html)
and [Windows](https://vulkan.lunarg.com/doc/view/1.4.357.0/windows/licenses.html).

| Files | Component and notices |
| --- | --- |
| [include](include/) | Vulkan and video headers, utility headers, layer settings and profiles. Each header carries its own license notice. See [Apache 2.0](LICENSES/Apache-2.0.txt) and [MIT](LICENSES/Vulkan-Headers-MIT.txt). |
| [lib/Linux](lib/Linux/) | The x86_64 and aarch64 builds of `libvulkan.so.1.4.357` include the Vulkan Loader under [Apache 2.0](LICENSES/Apache-2.0.txt) and the MIT-licensed [cJSON](LICENSES/cJSON.txt) and [loader JSON support](LICENSES/loader_json.txt). |
| [lib/Win32](lib/Win32/) | The x86_64 import library `vulkan-1.lib` links to the Windows Vulkan Loader under [Apache 2.0](LICENSES/Apache-2.0.txt). The system supplies `vulkan-1.dll` at runtime. |

The SDK's `vulkan-sdk-1.4.357.0` tag provides the upstream
[header licenses](https://github.com/KhronosGroup/Vulkan-Headers/tree/vulkan-sdk-1.4.357.0/LICENSES),
[loader license](https://github.com/KhronosGroup/Vulkan-Loader/blob/vulkan-sdk-1.4.357.0/LICENSE.txt)
and the notices in
[cJSON.c](https://github.com/KhronosGroup/Vulkan-Loader/blob/vulkan-sdk-1.4.357.0/loader/cJSON.c)
and [loader_json.c](https://github.com/KhronosGroup/Vulkan-Loader/blob/vulkan-sdk-1.4.357.0/loader/loader_json.c).

# Swift-VVD

A cross-platform game engine written in Swift.

- GPGPU Library with Vulkan / Metal
- Game Physics & Audio
- Declarative UI framework similar to SwiftUI
- Tools and Utilities


> **Warning**  
> ***It is not recommended for products as it is still in a very early stage in development and many features have not been implemented yet.***

---

## Prerequisites

All platforms require [Git](https://git-scm.com/) with
[Git LFS](https://git-lfs.com/). Materialize the LFS objects before building;
they include shader binaries, fonts, and other runtime resources.

* Windows 10 (version 1903 or later) / Windows 11 x64
  * [Swift 6.4 or later](https://www.swift.org/)
  * [Vulkan SDK](https://vulkan.lunarg.com/)
    * Requires a graphics driver installed that supports Vulkan 1.3 or later.

* macOS
  * [Xcode 27 or later](https://developer.apple.com/xcode/) (Swift 6.4 or later)
  * Deployment targets: macOS 27.0, iOS 27.0, and Mac Catalyst 27.0 or later.
  * The default Apple backend is Metal; ordinary builds do not require the
    Vulkan SDK.

* Linux / WSL2
  * [Vulkan SDK](https://vulkan.lunarg.com/)
    * Requires a graphics driver installed that supports Vulkan 1.3 or later.
  * [Swift 6.4 or later](https://www.swift.org/)
  * [Wayland-1.20 or later (libwayland-dev)](https://wayland.freedesktop.org/)
  * xkbcommon development headers and library (`libxkbcommon-dev`)
  * [ICU development headers and library (libicu-dev)](https://icu.unicode.org/)

  > **Note**
  >
  > A [devcontainer and Dockerfile](.devcontainer) are provided for development.
  > Running graphical samples also requires access to a Wayland display and
  > a compatible Vulkan device from the Linux or WSL2 environment.


## Included External Libraries

- [FreeType](https://freetype.org/)
- [HarfBuzz](https://harfbuzz.github.io/)
- [jpeg](https://ijg.org/)
- [libFLAC](https://xiph.org/flac/)
- [libogg](https://xiph.org/ogg/)
- [libpng](https://github.com/glennrp/libpng)
- [libvorbis](https://xiph.org/vorbis/)
- [LZ4](https://github.com/lz4/lz4)
- [LZMA](https://www.7-zip.org/sdk.html)
- [miniaudio](https://github.com/mackron/miniaudio)
- [minimp3](https://github.com/lieff/minimp3)
- [SPIRV-Cross](https://github.com/khronosgroup/spirv-cross)
- [TinyGLTF](https://github.com/syoyo/tinygltf)
- [Vulkan Headers](https://github.com/KhronosGroup/Vulkan-Headers)
- [Wayland protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols)
- [zlib](https://github.com/madler/zlib)
- [Zstd](https://github.com/facebook/zstd)

The VUI product also bundles portable fonts and Material Design-derived SVG
symbols. SwiftSyntax is fetched as a build-time dependency, and Linux builds
use the system ICU and Wayland libraries. See
[Third-party notices](THIRD_PARTY_NOTICES.md) for the in-tree license and
provenance locations.

---

## Build and test

Clone with Git LFS enabled and materialize all LFS objects before building:

```sh
git lfs pull
swift build -c release --target VVD
swift build -c release --target VUI
swift build -c release --target VGame
swift build -c release --product VEditor
swift test
swift test -c release
```

`VVD`, `VUI`, and `VGame` are library products. `UIDemo`, `VEditor`,
`TestApp1`, and `RenderTest` are executable targets. Start with the
[UI Demo](#ui-demo) for a small VUI application. Build the other samples
with `swift build -c release --product TestApp1` or
`swift build -c release --product RenderTest`. Separate dynamic-library
manifests and their release commands are documented in
[SharedLibraries/README.md](SharedLibraries/README.md).

VUI includes [prebuilt data](Sources/VUI/Resources/Data) and the
[sources and generator](Sources/VUI/Resources/DataSource/README.md) for those files.

Run `swift run VEditor` and select **Main.scene** in Project Explorer to
open the 3D viewport. Right-drag to orbit the camera, middle-drag to pan,
and scroll to zoom. **Reset View** restores the initial camera above the
10 × 10 grid. On a touch screen, drag with one finger to orbit or use two
fingers to pan and pinch. Other sample files open in the text preview.
The workspace uses sample data. Project loading, object editing, and build
execution are still in development.

`Sources/VEditor/Core` owns the UI-independent editor models, services,
camera and renderer. `Sources/VEditor/UI` hosts the VUI workspace and calls
Core or the engine's public API. Core code must not import or depend on VUI.

Platform success is established per host and SDK; a successful macOS or Apple
cross-build does not imply a Windows or Linux runtime pass. Use the native
toolchain and prerequisites listed above for each platform.

---

## Samples

### UI Demo

Build and run the interactive VUI samples from the package directory.

```sh
swift build --product UIDemo
swift run UIDemo
```

The [entry point](Sources/UIDemo/UIDemo.swift) puts three examples in a
`TabView`. Each window keeps its own state in memory as you switch tabs.

- [**Controls**](Sources/UIDemo/Controls.swift) opens a pattern editor.
  Select a wave, arch or ramp, then adjust the height, bar count, spacing,
  color and roundness. The controls edit one `@State` value through bindings.
  **Reset** restores the original pattern.
- [**Packing List**](Sources/UIDemo/PackingList.swift) combines controls in
  a small app. Press Return or choose **Add**, click a row to mark it packed,
  hide completed items or remove a row with the trash button. Stable IDs
  let `ForEach` track the rows as they move. Each row and its divider share
  an asymmetric transition.
- [**Settings**](Sources/UIDemo/DemoSettings.swift) switches the whole window
  between light and dark and lets you compare changes with and without
  animation. The form reads the current color scheme and display scale from
  the environment. You can also open this tab with **Settings…** in the app menu.

UIDemo depends only on `VUI`. For a smaller starting point, replace the
sample entry point with this one to run just the packing list.

```swift
import VUI

@main
struct UIDemo: App {
    var body: some Scene {
        WindowGroup("UI Demo") {
            PackingList()
        }
    }
}
```

The full example sets the initial window size and draws on demand. Run
`swift run TestApp1` for more detailed control, gesture and animation tests.

### The UI Framework

VUI is a SwiftUI-style declarative UI framework for games, game editors, and
cross-platform applications, built on VVD's Metal and Vulkan backends.

![SwiftVVD_UI](https://github.com/user-attachments/assets/d6cecf08-5f82-4cec-b509-7e5965394624)
<img width="797" alt="SwiftVVD_UI_Mac" src="https://github.com/user-attachments/assets/a19a6c70-a2fa-4727-ace1-1c0696c7f615" />

### A very simple glTF viewer

`RenderTest` loads glTF resources with TinyGLTF's C API and renders through VVD's
Metal or Vulkan backend.

<img width="671" alt="simple glTF" src="https://github.com/user-attachments/assets/0d4571af-0b94-41fb-a611-18de87e0add1" />


:construction_worker:  `We still have a long way to go.` 

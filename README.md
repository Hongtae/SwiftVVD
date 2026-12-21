# Swift-VVD

A cross-platform game engine written in Swift.

- GPGPU Library with Vulkan / Metal
- Game Physics & Audio
- Declarative UI framework similar to SwiftUI
- Tools and Utilities

> [!WARNING]
> SwiftVVD is in early development. Many features are incomplete, and we
> do not recommend it for production use yet.

---

## Quick start

Install the [prerequisites](#prerequisites) for your platform and clone this
repository with Git LFS enabled. Run these commands from the repository root
to build and launch the [UI Demo](#ui-demo).

```sh
git lfs pull
swift run UIDemo
```

Try adjusting the wave in **Controls**, then switch to **Settings** to
enable dark mode.

## Prerequisites

All platforms require [Git](https://git-scm.com/) with
[Git LFS](https://git-lfs.com/). Run `git lfs pull` before building to fetch
shader binaries, fonts, and other runtime resources.

* Windows 10 (version 1903 or later) / Windows 11 x64
  * Install the Visual Studio C++ build tools for x64 and the Windows SDK
    before installing [Swift 6.4 or later for Windows](https://www.swift.org/install/windows/).
  * [Vulkan SDK](https://vulkan.lunarg.com/)
    and a graphics driver that supports Vulkan 1.4 or later.

* macOS
  * [Xcode 27 or later](https://developer.apple.com/xcode/) (Swift 6.4 or later)
  * Minimum deployment targets are macOS 27.0, iOS 27.0, and Mac Catalyst 27.0.
  * Apple platforms use Metal by default. Ordinary builds do not require the
    Vulkan SDK.

* Linux / WSL2
  * [Swift 6.4 or later for Linux](https://www.swift.org/install/linux/)
  * [Vulkan SDK](https://vulkan.lunarg.com/)
    and a graphics driver that supports Vulkan 1.4 or later.
  * [Wayland](https://wayland.freedesktop.org/) development headers and library
    version 1.22 or later (`libwayland-dev`)
  * xkbcommon development headers and library (`libxkbcommon-dev`)
  * [ICU](https://icu.unicode.org/) development headers and library (`libicu-dev`)

  > **Note**
  >
  > The [devcontainer](.devcontainer) uses a [Dockerfile](.devcontainer/Dockerfile)
  > that downloads the x86_64 Vulkan SDK.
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

### Release builds

Run the command for the library or executable you want. SwiftPM builds its
dependencies automatically.

```sh
swift build -c release --target VVD
swift build -c release --target VUI
swift build -c release --target VGame
swift build -c release --product VEditor
swift build -c release --product UIDemo
swift build -c release --product TestApp1
swift build -c release --product RenderTest
```

`VVD`, `VUI`, and `VGame` are library products. See
[SharedLibraries/README.md](SharedLibraries/README.md) for the separate
dynamic-library builds.

VUI includes [prebuilt data](Sources/VUI/Resources/Data) and the
[sources and generator](Sources/VUI/Resources/DataSource/README.md) for those files.

### Using SwiftVVD in another Swift package

Keep the entire checkout, including [SupportPackages](SupportPackages).
The [root package](Package.swift) uses local dependencies such as `VVDSupport`.
SwiftPM 6.4 rejects these dependencies when another package selects SwiftVVD
by Git branch, revision, or version tag. See
[SwiftPM issue #9258](https://github.com/swiftlang/swift-package-manager/issues/9258).

For a macOS app, place the app package and the `SwiftVVD` checkout in the
same parent directory. Configure the app's `Package.swift` to use the local checkout.

- Set the deployment target to macOS 27 or later.
- Add `.package(path: "../SwiftVVD")` to the package dependencies.
- Add `.product(name: "VUI", package: "SwiftVVD")` to the app target's dependencies.

SwiftPM builds VVD and the supporting libraries through VUI.

### Tests

The full Swift test suite includes rendering tests that require a working
Metal or Vulkan device. Run each configuration on the platform you intend
to test.

```sh
swift test
swift test -c release
```

The generator tests use Python 3.9 or later. The
[data tools](Sources/VUI/Resources/DataSource/README.md) also need Clang
or a compatible C compiler.

```sh
python3 -B -m unittest discover -s Tests/DataTools
python3 -B -m unittest discover -s Tests/ShaderTools
```

---

## Samples

### UI Demo

The same Swift code runs on macOS with Metal and Windows with Vulkan.

<p align="center">
  <img width="42%" alt="UIDemo on macOS showing Controls in light mode" src="https://github.com/user-attachments/assets/37cf9696-9a52-4ddc-8e5a-1ed2070fb398" />
  &nbsp;
  <img width="42%" alt="UIDemo on Windows 11 showing Packing List in dark mode" src="https://github.com/user-attachments/assets/f419e604-9702-4ade-ad7a-434a9f0b1817" />
</p>

<details>
<summary>See Controls on Windows and Packing List on macOS</summary>

<p align="center">
  <img width="42%" alt="UIDemo on Windows 11 showing Controls in light mode" src="https://github.com/user-attachments/assets/af91f8c3-98c8-4f09-ab2e-59380eea81e0" />
  &nbsp;
  <img width="42%" alt="UIDemo on macOS showing Packing List in dark mode" src="https://github.com/user-attachments/assets/13db53fd-6fe1-4fc4-b270-8c311e61f21d" />
</p>

</details>

<br>

Run `swift run UIDemo` from the repository root. The
[entry point](Sources/UIDemo/UIDemo.swift) puts three examples in a `TabView`.
Each window keeps its own state in memory as you switch tabs.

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

UIDemo depends directly on `VUI`, which uses `VVD` for rendering. To run
just the packing list, keep [PackingList.swift](Sources/UIDemo/PackingList.swift)
and replace the contents of [UIDemo.swift](Sources/UIDemo/UIDemo.swift)
with this entry point.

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

### VUI in action

VUI is a declarative UI framework with a SwiftUI-style API for games,
editors, and cross-platform apps. It renders through VVD using Metal or Vulkan.

**The same Swift source code produces the same layout and controls on
Windows and macOS.** Both captures show the source for `ContentView`
alongside the running app.

In the Windows recording, each click increments an `@State` counter and
VUI updates the button label. A custom `ButtonStyle` uses `isPressed` to
darken the button while it is pressed.

*VUI was called `XGUI` when these captures were made. Use `import VUI` in new code.*

<p align="center">
  <img width="738" alt="Windows recording of the Swift source and a live counter increasing with each button click" src="https://github.com/user-attachments/assets/d6cecf08-5f82-4cec-b509-7e5965394624" />
</p>

<details>
<summary>See the same Swift code running on macOS</summary>

<p align="center">
  <img width="797" alt="The same ContentView source code and counter window on macOS" src="https://github.com/user-attachments/assets/a19a6c70-a2fa-4727-ace1-1c0696c7f615" />
</p>

</details>

### VEditor

Run `swift run -c release VEditor`. In Project Explorer, select **Main.scene**
to explore a 10 × 10 grid or **Duck.mesh** to inspect the textured glTF duck.
Both previews let you move the camera around a stationary subject.
In **Duck.mesh**, open the **Lit** menu next to **Perspective** and choose
**Unlit** to inspect the original texture without lighting.
**Reset View** restores the initial camera and keeps the selected shading mode.

- With a mouse, right-drag to orbit, middle-drag to pan, and scroll to zoom.
  Viewport navigation on Wayland currently requires a mouse.
- The Win32 and UIKit backends also support touch input. Drag with one finger
  to orbit, drag with two fingers to pan, or pinch to zoom.

Open **Settings…** from the application menu to adjust the content scale,
switch between **On Demand** and **Continuous** rendering, or try dark mode
and vector fonts. You can also choose popups or overlays separately for VUI
dialogs and menus. These settings reset when you close the editor window.

Try **File → Open File...** or **File → Open Folder...**. With **File Picker**
set to **Automatic** (the default), VEditor uses the system dialog on macOS
and Windows and the VUI picker elsewhere. Choose **VUI** in **Settings…** to
use the built-in picker on any platform. The **Log** pane shows validation
messages as you browse. Confirming a selection logs the path without loading
a project or importing assets.

The workspace uses sample data. Select a source or shader file in Project
Explorer to preview its text. Object editing and build execution are still
in development.

`Sources/VEditor/Core` owns the UI-independent editor models, services,
camera and renderer. `Sources/VEditor/UI` hosts the VUI workspace and calls
Core or the engine's public API. Core code must not import or depend on VUI.

### A very simple glTF viewer

Run `swift run RenderTest` to see a textured glTF duck rotate in a standalone
window. `RenderTest` loads its own model and shaders and manages the window
and render loop through VVD.

<img width="671" alt="simple glTF" src="https://github.com/user-attachments/assets/0d4571af-0b94-41fb-a611-18de87e0add1" />


:construction_worker:  `We still have a long way to go.` 

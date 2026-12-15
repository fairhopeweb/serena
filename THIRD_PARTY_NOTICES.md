# Third-party notices

Serena's [Apache License 2.0](LICENSE) covers Serena's own code. The components below carry
separate notices. Use the versions and traits in your build to decide which texts to include
in your distribution. Copy the applicable texts, not just the links in this index.

## Native libraries and headers

[Package.swift](Package.swift) selects static libraries by platform and trait. The versions
below are bundled in [deps-2026.12.3](https://github.com/vercel-labs/serena/releases/tag/deps-2026.12.3). Check the `info.json` in
each resolved artifact bundle if you use a different release.

| Component | SwiftPM trait | License and notices |
| --- | --- | --- |
| [SDL3 `release-3.4.22`](https://github.com/libsdl-org/SDL/tree/release-3.4.22) | `BundledSDL3` | [zlib](docs/licenses/SDL3-LICENSE.txt), [header notices](docs/licenses/SDL3-HEADER-NOTICES.txt) |
| [accesskit-c `0.23.2`](https://github.com/AccessKit/accesskit-c/tree/0.23.2) | `BundledAccessKit` | [MIT](docs/licenses/ACCESSKIT-MIT.txt) or [Apache-2.0](LICENSE), [authors](docs/licenses/ACCESSKIT-AUTHORS.txt), [Chromium BSD notice](docs/licenses/ACCESSKIT-CHROMIUM.txt) |
| [wgpu-native `v29.0.1.1`](https://github.com/gfx-rs/wgpu-native/tree/v29.0.1.1) | `BundledWGPU` | [MIT](docs/licenses/WGPU-NATIVE-MIT.txt) or [Apache-2.0](LICENSE) |

If you redistribute headers, retain their notices:

- The SDL3 artifact includes declarations from Khronos, Mesa, and HIDAPI. See the header
  notices above for their attributions and the notice for Mark Callow's `SDL_vulkan.h`.
- The AccessKit artifact's `accesskit.h` carries the same MIT or Apache-2.0 choice as the
  library. Keep the Chromium notice for Chromium-derived portions of AccessKit.
- [`wgpu.h`](Sources/CWebGPU/include/webgpu/wgpu.h) comes from wgpu-native.
  [`webgpu.h`](Sources/CWebGPU/include/webgpu/webgpu.h) comes from
  [webgpu-headers `673658bc`](https://github.com/webgpu-native/webgpu-headers/tree/673658bc2bd70ec39fc55ebe6bb0173cf6d0a603)
  and carries its own [BSD-3-Clause license](docs/licenses/WEBGPU-HEADERS-BSD.txt).
  Copyright 2019-2023 WebGPU-Native developers.

These are the top-level native library notices. Check the dependencies compiled into each
platform archive, including Rust crates, before redistributing it.

## Shader sources

The WGSL shaders in [SerenaGPU](Sources/SerenaGPU) incorporate code from
[Rune](https://github.com/anomalyco/rune), copyright 2026 Anomaly.
Retain the [Rune MIT notice](docs/licenses/RUNE-MIT.txt) with distributions.

## Unicode and text shaping

SerenaText includes generated bidirectional data and test vectors from Unicode 17.0.0.
Retain the [Unicode License v3](docs/licenses/UNICODE-LICENSE.txt) with these data files.
See the [generation record](research/22-bidi.md) for the inputs and checksums.

The opt-in [static shaping checks](research/22-harfbuzz.md) stage HarfBuzz 15.2.0 and Noto
font fixtures locally. The staged bundle includes `licenses/HarfBuzz.txt` and
`licenses/Microsoft-USE.txt`. Keep those notices with any distribution that links this build.
The Noto fixtures are test inputs, not app resources. Their license is in the input cache.

## Embedded fonts and icons

`CSerenaFonts` embeds the regular and bold faces of both families. Each license includes
its own copyright notice.

- [Geist and Geist Mono variable font fixtures](Examples/SerenaHubReference/Geist/OFL.txt), SIL Open Font
  License 1.1. Copyright 2026 The Geist Project Authors.
- [Inter v4.1](Sources/CSerenaFonts/fonts/Inter-LICENSE.txt), SIL Open Font License 1.1.
  Copyright (c) 2016 The Inter Project Authors.
- [JetBrains Mono v2.304](Sources/CSerenaFonts/fonts/JetBrainsMono-OFL.txt), SIL Open Font
  License 1.1. Copyright 2020 The JetBrains Mono Project Authors.

`SerenaStarterSymbolPack` includes icons from Lucide 1.89.0. Copyright (c) 2026 Lucide Icons
and Contributors. The [Lucide license](docs/licenses/LUCIDE-LICENSE.txt) includes the ISC
notice and the MIT notice for Feather-derived icons, Copyright (c) 2013-present Cole Bemis.

## Swift packages and runtime

The [root package](Package.swift), [examples](Examples/Package.swift), and
[macros](Macros/Package.swift) resolve dependencies separately. Check each build's
`Package.resolved` and the products you link. A build-time dependency such as `swift-syntax`
for the macro plugin need not be part of an app's runtime.

| Package | License | Additional notices |
| --- | --- | --- |
| `swift-configuration` | [Apache-2.0](LICENSE) | [Swift Configuration](docs/licenses/SWIFT-CONFIGURATION-NOTICE.txt) |
| `swift-log` | [Apache-2.0](LICENSE) | [Swift Log](docs/licenses/SWIFT-LOG-NOTICE.txt) |
| `swift-nio` | [Apache-2.0](LICENSE) | [SwiftNIO](docs/licenses/SWIFT-NIO-NOTICE.txt), [uSHET `cpp_magic.h` (MIT)](docs/licenses/USHET-LICENSE.txt) |
| `swift-service-lifecycle` | [Apache-2.0](LICENSE) | [Swift Service Lifecycle](docs/licenses/SWIFT-SERVICE-LIFECYCLE-NOTICE.txt) |
| `swift-subprocess` | [Apache-2.0](LICENSE) in the package's root `LICENSE` | In 1.0.2, source file headers also cite the [Runtime Library Exception](docs/licenses/SWIFT-LICENSE.txt), which the root `LICENSE` doesn't include. |
| `swift-argument-parser`, `swift-async-algorithms`, `swift-atomics`, `swift-collections`, `swift-syntax`, `swift-system` | [Apache-2.0 with Runtime Library Exception](docs/licenses/SWIFT-LICENSE.txt) | |

For Swift 6.4.3, see the [Swift license and Runtime Library Exception](docs/licenses/SWIFT-LICENSE.txt)
for the Swift runtime, Swift Foundation, and Swift Corelibs Dispatch (including BlocksRuntime).
See also the [Swift Foundation notices](docs/licenses/SWIFT-FOUNDATION-NOTICE.txt). Check the
licenses and notices in the toolchain you use for any runtime code you package, whether
statically linked or bundled as shared libraries.

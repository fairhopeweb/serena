# Contributing to Serena

For suspected vulnerabilities, follow the [private reporting instructions](SECURITY.md).
For other bugs and feature requests, search existing issues first. If you're proposing a public
API change, describe the use case and show how you'd call the API before starting a large patch.

## Make a change

1. Fork the repository, clone your fork, and create a branch from `main`.
2. Use Swift 6.4.4. With Swiftly, run `swiftly install 6.4.4`, then `swift --version` from
   the repository root to check the [toolchain pin](.swift-version). Xcode 27.3 includes
   Swift 6.4.4. The macOS deployment target is 27.0.
3. Find the relevant module in the [architecture map](ARCHITECTURE.md). Follow the
   [engineering guidelines](AGENTS.md) for platform boundaries, actor isolation, and memory safety.
4. Add a Swift Testing case for behavior changes. For a bug fix, verify that the test fails without
   the fix and passes with it. To test a view without opening a window, see
   [testing and visual verification](Sources/Serena/Serena.docc/TestingAndVerification.md).

Serena is pre-1.0. When changing an API, update all callers in `Sources/`, `Examples/`, and `Tests/`
and the [DocC guides](Sources/Serena/Serena.docc/Serena.md) in the same pull request. Don't add
compatibility shims.

## Check your work

Run these checks from the repository root for code changes:

```sh
swift format lint --strict --recursive Sources Tests Examples Plugins Macros Package.swift
swift build
swift test
```

Choose additional checks based on what changed:

- Public APIs or example apps: `swift build --package-path Examples` and
  `swift test --package-path Examples`. The examples use Serena as an external consumer.
- Macros: `swift test --package-path Macros`.
- DocC guides or public symbols: `bash scripts/build-docs.sh --strict`.
- For rendering changes, `SERENA_REQUIRE_GPU=1 swift test` requires an adapter. See the
  [GPU guide](Sources/Serena/Serena.docc/MetalAndGPUBackends.md) for macOS parity tests.
- For native dependency changes, check the default build and the
  [headless build without native downloads](Sources/Serena/Serena.docc/PackagingAndDistribution.md).
  The package manifest and the archives in Serena's release must agree on SHA-256 checksums.

## Preview the website

Edit the [homepage](docs/home/index.html) and [stylesheet](docs/home/style.css) in a Git
checkout. The build fills in the DocC base path and pins source links to the current commit.
To preview the complete site locally with Swift 6.4.4 and Python 3, run

```sh
bash scripts/build-docs.sh --strict --vercel-prebuilt
python3 -m http.server 8000 --bind 127.0.0.1 --directory .vercel/output/static
```

Open [the homepage](http://127.0.0.1:8000/), follow **Get started**, and switch examples with
the arrow keys. To update a capture, run the command shown alongside it and put the PNG in
[`docs/assets/`](docs/assets/) under the filename used by the page. Check the Swift excerpt
and its line numbers with `swift test --filter DocsVerificationTests`.

## Open a pull request

Push your branch to your fork and open a pull request against `main`. Explain the user-visible
change, link any related issue, and list the checks you ran and any you couldn't run. For visual
changes, include before and after screenshots with the same window size and theme.

[Section 5 of the Apache License 2.0](LICENSE#L130-L136) covers contributions you intentionally
submit for inclusion in Serena.

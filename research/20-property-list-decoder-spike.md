# Doc 20 D3 — XML property lists on Linux

`Tests/SerenaSpikeTests/Runtime/PropertyListDecoderSpikeTests.swift` passed all three tests in
`swift:6.4` (Swift 6.4.3, `aarch64-unknown-linux-gnu`). Run the exact source without the
application dependency graph:

```sh
docker run --rm -i swift:6.4 sh -ec '
  swift --version
  mkdir /tmp/Probe; cd /tmp/Probe
  swift package init --type library
  dd of=Tests/ProbeTests/ProbeTests.swift status=none
  swift test -j 1 --filter PropertyListDecoderSpikeTests
' < Tests/SerenaSpikeTests/Runtime/PropertyListDecoderSpikeTests.swift
```

`FoundationEssentials.PropertyListDecoder` handles typed dictionaries, arrays, escaped text,
CDATA and booleans, but accepts content after `</plist>`, `&#1;` and `<true></true>`.
It rejects inline comments in string text and decodes both `<real>7.0</real>` and
`<integer>7</integer>` as `Int(7)`. The CLI needs complete-document validation, explicit
`<true/>` sandbox entitlements, and lossless scalar tags when merging arbitrary keys.
Keep `XMLPlistParser` for this contract; `PackagePropertyListTests` and
`Phase44ArchiveAndMacRegressions` exercise the CLI behavior.

@_exported public import SerenaUI

/// Synthesizes a private `EnvironmentKey` or `AppStorageKey` and typed subscript accessors for a
/// stored property inside an extension of `EnvironmentValues` or `AppStorageValues`.
@attached(accessor)
@attached(peer, names: prefixed(__Key_))
public macro Entry() = #externalMacro(module: "SerenaMacrosPlugin", type: "EntryMacro")

/// Synthesizes a private `AppStorageKey` with an explicit persistent storage key and typed
/// subscript accessors for a stored property inside an extension of `AppStorageValues`.
@attached(accessor)
@attached(peer, names: prefixed(__Key_))
public macro Entry(_ key: StaticString) =
  #externalMacro(
    module: "SerenaMacrosPlugin",
    type: "EntryMacro"
  )

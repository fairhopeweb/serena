# Editing shortcuts on macOS

A single Command-V in a desktop text editor reaches both SDL's keyboard stream and
AppKit's Edit menu. The SDL event carries the key state, modifiers, repeat flag and
input order. A focused Serena editor uses that event for keyboard editing.

The menu driver scopes key-equivalent dispatch to the synchronous call to
`NSMenu.performKeyEquivalent(with:)`. The root menu can look up a nested
item directly. The whole menu hierarchy shares one dispatch scope and restores the
caller's scope on return. Shifted ASCII letters use uppercase menu equivalents.
AppKit responders get first refusal. When no responder handles the action, the driver
leaves a matching standard editing key to SDL. A direct menu action, including an
accessibility activation, still produces an editing command. The effective shortcut
determines routing. Shift-Command-V still performs paste, and Command-Y performs redo.
A shortcut outside the editor's bindings needs a menu command. Custom items keep their
own handlers.

## Verification

Run on a Mac with a window session.

```sh
swift test --filter 'MacMenuSpikeTests|DesktopMenuTests|SDL3EventTranslatorTests'
```

`MacMenuSpikeTests.editingKeysHaveOneOwner` installs a real AppKit menu in an
isolated process. For undo, redo, cut, copy, paste and select all, it invokes two
key equivalents and verifies that the menu event queue stays empty. Two direct
actions must each enqueue one event. The test also checks a custom command, a
native responder, both edit aliases and a custom paste binding. `DesktopMenuTests.focusAndEditing`
checks delivery of menu commands to the focused editor.

For an interactive check, focus a plain `TextEditor`. Paste a short string, then
paste it twice in quick succession. Expect three copies. Choose Paste directly
from Edit and expect a fourth. Confirm that undo, redo and editing inside native
child views each perform a single action.

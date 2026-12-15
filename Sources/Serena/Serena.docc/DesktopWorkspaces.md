# Desktop workspaces

Keep editing state in a tab, open a single Settings window and share a chart selection.

## Choose what survives a tab switch

`TabView` normally mounts the selected page. Use `.keepAlive` for an editor, terminal or
document whose local state should survive selection changes. Give each tab a stable value.
This costs memory for every mounted page. Hidden pages keep their scroll positions and
native resources while leaving the focus order, hit testing and accessibility tree.
Use `.tabBarGlass(.regular.interactive(), floating: true)` to place the controls over a
native child. In a reorder handler, the destination is a boundary in the original array.
Adjust it after removing a source that precedes the destination.

Use `VSplitView` for a draggable divider above a console and `.inspector(isPresented:)`
for optional trailing content. A `SidebarOutline` takes an optional selection and a set
of expanded IDs. Folding an ancestor leaves a stand-in for the active descendant. Choose
IDs unique across the tree.

## Give each window a role

```swift
import Serena

@main
struct Workbench: App {
  var body: some Scene {
    Window("Workspace", id: "workspace", width: 1080, height: 780) {
      Text("Select a document")
    }
    .keepAliveWhenAllWindowsClosed()
    Settings { Text("Workspace preferences") }
  }
}
```

On macOS, the app stays in the Dock after the last window closes. Reopening it restores
the launch window. Command-comma opens the singleton Settings scene. Escape ends an edit
before dismissing Settings and respects attached sheets. A `CommandGroup` inserted
`before:` or `after:` a menu position preserves that group's standard commands.
`replacing:` gives the app control of the whole group.

Read `@Environment(\.windowController)` in a mounted view for geometry and window
operations. Frames use logical points with a top-left origin. `pointerScreenFrame` includes
the menu bar. Use `pointerScreenVisibleFrame` for a panel that must stay clear of it.
An `OverlayPanel` with an `ownerWindowID` closes with its owner. Use
`.attachToParentWindow(id:)` when the panel should also move with the parent. React to
`onResignKey` on the app actor. Host commands enter the native event queue, so a successful
context-menu request only indicates that the presenter accepted the request.

## Share a chart selection

Add the `SerenaCharts` product and import it in the chart file. Pass the same
`@State` binding to `.chartXSelection` on each chart. The charts share a value in the
domain, so they may have different plot widths. A custom overlay receives a
`ChartProxy`. Subtract the plot origin before converting a pointer position to a value.
Supply label formatters to the axes to choose the time zone, precision and language.

## Prepare an image for upload

Add the `SerenaImage` product and use the upright original dimensions for aspect ratio
and metadata. A thumbnail with a bounded short edge may still be wide. Bound the long
edge when the receiving service limits both dimensions.

```swift
import SerenaImage

func upload(_ bytes: [UInt8]) throws -> [UInt8]? {
  for edge in [8000, 2560, 1280] {
    let image = try ImageDecoder.decodeBounded(data: bytes, sizing: .maxLongEdge(edge))
    let jpeg = try JPEGCodec.encode(image.framebuffer, quality: 0.88)
    if jpeg.count <= 3 * 1024 * 1024 { return jpeg }
  }
  return nil
}
```

The encoder composites transparent pixels onto white by default. Pick another matte
with `backgroundColor`. Keep decoding and compression off the app actor.

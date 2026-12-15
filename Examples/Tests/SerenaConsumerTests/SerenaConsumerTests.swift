import Serena
import Testing

private struct Diagonal: Shape {
  func path(in rect: LayoutRect) -> Path {
    Path { path in
      path.move(to: SIMD2(rect.x, rect.y))
      path.addLine(to: SIMD2(rect.x + rect.width, rect.y + rect.height))
    }
  }

  func canvasPrimitives(
    in size: SIMD2<Float>, fill _: Color, stroke: Color, lineWidth: Float
  ) -> [CanvasPrimitive] {
    [.line(from: .zero, to: size, width: lineWidth, color: stroke)]
  }
}

private final class SurfaceDriver: NativeSurfaceDriver {
  let backendName = "consumer"
  let isAvailable = true
  let destroyed: Confirmation

  init(destroyed: Confirmation) {
    self.destroyed = destroyed
  }

  func createSurface(
    parentWindow: NativeSurfaceHandle?
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    guard let parentWindow else { throw .invalidHandle }
    return EmbeddedSurfaceHandle(rawValue: UInt64(parentWindow.bitPattern))
  }

  func updatePlacement(_ placement: NativeSurfacePlacement, for handle: EmbeddedSurfaceHandle) {
    #expect(placement.isEffectivelyVisible)
    #expect(handle.isValid)
  }

  func captureSnapshot(
    for _: EmbeddedSurfaceHandle, maxWidth _: Int, maxHeight _: Int
  ) async -> NativeSurfaceSnapshot? { nil }

  func destroySurface(_ handle: EmbeddedSurfaceHandle) {
    #expect(handle == EmbeddedSurfaceHandle(rawValue: 42))
    destroyed()
  }
}

private struct PreviewSurface: NativeSurfaceRepresentable {
  let driver: any NativeSurfaceDriver

  func surfaceDriver(in _: EnvironmentValues) -> any NativeSurfaceDriver { driver }

  func makeSurface(
    context: NativeSurfaceContext
  ) throws(NativeSurfaceError) -> EmbeddedSurfaceHandle {
    try context.driver.createSurface(parentWindow: context.parentWindow)
  }

  func updateSurface(_ handle: EmbeddedSurfaceHandle, context: NativeSurfaceContext) {
    let placement = NativeSurfacePlacement(
      id: context.surfaceID, rect: LayoutRect(x: 0, y: 0, width: 80, height: 60)
    )
    context.driver.updatePlacement(placement, for: handle)
  }
}

@Suite
struct SerenaConsumerTests {
  @Test
  func customShape() {
    let shape = Diagonal()
    let _: StyledShapeView<Diagonal> = shape.stroke(Color.black, lineWidth: 2)
    let primitives: [CanvasPrimitive] = shape.canvasPrimitives(
      in: SIMD2(20, 10), fill: .clear, stroke: .black, lineWidth: 2
    )
    #expect(primitives == [.line(from: .zero, to: SIMD2(20, 10), width: 2, color: .black)])
  }

  @Test @AppActor
  func nativeSurfaceLifecycle() async throws {
    try await confirmation("Default dismantle destroys the created surface once") { destroyed in
      let surface = PreviewSurface(driver: SurfaceDriver(destroyed: destroyed))
      let _: NativeSurfaceView = surface.body
      let environment = EnvironmentValues()
      let driver = surface.surfaceDriver(in: environment)
      let context = NativeSurfaceContext(
        surfaceID: .next(), parentWindow: NativeSurfaceHandle(bitPattern: 42),
        environment: environment, driver: driver
      )
      let handle = try surface.makeSurface(context: context)
      #expect(handle == EmbeddedSurfaceHandle(rawValue: 42))
      surface.updateSurface(handle, context: context)
      PreviewSurface.dismantleSurface(
        handle, coordinator: surface.makeCoordinator(), driver: driver
      )
    }
  }

  @Test @AppActor
  func keyboardAndShortcutCallbacks() {
    let key: KeyCode = .k
    let modifiers: KeyModifiers = [.meta, .shift]
    let chord = GlobalShortcut(key: key, modifiers: modifiers)
    let center: GlobalShortcutCenter = EnvironmentValues().globalShortcuts
    let conflict: GlobalShortcutConflict? = center.checkConflict(for: chord)
    #expect(conflict == nil)
    let side: ModifierKeySide = .rightShift
    let mode: GlobalModifierTriggerMode = .doubleTap
    let trigger = GlobalModifierTrigger(side: side, mode: mode)
    let id = "consumer-double-shift"
    center.registerModifier(id: id, trigger: trigger) { (_: GlobalShortcutEvent) in }
    defer { center.unregister(id: id) }
    let matches: @AppActor (KeyEvent) -> Bool = { event in
      event.code == chord.key && event.modifiers == chord.modifiers
    }
    _ = Text("Find").onKeyDown(matches)
    #expect(matches(KeyEvent(code: key, modifiers: modifiers)))
    #expect(!matches(KeyEvent(code: key)))
  }

  @Test @AppActor
  func pointerAndScrollInput() {
    let button: PointerButton = .primary
    let phase: PointerPhase = .down
    let pointer = PointerEvent(position: SIMD2(10, 20), button: button, phase: phase)
    let cursor: CursorStyle = .pointer
    var pressed: PointerButton?
    let handle: @AppActor (PointerEvent, LayoutRect) -> Void = { event, _ in
      if event.phase == .down { pressed = event.button }
    }
    _ = Text("Click").cursor(cursor).onPointerEvent(handle)
    handle(pointer, LayoutRect(x: 0, y: 0, width: 40, height: 30))
    #expect(pressed == button)
    let gesturePhase: GestureInputPhase = .began
    #expect(gesturePhase != .cancelled)
    let scrollPhase: ScrollInputPhase = .changed
    let momentum: ScrollMomentumPhase = .began
    let scroll = ScrollEvent(
      position: pointer.position, delta: SIMD2(0, 4), phase: scrollPhase, momentumPhase: momentum
    )
    #expect(scroll.position == SIMD2(10, 20))
    #expect(scroll.momentumPhase == .began)
  }

  @Test @AppActor
  func textFieldSelection() {
    let selected = TextSelection(anchor: 5, head: 3)
    let edit = TextEdit(text: "café", selection: selected)
    let controller = TextFieldController(edit: edit)
    let primary: TextSelection = controller.selection
    let selections: [TextSelection] = controller.selections
    #expect(primary == selected)
    #expect(selections == [selected])
    #expect(controller.edit.selectedText == "é")

    let command: EditCommand = .insertText("e")
    controller.apply(command)
    #expect(controller.text == "cafe")
    #expect(controller.selection == .caret(4))
  }
}

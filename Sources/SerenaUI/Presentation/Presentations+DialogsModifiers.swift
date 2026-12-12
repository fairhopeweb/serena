internal import SerenaRuntime

// MARK: - View.alert Overloads

extension View {
  /// Presents a modal alert with custom `actions` and `message` whenever `isPresented` is `true`.
  public func alert<Actions: View, Message: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor () -> Actions,
    @ViewBuilder message: @escaping @AppActor () -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .alert,
      isPresented: isPresented,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal alert with custom `actions` and no message body.
  public func alert<Actions: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor () -> Actions
  ) -> some View {
    alert(
      title,
      isPresented: isPresented,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { EmptyView() }
    )
  }

  /// Presents a modal alert with a default `OK` dismissal button.
  public func alert(
    _ title: String,
    isPresented: Binding<Bool>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    alert(
      title,
      isPresented: isPresented,
      fileID: fileID,
      line: line,
      column: column,
      actions: { Button("OK") {} },
      message: { EmptyView() }
    )
  }

  /// Presents a modal alert using `data` whenever `isPresented` is `true` and `data` is non-`nil`.
  public func alert<T: Sendable, Actions: View, Message: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    presenting data: T?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (T) -> Actions,
    @ViewBuilder message: @escaping @AppActor (T) -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .alert,
      isPresented: isPresented,
      presenting: data,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal alert using `data` with custom `actions` and no message body.
  public func alert<T: Sendable, Actions: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    presenting data: T?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (T) -> Actions
  ) -> some View {
    alert(
      title,
      isPresented: isPresented,
      presenting: data,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { _ in EmptyView() }
    )
  }

  /// Presents a modal alert backed by an optional `Identifiable` item binding.
  public func alert<Item: Identifiable & Sendable, Actions: View, Message: View>(
    _ title: String,
    item: Binding<Item?>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (Item) -> Actions,
    @ViewBuilder message: @escaping @AppActor (Item) -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .alert,
      item: item,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal alert backed by an optional `Identifiable` item binding with no message body.
  public func alert<Item: Identifiable & Sendable, Actions: View>(
    _ title: String,
    item: Binding<Item?>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (Item) -> Actions
  ) -> some View {
    alert(
      title,
      item: item,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { _ in EmptyView() }
    )
  }

  /// Presents a modal alert backed by an optional `Identifiable` item binding with a default `OK`
  /// button.
  public func alert<Item: Identifiable & Sendable>(
    _ title: String,
    item: Binding<Item?>,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    alert(
      title,
      item: item,
      fileID: fileID,
      line: line,
      column: column,
      actions: { _ in Button("OK") {} },
      message: { _ in EmptyView() }
    )
  }
}

// MARK: - View.confirmationDialog Overloads

extension View {
  /// Presents a modal confirmation dialog with custom `actions` and `message`.
  public func confirmationDialog<Actions: View, Message: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    titleVisibility: Visibility = .automatic,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor () -> Actions,
    @ViewBuilder message: @escaping @AppActor () -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .confirmationDialog,
      titleVisibility: titleVisibility,
      isPresented: isPresented,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal confirmation dialog with custom `actions` and no message body.
  public func confirmationDialog<Actions: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    titleVisibility: Visibility = .automatic,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor () -> Actions
  ) -> some View {
    confirmationDialog(
      title,
      isPresented: isPresented,
      titleVisibility: titleVisibility,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { EmptyView() }
    )
  }

  /// Presents a modal confirmation dialog using `data` when `isPresented` is `true` and `data` is
  /// non-`nil`.
  public func confirmationDialog<T: Sendable, Actions: View, Message: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    titleVisibility: Visibility = .automatic,
    presenting data: T?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (T) -> Actions,
    @ViewBuilder message: @escaping @AppActor (T) -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .confirmationDialog,
      titleVisibility: titleVisibility,
      isPresented: isPresented,
      presenting: data,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal confirmation dialog using `data` with custom `actions` and no message body.
  public func confirmationDialog<T: Sendable, Actions: View>(
    _ title: String,
    isPresented: Binding<Bool>,
    titleVisibility: Visibility = .automatic,
    presenting data: T?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (T) -> Actions
  ) -> some View {
    confirmationDialog(
      title,
      isPresented: isPresented,
      titleVisibility: titleVisibility,
      presenting: data,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { _ in EmptyView() }
    )
  }

  /// Presents a modal confirmation dialog backed by an optional `Identifiable` item binding.
  public func confirmationDialog<Item: Identifiable & Sendable, Actions: View, Message: View>(
    _ title: String,
    item: Binding<Item?>,
    titleVisibility: Visibility = .automatic,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (Item) -> Actions,
    @ViewBuilder message: @escaping @AppActor (Item) -> Message
  ) -> some View {
    DialogPresentationModifierView(
      base: self,
      title: title,
      kind: .confirmationDialog,
      titleVisibility: titleVisibility,
      item: item,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: message
    )
  }

  /// Presents a modal confirmation dialog backed by an optional `Identifiable` item binding with
  /// no message body.
  public func confirmationDialog<Item: Identifiable & Sendable, Actions: View>(
    _ title: String,
    item: Binding<Item?>,
    titleVisibility: Visibility = .automatic,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder actions: @escaping @AppActor (Item) -> Actions
  ) -> some View {
    confirmationDialog(
      title,
      item: item,
      titleVisibility: titleVisibility,
      fileID: fileID,
      line: line,
      column: column,
      actions: actions,
      message: { _ in EmptyView() }
    )
  }
}

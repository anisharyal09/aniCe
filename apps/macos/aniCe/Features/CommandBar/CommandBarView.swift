// SPDX-License-Identifier: GPL-3.0-or-later
// Presents the floating Command Bar input, fuzzy suggestions, inline results, and confirmations.
import AppKit
import SwiftUI

/// Tracks keyboard selection by command ID and reveals collapsed suggestions before stepping.
struct CommandBarSelectionState {
  var selectedID: String?
  var revealedTemporarily = false

  func resolvedSelection(in visible: [CommandSpec], suggestionsVisible: Bool) -> CommandSpec? {
    guard suggestionsVisible, let selectedID else { return nil }
    return visible.first(where: { $0.id == selectedID })
  }

  @discardableResult
  mutating func move(by delta: Int, visible: [CommandSpec], suggestionsVisible: Bool) -> Bool {
    guard !visible.isEmpty else { return false }
    // First arrow press on a collapsed bar only reveals the list so invisible rows are never blindly selected.
    guard suggestionsVisible else {
      revealedTemporarily = true
      return false
    }
    if let selectedID, let current = visible.firstIndex(where: { $0.id == selectedID }) {
      let next = (current + delta + visible.count) % visible.count
      self.selectedID = visible[next].id
    } else {
      self.selectedID = (delta >= 0 ? visible.first : visible.last)?.id
    }
    return true
  }

  /// Replaces the typed command or alias prefix with `spec.verb` while preserving any trailing arguments.
  static func completedQuery(currentQuery: String, spec: CommandSpec) -> String {
    guard let parsed = CommandParser.parse(currentQuery) else {
      return spec.usage != nil ? "\(spec.verb) " : spec.verb
    }
    var trailing = parsed.rawArgs
    let twoWordForms = ([spec.verb] + spec.aliases)
      .map { $0.split(separator: " ").map(String.init) }
      .filter { $0.count == 2 }
    if let firstArg = parsed.args.first?.lowercased(),
       twoWordForms.contains(where: {
         $0[0].lowercased().hasPrefix(parsed.verb) && $0[1].lowercased().hasPrefix(firstArg)
       }) {
      let dropped = trailing.drop { !$0.isWhitespace }.drop { $0.isWhitespace }
      trailing = String(dropped)
    }
    if !trailing.isEmpty {
      return "\(spec.verb) \(trailing)"
    }
    return spec.usage != nil ? "\(spec.verb) " : spec.verb
  }
}

struct CommandBarView: View {
  let router: CommandRouter
  var width: CGFloat = 620
  var shadowInset: CGFloat = 0
  var shortcutLabel: String = "⌃⌘A"
  let onDismiss: () -> Void
  var onHeightChange: (CGFloat) -> Void = { _ in }

  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @AppStorage("commandBar.showSuggestions") private var showSuggestions = true

  @State private var query = ""
  @State private var selection = CommandBarSelectionState()
  @State private var hoveredID: String?
  @State private var toggleHovered = false
  @State private var lastResult: CommandResult?
  @State private var pendingConfirmation: CommandConfirmation?
  @State private var isExecuting = false

  private var showsExpandedContent: Bool {
    showSuggestions || selection.revealedTemporarily || !query.isEmpty || lastResult != nil || pendingConfirmation != nil
  }

  private var suggestions: [CommandSpec] {
    router.suggestions(for: query)
  }

  private var visibleSuggestions: [CommandSpec] {
    Array(suggestions.prefix(7))
  }

  private var areSuggestionsVisible: Bool {
    showsExpandedContent && pendingConfirmation == nil && !visibleSuggestions.isEmpty
  }

  private var highlightedSpec: CommandSpec? {
    selection.resolvedSelection(in: visibleSuggestions, suggestionsVisible: areSuggestionsVisible)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14)
    VStack(spacing: 0) {
      headerRow

      if showsExpandedContent {
        AniCePalette.separator(scheme).opacity(0.6).frame(height: 0.5)

        if let confirmation = pendingConfirmation {
          confirmationBanner(confirmation)
          AniCePalette.separator(scheme).opacity(0.6).frame(height: 0.5)
        } else {
          if let result = lastResult {
            resultCard(result)
            AniCePalette.separator(scheme).opacity(0.6).frame(height: 0.5)
          }

          if visibleSuggestions.isEmpty && lastResult == nil {
            emptyMatchState
          } else if !visibleSuggestions.isEmpty {
            suggestionsList
          }
        }

        footerBar
      }
    }
    .frame(width: width)
    .fixedSize(horizontal: false, vertical: true)
    // Clip inner rows before `.aniCeSurface` so `.glassEffect` keeps native rounded corners without an outer clip artifact.
    .clipShape(shape)
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .aniCeSurface(cornerRadius: 14)
    .overlay(shape.strokeBorder(AniCePalette.separator(scheme).opacity(scheme == .dark ? 0.45 : 0.7), lineWidth: 0.5))
    .shadow(color: .black.opacity(scheme == .dark ? 0.34 : 0.18), radius: 14, y: 6)
    .padding(shadowInset)
    .tint(AniCePalette.accent(scheme))
    .aniCeAppearance()
    .background {
      GeometryReader { geo in
        Color.clear.preference(key: CommandBarHeightKey.self, value: geo.size.height)
      }
    }
    .onPreferenceChange(CommandBarHeightKey.self) { height in
      guard height > 0 else { return }
      onHeightChange(height)
    }
    .onChange(of: query) { _, _ in
      selection.selectedID = nil
      pendingConfirmation = nil
    }
  }

  private var headerRow: some View {
    HStack(spacing: 10) {
      Image(systemName: "chevron.right")
        .font(.system(size: 13 * fontScale, weight: .semibold))
        .foregroundStyle(AniCePalette.secondaryText(scheme))
        .accessibilityHidden(true)

      CommandBarInputField(
        text: $query,
        placeholder: "Run a command or search…",
        fontSize: 14 * fontScale,
        onSubmit: { handleSubmit() },
        onCancel: { handleCancel() },
        onMove: { delta in moveSelection(by: delta) },
        onTab: { autocompleteSelection() }
      )
      .frame(height: 24)

      if !query.isEmpty {
        Button {
          query = ""
          lastResult = nil
          pendingConfirmation = nil
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear input")
      }

      Button {
        showSuggestions.toggle()
        selection.revealedTemporarily = false
        if !showsExpandedContent {
          selection.selectedID = nil
        }
      } label: {
        Image(systemName: showSuggestions ? "chevron.up" : "chevron.down")
          .font(.system(size: 11 * fontScale, weight: .semibold))
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .frame(width: 24, height: 24)
          .background(
            toggleHovered ? AniCePalette.secondarySurface(scheme).opacity(0.75) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
          )
      }
      .buttonStyle(.plain)
      .onHover { toggleHovered = $0 }
      .help(showSuggestions ? "Hide suggestions" : "Show suggestions")
      .accessibilityLabel(showSuggestions ? "Hide command suggestions" : "Show command suggestions")

      CommandKeycap(text: shortcutLabel, fontScale: fontScale)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 52)
    .background(WindowDragArea())
  }

  private func confirmationBanner(_ confirmation: CommandConfirmation) -> some View {
    HStack(spacing: 12) {
      Image(systemName: confirmation.isDestructive ? "exclamationmark.triangle" : "lock.shield")
        .font(.system(size: 16))
        .foregroundStyle(confirmation.isDestructive ? AniCePalette.warning(scheme) : AniCePalette.accent(scheme))

      VStack(alignment: .leading, spacing: 4) {
        Text(confirmation.prompt)
          .font(.system(size: 13 * fontScale, weight: .medium))
        if let detail = confirmation.detail {
          Text(detail)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
        }
      }
      Spacer(minLength: 8)
      Button("Cancel") {
        pendingConfirmation = nil
      }
      .buttonStyle(AniCeButtonStyle(compact: true))
      Button(confirmation.confirmLabel) {
        confirmPending()
      }
      .buttonStyle(AniCeButtonStyle(prominent: true, compact: true))
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .frame(minHeight: 76)
    .background(AniCePalette.secondarySurface(scheme).opacity(0.6))
  }

  private func resultCard(_ result: CommandResult) -> some View {
    let live = result.sourceID == "find" ? router.liveFindFeedback : nil
    let displayTitle = live?.title ?? result.title
    let displayDetail = live?.detail ?? result.detail
    let displayTone = live?.tone ?? result.tone

    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: symbol(for: displayTone))
          .font(.system(size: 13))
          .foregroundStyle(color(for: displayTone))
        Text(displayTitle)
          .font(.system(size: 13 * fontScale, weight: .medium))
        Spacer(minLength: 8)
        Button {
          lastResult = nil
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss result")
      }

      if let detail = displayDetail, !detail.isEmpty {
        Text(detail)
          .font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }

      if !result.rows.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(result.rows) { row in
            HStack(spacing: 8) {
              if let symbol = row.symbol {
                Image(systemName: symbol)
                  .font(.system(size: 11))
                  .foregroundStyle(AniCePalette.secondaryText(scheme))
                  .frame(width: 16)
              }
              Text(row.label)
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(scheme))
              Spacer(minLength: 8)
              Text(row.value)
                .font(.system(size: 12 * fontScale, weight: .medium))
                .foregroundStyle(AniCePalette.primaryText(scheme))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .frame(minHeight: 20)
          }
        }
        .padding(.top, 2)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(AniCePalette.secondarySurface(scheme).opacity(0.55))
  }

  private var suggestionsList: some View {
    VStack(spacing: 4) {
      ForEach(Array(visibleSuggestions.enumerated()), id: \.element.id) { index, spec in
        let isSelected = spec.id == selection.selectedID || (selection.selectedID == nil && !query.isEmpty && index == 0)
        let isHovered = hoveredID == spec.id
        Button {
          selection.selectedID = spec.id
          executeSpec(spec)
        } label: {
          HStack(spacing: 12) {
            Image(systemName: spec.symbol)
              .font(.system(size: 13))
              .foregroundStyle(spec.availability.isAvailable ? AniCePalette.primaryText(scheme) : AniCePalette.secondaryText(scheme))
              .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
              Text(spec.title)
                .font(.system(size: 13 * fontScale, weight: .medium))
                .foregroundStyle(spec.availability.isAvailable ? AniCePalette.primaryText(scheme) : AniCePalette.secondaryText(scheme))
                .lineLimit(1)
              Text(spec.availability.reason ?? spec.subtitle)
                .font(.system(size: 11 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(scheme))
                .lineLimit(1)
                .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            Text(spec.verb)
              .font(.system(size: 11 * fontScale, design: .monospaced))
              .foregroundStyle(AniCePalette.secondaryText(scheme).opacity(0.85))
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .frame(minHeight: 44)
          .background(
            isSelected
              ? AniCePalette.subtleAccent(scheme)
              : (isHovered ? AniCePalette.secondarySurface(scheme).opacity(0.65) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
          hoveredID = hovering ? spec.id : (hoveredID == spec.id ? nil : hoveredID)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(spec.title). \(spec.availability.reason ?? spec.subtitle)")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 8)
  }

  private var emptyMatchState: some View {
    HStack {
      Text("No matching commands")
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(scheme))
      Spacer()
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 48)
  }

  private var footerBar: some View {
    HStack(spacing: 12) {
      HStack(spacing: 4) { CommandKeycap(text: "↑↓", fontScale: fontScale); Text("Select") }
      HStack(spacing: 4) { CommandKeycap(text: "⇥", fontScale: fontScale); Text("Complete") }
      HStack(spacing: 4) { CommandKeycap(text: "↩", fontScale: fontScale); Text("Run") }
      HStack(spacing: 4) { CommandKeycap(text: "Esc", fontScale: fontScale); Text("Dismiss") }
      Spacer()
      if isExecuting {
        ProgressView().controlSize(.mini)
      }
    }
    .font(.system(size: 11 * fontScale))
    .foregroundStyle(AniCePalette.secondaryText(scheme))
    .padding(.horizontal, 16)
    .frame(minHeight: 36)
    .background(AniCePalette.secondarySurface(scheme).opacity(0.35))
    .background(WindowDragArea())
  }

  // MARK: - Actions

  private func moveSelection(by delta: Int) {
    selection.move(by: delta, visible: visibleSuggestions, suggestionsVisible: areSuggestionsVisible)
  }

  private func autocompleteSelection() {
    guard let spec = highlightedSpec ?? (areSuggestionsVisible ? visibleSuggestions.first : nil) else { return }
    query = CommandBarSelectionState.completedQuery(currentQuery: query, spec: spec)
    selection.selectedID = nil
  }

  private func handleCancel() {
    if pendingConfirmation != nil {
      pendingConfirmation = nil
    } else {
      onDismiss()
    }
  }

  private func handleSubmit() {
    if pendingConfirmation != nil {
      confirmPending()
      return
    }
    guard !isExecuting else { return }
    let selected = highlightedSpec
    let wasExplicit = selected != nil
    let currentQuery = query
    isExecuting = true
    Task { @MainActor in
      defer { isExecuting = false }
      let outcome = await router.execute(query: currentQuery, selected: selected, explicitSelection: wasExplicit)
      apply(outcome)
    }
  }

  private func executeSpec(_ spec: CommandSpec) {
    guard !isExecuting else { return }
    isExecuting = true
    Task { @MainActor in
      defer { isExecuting = false }
      let outcome = await router.execute(query: query, selected: spec, explicitSelection: true)
      apply(outcome)
    }
  }

  private func confirmPending() {
    guard let confirmation = pendingConfirmation, !isExecuting else { return }
    pendingConfirmation = nil
    isExecuting = true
    Task { @MainActor in
      defer { isExecuting = false }
      let result = await confirmation.execute()
      apply(.completed(result))
    }
  }

  private func apply(_ outcome: CommandExecutionOutcome) {
    switch outcome {
    case .needsConfirmation(let confirmation):
      pendingConfirmation = confirmation
    case .completed(let result):
      if result.disposition == .dismiss {
        onDismiss()
      } else {
        lastResult = result
      }
    }
  }

  private func symbol(for tone: CommandResultTone) -> String {
    switch tone {
    case .neutral: "info.circle.fill"
    case .success: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .error: "xmark.octagon.fill"
    }
  }

  private func color(for tone: CommandResultTone) -> Color {
    switch tone {
    case .neutral: AniCePalette.secondaryText(scheme)
    case .success: AniCePalette.success(scheme)
    case .warning: AniCePalette.warning(scheme)
    case .error: AniCePalette.error(scheme)
    }
  }
}

/// AppKit NSTextField wrapper ensuring reliable Tab/Esc/Arrow/Return handling inside a non-activating NSPanel.
private struct CommandBarInputField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let fontSize: CGFloat
  let onSubmit: () -> Void
  let onCancel: () -> Void
  let onMove: (Int) -> Void
  let onTab: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> FocusableTextField {
    let field = FocusableTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: fontSize)
    field.placeholderString = placeholder
    field.lineBreakMode = .byTruncatingTail
    field.delegate = context.coordinator
    field.stringValue = text
    return field
  }

  func updateNSView(_ field: FocusableTextField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text {
      field.stringValue = text
    }
    field.font = .systemFont(ofSize: fontSize)
    field.placeholderString = placeholder
  }

  final class FocusableTextField: NSTextField {
    private var didFocus = false
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard !didFocus, let window else { return }
      didFocus = true
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, window.isVisible else { return }
        window.makeFirstResponder(self)
      }
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: CommandBarInputField
    init(parent: CommandBarInputField) { self.parent = parent }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      if parent.text != field.stringValue {
        parent.text = field.stringValue
      }
    }

    // Delegate Enter/Esc/Arrow/Tab at the `NSTextView` command boundary so keystrokes stay crisp inside a non-activating `NSPanel`.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
        // Ignore auto-repeated Return key events so holding Return cannot confirm a follow-up prompt.
        if NSApp.currentEvent?.isARepeat == true { return true }
        parent.onSubmit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        parent.onCancel()
        return true
      case #selector(NSResponder.moveUp(_:)):
        parent.onMove(-1)
        return true
      case #selector(NSResponder.moveDown(_:)):
        parent.onMove(1)
        return true
      case #selector(NSResponder.insertTab(_:)):
        parent.onTab()
        return true
      default:
        return false
      }
    }
  }
}

private struct CommandKeycap: View {
  let text: String
  let fontScale: Double
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Text(text)
      .font(.system(size: 10.5 * fontScale, weight: .medium))
      .foregroundStyle(AniCePalette.secondaryText(scheme))
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(AniCePalette.secondarySurface(scheme).opacity(0.85), in: RoundedRectangle(cornerRadius: 5))
      .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(AniCePalette.separator(scheme).opacity(0.6), lineWidth: 0.5))
  }
}

/// Transparent drag target enabling window dragging from non-interactive header and footer regions.
private struct WindowDragArea: NSViewRepresentable {
  func makeNSView(context: Context) -> DragView { DragView() }
  func updateNSView(_ nsView: DragView, context: Context) {}

  final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
      window?.performDrag(with: event)
    }
  }
}

private struct CommandBarHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    let next = nextValue()
    if next > 0 { value = next }
  }
}

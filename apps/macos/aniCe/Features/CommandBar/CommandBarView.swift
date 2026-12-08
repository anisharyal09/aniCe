// SPDX-License-Identifier: GPL-3.0-or-later
// Presents the floating Command Bar input, fuzzy suggestions, inline results, and confirmations.
import AppKit
import SwiftUI

struct CommandBarView: View {
  let router: CommandRouter
  var width: CGFloat = 620
  var shortcutLabel: String = "⌃⌘A"
  let onDismiss: () -> Void
  var onHeightChange: (CGFloat) -> Void = { _ in }

  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0

  @State private var query = ""
  @State private var selectedIndex = 0
  @State private var explicitSelection = false
  @State private var hoveredID: String?
  @State private var lastResult: CommandResult?
  @State private var pendingConfirmation: CommandConfirmation?
  @State private var isExecuting = false

  private var suggestions: [CommandSpec] {
    router.suggestions(for: query)
  }

  private var visibleSuggestions: [CommandSpec] {
    Array(suggestions.prefix(7))
  }

  private var highlightedSpec: CommandSpec? {
    let list = visibleSuggestions
    guard !list.isEmpty else { return nil }
    let clamped = min(max(0, selectedIndex), list.count - 1)
    return list[clamped]
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    VStack(spacing: 0) {
      headerRow
      Divider().overlay(AniCePalette.separator(scheme))

      if let confirmation = pendingConfirmation {
        confirmationBanner(confirmation)
        Divider().overlay(AniCePalette.separator(scheme))
      } else {
        if let result = lastResult {
          resultCard(result)
          Divider().overlay(AniCePalette.separator(scheme))
        }

        if visibleSuggestions.isEmpty && lastResult == nil {
          emptyMatchState
        } else if !visibleSuggestions.isEmpty {
          suggestionsList
        }
      }

      footerBar
    }
    .frame(width: width)
    .fixedSize(horizontal: false, vertical: true)
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .aniCeSurface(cornerRadius: 14)
    .clipShape(shape)
    .overlay(shape.stroke(AniCePalette.separator(scheme), lineWidth: 1))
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
      selectedIndex = 0
      explicitSelection = false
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

      Text(shortcutLabel)
        .font(.system(size: 11 * fontScale, weight: .medium))
        .foregroundStyle(AniCePalette.secondaryText(scheme))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(AniCePalette.secondarySurface(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 52)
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
        let isSelected = (explicitSelection || !query.isEmpty) && index == min(selectedIndex, max(0, visibleSuggestions.count - 1))
        let isHovered = hoveredID == spec.id
        Button {
          selectedIndex = index
          explicitSelection = true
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
              .foregroundStyle(AniCePalette.secondaryText(scheme))
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(AniCePalette.secondarySurface(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
          .frame(minHeight: 44)
          .background(
            isSelected
              ? AniCePalette.subtleAccent(scheme)
              : (isHovered ? AniCePalette.secondarySurface(scheme).opacity(0.65) : Color.clear),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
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
      Text("↑↓ Select")
      Text("⇥ Complete")
      Text("↩ Run")
      Text("Esc Dismiss")
      Spacer()
      if isExecuting {
        ProgressView().controlSize(.mini)
      }
    }
    .font(.system(size: 11 * fontScale))
    .foregroundStyle(AniCePalette.secondaryText(scheme))
    .padding(.horizontal, 16)
    .frame(minHeight: 36)
    .background(AniCePalette.secondarySurface(scheme).opacity(0.4))
  }

  // MARK: - Actions

  private func moveSelection(by delta: Int) {
    let count = visibleSuggestions.count
    guard count > 0 else { return }
    selectedIndex = (selectedIndex + delta + count) % count
    explicitSelection = true
  }

  private func autocompleteSelection() {
    guard let spec = highlightedSpec else { return }
    query = spec.usage != nil ? "\(spec.verb) " : spec.verb
    explicitSelection = false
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
    let wasExplicit = explicitSelection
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

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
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

private struct CommandBarHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    let next = nextValue()
    if next > 0 { value = next }
  }
}

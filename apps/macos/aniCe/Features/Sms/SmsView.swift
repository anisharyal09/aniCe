// SPDX-License-Identifier: GPL-3.0-or-later
// Presents phone conversations, on-demand history, replies and notification preview controls.
import AppKit
import SwiftUI

// Layout anchors let hosted tests locate the inline controls without relying on screenshot OCR.
enum SmsNotificationElement: Hashable {
  case gear, notifications, sound, connectionDetails, connectionStatus(String)
}

struct SmsNotificationBounds: PreferenceKey {
  static var defaultValue: [SmsNotificationElement: Anchor<CGRect>] { [:] }

  static func reduce(value: inout [SmsNotificationElement: Anchor<CGRect>],
    nextValue: () -> [SmsNotificationElement: Anchor<CGRect>]) {
    value.merge(nextValue(), uniquingKeysWith: { _, next in next })
  }
}

/** The per-phone delivery controls, shared by the Settings section and the Messages panel's own popover. */
struct SmsNotificationControls: View {
  let preferences: SmsPreferences
  let peer: DeviceIdentity
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("Notifications", isOn: Binding(get: { preferences.notifications(peer) },
        set: { preferences.setNotifications(peer, $0) }))
        .anchorPreference(key: SmsNotificationBounds.self, value: .bounds) { [.notifications: $0] }
      Toggle("Play sound", isOn: Binding(get: { preferences.sound(peer) },
        set: { preferences.setSound(peer, $0) }))
        .disabled(!preferences.notifications(peer))
        .anchorPreference(key: SmsNotificationBounds.self, value: .bounds) { [.sound: $0] }
      Toggle("Show message text in notifications", isOn: Binding(get: { preferences.preview(peer) },
        set: { preferences.set(peer, $0) }))
        .disabled(!preferences.notifications(peer))
    }
    .font(.system(size: 11 * fontScale))
    .controlSize(.mini)
    .toggleStyle(AniCePreferenceToggleStyle())
  }
}

struct SmsSettingsView: View {
  let preferences: SmsPreferences
  let peers: [PeerTrustRecord]
  var showTitle = true
  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if showTitle { Text("Messages").font(.headline) }
      if peers.isEmpty {
        Text("Pair a phone to relay messages.").font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(scheme))
      } else {
        // One collapsed row per phone keeps the section short; the label still carries the state that matters.
        ForEach(peers) { record in
          DisclosureGroup {
            SmsNotificationControls(preferences: preferences, peer: record.peer)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(record.peer.displayName).font(.system(size: 13 * fontScale, weight: .medium))
              Text(summary(record.peer)).font(.system(size: 11.5 * fontScale)).foregroundStyle(AniCePalette.secondaryText(scheme))
            }
          }
        }
      }
    }
    .onAppear { preferences.prune(peers.map(\.peer)) }
  }

  /// The label stays informative while the switches themselves are collapsed.
  private func summary(_ peer: DeviceIdentity) -> String {
    guard preferences.notifications(peer) else { return "Notifications off" }
    return "Notifications on · Sound \(preferences.sound(peer) ? "on" : "off") · Text \(preferences.preview(peer) ? "shown" : "hidden")"
  }
}

struct SmsView: View {
  let model: MacSmsModel
  let peers: [PeerTrustRecord]
  let preferences: SmsPreferences
  @State private var peerKey = ""
  @State private var address = ""
  @State private var query = ""
  @State private var expanded: Set<String> = []
  @State private var controlsOpen = false
  @State private var simRecoveryContext: String?
  @State private var olderAnchorId: String?
  @FocusState private var composerFocused: Bool
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var scheme

  @ViewBuilder private var phonePicker: some View {
    // The phone picker exists only when more than one phone can serve this panel.
    if selectable.count > 1 {
      Picker("Phone", selection: Binding(get: { peerKey }, set: { key in selectPhone(key) })) {
        ForEach(selectable) { record in
          Text(record.peer.displayName).tag(record.peer.deviceId + ":" + record.peer.fingerprint)
        }
      }.labelsHidden().frame(maxWidth: 260)
    }
  }

  @ViewBuilder private func peerContent(peer: DeviceIdentity, width: CGFloat) -> some View {
    if !model.supports(peer) {
      Text(model.connected(peer) ? "Waiting for your phone" : "Connect aniCe on your phone first")
        .font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
    }
    if width >= 620 {
      splitLayout(peer: peer, width: width)
    } else if address.isEmpty {
      AniCeScrollView { threads(peer).padding(.bottom, 12) }.frame(maxHeight: .infinity)
    } else {
      conversation(peer).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    Color.clear.frame(height: 0).task(id: peerKey + (model.supports(peer) ? "+ready" : "")) {
      model.requestSims(peer)
      if model.supports(peer), !address.isEmpty {
        if model.messages(peer, address: address).isEmpty {
          model.requestMessages(peer, address: address)
        } else {
          model.refreshMessages(peer, address: address)
        }
      }
    }
  }

  private func splitLayout(peer: DeviceIdentity, width: CGFloat) -> some View {
    let listWidth = min(280, max(220, width * 0.28))
    return HStack(spacing: 0) {
      AniCeScrollView { threads(peer).padding(12) }
        .frame(width: listWidth)
      AniCePalette.separator(scheme).frame(width: 1)
      if address.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("Messages").font(.subheadline.weight(.medium))
          Text("Choose a conversation to read and reply.")
            .font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      } else {
        conversation(peer, showBack: false).padding(12)
      }
    }
    .background(AniCePalette.surface(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AniCePalette.separator(scheme)))
  }

  private var peer: DeviceIdentity? {
    peers.first { $0.peer.deviceId + ":" + $0.peer.fingerprint == peerKey }?.peer
  }
  /// A picker only helps when more than one phone can serve the panel; a single connected phone is used directly.
  private var selectable: [PeerTrustRecord] {
    let connected = peers.filter { model.connected($0.peer) }
    if connected.isEmpty { return peers }
    return peers.filter {
      model.connected($0.peer) || $0.peer.deviceId + ":" + $0.peer.fingerprint == model.notificationPhoneKey
    }
  }

  var body: some View {
    rosterLifecycle
      .onChange(of: model.notificationNavigationRevision) { _, _ in
        selectPhone(model.selectedPhoneKey)
        address = peer.map { model.selectedConversation($0) } ?? ""
        query = ""
        simRecoveryContext = nil
        if let peer, !address.isEmpty, model.messages(peer, address: address).isEmpty {
          model.requestMessages(peer, address: address)
        }
      }
  }

  // Lifecycle modifiers stay grouped in small view expressions so older SwiftUI compilers can type-check them.
  private var rosterLifecycle: some View {
    messageContentLifecycle
      .onChange(of: scenePhase) { _, phase in
        if phase == .active { Task { await model.refreshNotificationSettings() } }
      }
      .onChange(of: peers.map { $0.peer.deviceId + ":" + $0.peer.fingerprint }) { _, _ in
        model.retainDrafts(for: peers.map(\.peer)); select()
      }
      .onChange(of: peers.map { model.connected($0.peer) }) { _, _ in select() }
  }

  private var messageContentLifecycle: some View {
    messagesContent
      .onAppear { model.retainDrafts(for: peers.map(\.peer)); select() }
      .task { await model.refreshNotificationSettings() }
      // Opening a conversation is an invitation to type; the draft is one Return away.
      .onChange(of: address) { _, next in
        simRecoveryContext = nil
        olderAnchorId = nil
        composerFocused = !next.isEmpty
        if let peer {
          model.selectConversation(peer, address: next)
          if !next.isEmpty {
            let newest = max(
              model.messages(peer, address: next).first?.dateMillis ?? 0,
              model.threads(peer).first(where: { $0.key == next })?.dateMillis ?? 0
            )
            if newest > 0 { model.markSeen(peer, address: next, upTo: newest) }
          }
        }
      }
  }

  private var messagesContent: some View {
    GeometryReader { geometry in
      VStack(alignment: .leading, spacing: 10) {
        phonePicker
        if !model.notificationStatus.isEmpty {
          Text(model.notificationStatus).font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
        }
        if let peer {
          peerContent(peer: peer, width: geometry.size.width)
        } else {
          Text("Pair a phone to relay messages.").foregroundStyle(AniCePalette.secondaryText(scheme))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  private func select() {
    let options = selectable
    let preferred = model.selectedPhoneKey.isEmpty ? peerKey : model.selectedPhoneKey
    let next = options.first { $0.peer.deviceId + ":" + $0.peer.fingerprint == preferred }
      ?? options.first { model.connected($0.peer) } ?? options.first
    let key = next.map { $0.peer.deviceId + ":" + $0.peer.fingerprint } ?? ""
    selectPhone(key)
  }

  private func selectPhone(_ key: String) {
    guard key != peerKey else {
      address = peer.map { model.selectedConversation($0) } ?? ""
      return
    }
    simRecoveryContext = nil
    peerKey = key
    address = peer.map { model.selectedConversation($0) } ?? ""
    if let peer { model.selectConversation(peer, address: address) }
    query = ""
    expanded.removeAll()
  }

  @ViewBuilder private func threads(_ peer: DeviceIdentity) -> some View {
    HStack(spacing: 8) {
      TextField("Search messages", text: $query)
        .textFieldStyle(.roundedBorder)
        .onChange(of: query) { _, _ in expanded.removeAll() }
        .task(id: query) {
          do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
          model.search(peer, query: query)
        }
      gear(peer)
    }
    if controlsOpen { notificationPanel(peer) }
    if query.isEmpty {
      HStack {
        Text("Conversations").font(.subheadline.weight(.medium))
        Spacer()
        Button("Refresh") { model.requestThreads(peer) }
          .buttonStyle(.bordered).aniCeControlFeedback().controlSize(.small)
          .disabled(!model.supports(peer) || model.busy(peer))
      }
      if address.isEmpty { statusFeedback(peer) }
      let cards = model.threads(peer)
      if cards.isEmpty {
        if model.loadingThreads(peer) {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading conversations…").foregroundStyle(AniCePalette.secondaryText(scheme))
          }
          .padding(.vertical, 8)
        } else {
          Text("No conversations yet").foregroundStyle(AniCePalette.secondaryText(scheme))
        }
      } else {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
            let isSelected = card.key == address
            let unread = model.unreadCount(peer, card: card)
            Button {
              address = card.key
              model.markSeen(peer, address: card.key, upTo: card.dateMillis)
              model.refreshMessages(peer, address: card.address)
            } label: {
              HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                  Text(card.address).font(.body.weight(isSelected ? .semibold : .regular)).lineLimit(1).truncationMode(.middle)
                  if !card.snippet.isEmpty {
                    Text(card.snippet).font(.caption).lineLimit(1)
                      .foregroundStyle(AniCePalette.secondaryText(scheme))
                  }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                  if card.dateMillis > 0 {
                    Text(smsCardDateLabel(date(card.dateMillis)))
                      .font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
                  }
                  if unread > 0 {
                    Text("\(unread) unread")
                      .font(.caption2.weight(.medium))
                      .foregroundStyle(AniCePalette.accent(scheme))
                      .padding(.horizontal, 6).padding(.vertical, 2)
                      .background(AniCePalette.subtleAccent(scheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                  }
                }
                Image(systemName: "chevron.right").font(.caption)
                  .foregroundStyle(AniCePalette.accent(scheme)).accessibilityHidden(true)
              }
              .padding(.horizontal, 8)
              .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
              .background(
                isSelected ? AniCePalette.subtleAccent(scheme) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
              )
              .contentShape(Rectangle())
            }.buttonStyle(AniCeHoverButtonStyle())
            // Reaching the last card asks for the next page, so the list keeps filling without a manual step.
            .onAppear { if index == cards.count - 1 { model.requestMoreThreads(peer) } }
            Divider()
          }
        }
        if model.threadMore(peer) {
          // The automatic request can be dropped while another one is in flight; the button is the way out.
          if model.loadingThreads(peer) {
            HStack(spacing: 6) {
              ProgressView().controlSize(.small)
              Text("Loading older conversations…").font(.caption)
                .foregroundStyle(AniCePalette.secondaryText(scheme))
            }
          } else {
            Button("Load older conversations") { model.requestMoreThreads(peer) }
              .buttonStyle(.bordered).aniCeControlFeedback().controlSize(.small)
          }
        }
      }
    } else {
      results(peer)
    }
    Color.clear.frame(height: 0)
      .task(id: peerKey + (model.supports(peer) ? "+ready" : model.connected(peer) ? "+connected" : "")) {
        if model.connected(peer), !model.busy(peer), address.isEmpty || model.supports(peer) {
          if model.supports(peer) || !model.threadsLoaded(peer) {
            model.requestThreads(peer)
          }
        }
      }
      .onChange(of: model.busy(peer)) { wasBusy, isBusy in
        if wasBusy && !isBusy && model.supports(peer) && !model.threadsLoaded(peer) && !model.loadingThreads(peer) {
          model.requestThreads(peer)
        }
      }
  }

  /// Search results replace the thread list; tapping a row only expands its text, it never jumps to a message.
  @ViewBuilder private func results(_ peer: DeviceIdentity) -> some View {
    Button { query = ""; model.clearSearch(peer); expanded.removeAll() } label: {
      Label("Conversations", systemImage: "chevron.backward")
    }.buttonStyle(AniCeHoverButtonStyle()).foregroundStyle(AniCePalette.accent(scheme))
    Text("Results").font(.headline)
    if !model.searchStatus(peer).isEmpty {
      Text(model.searchStatus(peer)).font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
    }
    let rows = model.searchResults(peer)
    ForEach(rows) { row in
      Button {
        if expanded.contains(row.messageId) { expanded.remove(row.messageId) } else { expanded.insert(row.messageId) }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(row.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .lineLimit(expanded.contains(row.messageId) ? nil : 2)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { resultMetadata(row); Spacer() }
            VStack(alignment: .leading, spacing: 2) { resultMetadata(row) }
          }.font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(AniCeHoverButtonStyle())
      Divider()
    }
    if model.moreResults(peer) {
      Button("Show more results") { model.searchMore(peer) }
        .buttonStyle(.bordered).aniCeControlFeedback().controlSize(.small).disabled(model.searching(peer))
    } else if model.refineSearch(peer) {
      Text("Refine the search").font(.caption).foregroundStyle(AniCePalette.warning(scheme))
    }
  }

  @ViewBuilder private func resultMetadata(_ row: SmsSearchRow) -> some View {
    Text(row.address)
    Text(row.direction == 1 ? "Sent" : "Received")
    if row.dateMillis > 0 {
      Text(smsMessageTimestampLabel(date(row.dateMillis), includeDateToday: true))
    }
  }

  @ViewBuilder private func conversation(_ peer: DeviceIdentity, showBack: Bool = true) -> some View {
    let card = model.threads(peer).first { $0.key == address }
    let rows = Array(model.messages(peer, address: address).reversed())
    let mixed = model.mixedSubscriptions(peer, address: address)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        if showBack {
          Button { address = "" } label: { Image(systemName: "chevron.backward") }
            .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Conversations")
        }
        Text(card?.address ?? address).font(.headline).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 4)
        Button("Refresh") {
          model.refreshMessages(peer, address: address)
          model.requestSims(peer)
        }
          .buttonStyle(.bordered).aniCeControlFeedback().controlSize(.small).disabled(!model.supports(peer))
        if showBack { gear(peer) }
      }
      if showBack && controlsOpen { notificationPanel(peer) }
      statusFeedback(peer)
      ScrollViewReader { proxy in
        AniCeScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            if model.more(peer, address: address) {
              Button("Show older messages") {
                olderAnchorId = rows.first?.id
                model.requestMessages(peer, address: address)
              }
              .buttonStyle(AniCeHoverButtonStyle()).foregroundStyle(AniCePalette.accent(scheme)).disabled(model.busy(peer))
            }
            if rows.isEmpty {
              if model.loadingMessages(peer, address: address) {
                HStack(spacing: 8) {
                  ProgressView().controlSize(.small)
                  Text("Loading messages…").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
                }
                .frame(maxWidth: .infinity).padding(.vertical, 22)
              } else {
                Text("No messages on this phone").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
                  .frame(maxWidth: .infinity).padding(.vertical, 22)
              }
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
              if index == 0 || !Calendar.current.isDate(date(rows[index - 1].dateMillis), inSameDayAs: date(row.dateMillis)) {
                Text(smsDayHeaderLabel(date(row.dateMillis)))
                  .font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
                  .frame(maxWidth: .infinity).padding(.top, 3)
              }
              HStack {
                if row.direction == 1 { Spacer(minLength: 28) }
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.body).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                  HStack(spacing: 8) { metadata(row, peer: peer, mixed: mixed); Spacer(minLength: 0) }
                    .font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: 500, alignment: .leading)
                .background(row.direction == 1 ? AniCePalette.secondarySurface(scheme) : AniCePalette.background(scheme),
                  in: UnevenRoundedRectangle(topLeadingRadius: 11, bottomLeadingRadius: row.direction == 1 ? 11 : 3,
                    bottomTrailingRadius: row.direction == 1 ? 3 : 11, topTrailingRadius: 11))
                if row.direction != 1 { Spacer(minLength: 28) }
              }.id(row.id)
            }
          }
          .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .onChange(of: rows.first?.id) { _, _ in
          if let anchor = olderAnchorId {
            olderAnchorId = nil
            proxy.scrollTo(anchor, anchor: .top)
          }
        }
        .onChange(of: rows.last?.id) { old, last in
          if let newest = rows.last?.dateMillis { model.markSeen(peer, address: address, upTo: newest) }
          guard let last, old != nil else { return }
          withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(last, anchor: .bottom) }
        }
        .onAppear {
          if let newest = rows.last?.dateMillis ?? card?.dateMillis {
            model.markSeen(peer, address: address, upTo: newest)
          }
        }
        .frame(maxHeight: .infinity)
      }
      SmsComposerView(
        model: model,
        peer: peer,
        peerKey: peerKey,
        address: address,
        simRecoveryContext: $simRecoveryContext,
        composerFocused: $composerFocused
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder private func metadata(_ row: SmsMessageRow, peer: DeviceIdentity, mixed: Bool) -> some View {
    if row.pending { Text("Sending") }
    Text(smsMessageTimestampLabel(date(row.dateMillis)))
    // SIM labels appear only in a conversation that really mixes origins; an unknown incoming row stays silent.
    if mixed && (row.direction == 1 || row.subscriptionId != 0) {
      Text(model.simName(peer, subscriptionId: row.subscriptionId))
    }
    if model.isUnread(peer, address: address, row: row) { Text("Unread").foregroundStyle(AniCePalette.accent(scheme)) }
  }

  /** Toggles the notification controls that sit directly under this row; they never leave the window. */
  @ViewBuilder private func gear(_ peer: DeviceIdentity) -> some View {
    Button { controlsOpen.toggle() } label: { Label("Notification settings", systemImage: "gearshape") }
      .labelStyle(.iconOnly).frame(width: 24, height: 24)
      .buttonStyle(.borderless).aniCeControlFeedback().controlSize(.small)
      .help("Notification settings for \(peer.displayName)")
      .accessibilityLabel("Notification settings for \(peer.displayName)")
      .accessibilityValue(controlsOpen ? "Showing" : "Hidden")
      .anchorPreference(key: SmsNotificationBounds.self, value: .bounds) { [.gear: $0] }
  }

  @ViewBuilder private func notificationPanel(_ peer: DeviceIdentity) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(peer.displayName).font(.subheadline.weight(.medium))
      SmsNotificationControls(preferences: preferences, peer: peer)
      DisclosureGroup {
        VStack(alignment: .leading, spacing: 4) {
          let status = model.status(peer)
          Text(status).font(.caption).fixedSize(horizontal: false, vertical: true)
            .anchorPreference(key: SmsNotificationBounds.self, value: .bounds) { [.connectionStatus(status): $0] }
          if !model.diagnostics(peer).isEmpty {
            Text(model.diagnostics(peer)).font(.caption).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      } label: {
        Text("Connection details")
          .anchorPreference(key: SmsNotificationBounds.self, value: .bounds) { [.connectionDetails: $0] }
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AniCePalette.secondarySurface(scheme)))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AniCePalette.separator(scheme)))
  }

  @ViewBuilder private func statusFeedback(_ peer: DeviceIdentity) -> some View {
    let status = model.status(peer)
    let routine = ["Ready", "Sent", "Message received", "Older messages available", "All messages loaded", "No conversations on your phone"]
    let countSummary = status.first?.isNumber == true && status.hasSuffix(" conversations")
    if !status.isEmpty && !routine.contains(status) && !countSummary {
      Text(status).font(.caption).foregroundStyle(status.hasPrefix("Not confirmed") ? AniCePalette.warning(scheme) : AniCePalette.secondaryText(scheme))
    }
  }

  private func date(_ millis: Int64) -> Date { Date(timeIntervalSince1970: Double(millis) / 1000) }
}

struct SmsSimRecoveryView: View {
  let status: SmsSimListingStatus
  let enabled: Bool
  let refresh: () -> Void
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let guidance {
        Text(guidance).font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
      Button(status == .checking ? "Checking SIMs…" : "Refresh SIMs", action: refresh)
        .buttonStyle(AniCeButtonStyle(quiet: true, compact: true))
        .disabled(!enabled || status == .checking)
        .help("Read SIM choices again on the current connection. Phone default sends remain available.")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var guidance: String? {
    switch status {
    case .permissionRequired:
      "To choose a SIM, allow Phone access on your phone: aniCe → Settings → Permissions → SIM selection."
    case .failed:
      "SIM choices could not be read on your phone. Phone default sending remains available."
    case .unanswered:
      "Your phone did not answer the SIM request. Refresh SIMs on the current connection."
    case .unknown, .checking, .ready:
      nil
    }
  }
}

/// Isolated composer view so typing never re-evaluates the conversation list or message history.
private struct SmsComposerView: View {
  let model: MacSmsModel
  let peer: DeviceIdentity
  let peerKey: String
  let address: String
  @Binding var simRecoveryContext: String?
  @FocusState.Binding var composerFocused: Bool
  @State private var draft: String
  @State private var submittedDraft: String?
  @Environment(\.colorScheme) private var scheme

  init(
    model: MacSmsModel,
    peer: DeviceIdentity,
    peerKey: String,
    address: String,
    simRecoveryContext: Binding<String?>,
    composerFocused: FocusState<Bool>.Binding
  ) {
    self.model = model
    self.peer = peer
    self.peerKey = peerKey
    self.address = address
    self._simRecoveryContext = simRecoveryContext
    self._composerFocused = composerFocused
    self._draft = State(initialValue: model.draft(peer, address: address))
  }

  var body: some View {
    let currentDraft = draft
    let bytes = currentDraft.utf8.count
    let over = bytes > Int(SmsMessage.maxBodyBytes)
    let ready = model.supports(peer) && !currentDraft.isEmpty && !over && !model.sending(peer)
    VStack(alignment: .leading, spacing: 6) {
      TextField("SMS message", text: Binding(get: { draft }, set: { value in
        draft = value
        model.saveDraft(value, peer: peer, address: address, notifyExternal: false)
      }), axis: .vertical)
        .lineLimit(2...5).textFieldStyle(.plain).focused($composerFocused)
        .onSubmit { submit() }
        .onKeyPress(.return, phases: .down) { press in
          if press.modifiers.contains(.shift) { return .ignored }
          submit()
          return .handled
        }
      HStack(spacing: 8) {
        if bytes > Int(SmsMessage.maxBodyBytes) * 3 / 4 {
          Text("\(bytes) / \(SmsMessage.maxBodyBytes) B").font(.caption2)
            .foregroundStyle(over ? AniCePalette.error(scheme) : AniCePalette.secondaryText(scheme))
        }
        Spacer(minLength: 4)
        simPicker
        Button { submit() } label: {
          if model.sending(peer) {
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Sending…") }
          } else { Label("Send", systemImage: "paperplane") }
        }
          .buttonStyle(.bordered).aniCeControlFeedback().controlSize(.small).disabled(!ready)
          .keyboardShortcut(.return, modifiers: .command)
      }
    }
    .padding(10)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(AniCePalette.surface(scheme)))
    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(AniCePalette.separator(scheme)))
    .onChange(of: peerKey + "|" + address) { _, _ in
      draft = model.draft(peer, address: address)
      submittedDraft = nil
    }
    .onChange(of: model.externalDraftRevision) { _, _ in
      draft = model.draft(peer, address: address)
    }
    .onChange(of: model.sending(peer)) { wasSending, isSending in
      if wasSending && !isSending, model.status(peer) == "Sent", draft == submittedDraft {
        model.saveDraft("", peer: peer, address: address, notifyExternal: false)
        draft = ""
      }
      if !isSending { submittedDraft = nil }
    }
    if simRecoveryContext == peerKey + "|" + address, model.simSelectionNeedsRecovery(peer) {
      SmsSimRecoveryView(status: model.simListingStatus(peer), enabled: model.supports(peer)) {
        model.requestSims(peer)
      }
    }
    if currentDraft.count > 1000 {
      Text("Long messages may be rejected by the carrier; Unicode text reaches the limit sooner.")
        .font(.caption).foregroundStyle(AniCePalette.warning(scheme))
    }
  }

  private func submit() {
    let bytes = draft.utf8.count
    guard !draft.isEmpty, bytes <= Int(SmsMessage.maxBodyBytes), model.supports(peer), !model.sending(peer) else { return }
    submittedDraft = draft
    model.send(peer, address: address, text: draft)
  }

  @ViewBuilder private var simPicker: some View {
    let sims = model.sims(peer)
    if sims.count >= 2 {
      Picker("Send from", selection: Binding(get: { model.simChoice(peer) }, set: { model.chooseSim(peer, $0) })) {
        Text("Phone default").tag(Int64(0))
        ForEach(sims) { entry in
          Text(smsSimLabel(entry, of: sims)).tag(entry.subscriptionId)
        }
      }.labelsHidden().controlSize(.small).frame(maxWidth: 180)
        .help("Send from").accessibilityLabel("Send from")
    } else if model.supports(peer), model.simSelectionNeedsRecovery(peer) {
      Button("Choose SIM…") {
        simRecoveryContext = peerKey + "|" + address
        model.requestSims(peer)
      }
      .buttonStyle(AniCeButtonStyle(quiet: true, compact: true))
    }
  }
}

func smsCardDateLabel(
  _ value: Date,
  now: Date = Date(),
  calendar: Calendar = .current,
  locale: Locale = .current
) -> String {
  var style: Date.FormatStyle = if calendar.isDate(value, inSameDayAs: now) {
    .dateTime.hour().minute()
  } else if calendar.component(.year, from: value) == calendar.component(.year, from: now) {
    .dateTime.month(.abbreviated).day()
  } else {
    .dateTime.year().month(.abbreviated).day()
  }
  style.calendar = calendar
  style.timeZone = calendar.timeZone
  style.locale = locale
  return value.formatted(style)
}

func smsDayHeaderLabel(
  _ value: Date,
  now: Date = Date(),
  calendar: Calendar = .current,
  locale: Locale = .current
) -> String {
  var style: Date.FormatStyle = calendar.component(.year, from: value) == calendar.component(.year, from: now)
    ? .dateTime.weekday(.wide).month(.abbreviated).day()
    : .dateTime.weekday(.wide).month(.abbreviated).day().year()
  style.calendar = calendar
  style.timeZone = calendar.timeZone
  style.locale = locale
  return value.formatted(style)
}

func smsMessageTimestampLabel(
  _ value: Date,
  now: Date = Date(),
  calendar: Calendar = .current,
  locale: Locale = .current,
  includeDateToday: Bool = false
) -> String {
  var style: Date.FormatStyle = if !includeDateToday && calendar.isDate(value, inSameDayAs: now) {
    .dateTime.hour().minute()
  } else if calendar.component(.year, from: value) == calendar.component(.year, from: now) {
    .dateTime.month(.abbreviated).day().hour().minute()
  } else {
    .dateTime.year().month(.abbreviated).day().hour().minute()
  }
  style.calendar = calendar
  style.timeZone = calendar.timeZone
  style.locale = locale
  return value.formatted(style)
}

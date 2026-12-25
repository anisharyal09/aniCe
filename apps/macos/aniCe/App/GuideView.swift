// SPDX-License-Identifier: GPL-3.0-or-later
// Renders one offline, categorized guide covering built-in capabilities across Mac and Android.
import SwiftUI

struct GuideTopicEntry: Identifiable {
  let topic: GuideTopic
  let title: String
  let summary: String
  let symbol: String
  let body: String
  var detailsTitle: String? = nil
  var detailsBody: String? = nil
  var id: GuideTopic { topic }

  @MainActor static var allEntries: [GuideTopicEntry] {
    let tray = GlobalShortcutPreferences.shared.binding(.tray).label
    let floatingKey = GlobalShortcutPreferences.shared.binding(.floatingKey).label
    let floatingKeyInput = GlobalShortcutPreferences.shared.binding(.floatingKeyInput).label
    let commandBar = GlobalShortcutPreferences.shared.binding(.commandBar).label
    return [
      GuideTopicEntry(
        topic: .pairingAndConnection,
        title: "Pairing & Connections",
        summary: "Nearby confirmation, QR scan, manual code entry, and device nicknames.",
        symbol: "laptopcomputer.and.iphone",
        body: "Pair in Devices. For nearby pairing, compare all six digits on both screens and confirm on both. With Manual pair, scan the Mac’s QR code or enter its PIN on the phone. If the phone says this Mac isn’t offering comparison, choose Find nearby here and retry—or use Manual pair.\n\nKeep Auto connect on in Devices (especially on Android) so aniCe reconnects reliably after locking the phone, switching apps, or clearing recents without manual retries. Phone setup uses a one-time Android approval—keep phone Bluetooth (and Location, if prompted) on with this Mac open and unlocked. If Android reports a Bluetooth service cache error (GATT status 242) after disconnecting from this Mac, aniCe refreshes Android’s Bluetooth cache once automatically; pairing stays saved, so choose Connect here and tap Connect again on the phone (or toggle phone Bluetooth off and on if it persists). To set up Wi-Fi automatically, enable Use local network automatically in Settings → Connection on both devices.\n\nTo rename this Mac, open This device → Edit name. To give a phone a private nickname, use the pencil beside its name or expand the phone under Trust and saved devices. The nickname stays on this Mac; it never changes the phone’s own name."
      ),
      GuideTopicEntry(
        topic: .temporaryDevices,
        title: "Temporary devices",
        summary: "Short-lived LAN sessions for File Transfer and manual Clipboard without saving trust.",
        symbol: "clock",
        body: "On Mac, open Devices → Temporary device, choose a session length (15 min, 30 min, 1 hour, or Until ended), and show a QR code or six-digit code. On Android, open Devices → Connect temporary Mac (or Home → Connect temporary Mac while unpaired) to scan the QR code or enter the code, then tap Approve on both devices. One temporary device can be connected at a time.\n\nTemporary sessions work over the local network only, keep trust in memory only, and do not affect any primary paired device. Only File Transfer and manual Send text are available: automatic file receive, automatic clipboard sync, clipboard history, Open Link in Mac, Edge Drop history persistence, and remote control/audio/mirroring are disabled. When both a primary device and a temporary device are connected, Send files and Edge Drop ask which device to target.\n\nOn Android, an active temporary session keeps a silent Temporary session notification with a Disconnect button so switching apps or opening Recents keeps it connected. At expiry, active file transfers have up to 5 minutes to finish (or cancel after 15 seconds without progress) before disconnecting. Ending the session, Mac sleep, quitting the app, or resetting identity wipes all temporary keys and state immediately."
      ),
      GuideTopicEntry(
        topic: .permissions,
        title: "Permissions & access",
        summary: "Capabilities stay inactive until their matching Mac or phone permission is granted.",
        symbol: "checkmark.shield",
        body: "Open Settings → Permissions in aniCe on the device that needs access. On Mac, Event Posting is optional and only needed for Control Mac and Lock Mac; grant it in Privacy & Security → Accessibility (Device Control and Data Access on macOS 27.0–27.2, or System & App Protection Override on macOS 27.3+, where you must also turn on Control Your Entire Mac and All Apps). Screen Recording is used by Desk Deck full-screen screenshots. System Audio Recording is used by Audio Sharing. Notifications and automatic pasteboard reading are separate.\n\nMac builds store this Mac’s device identity signing key in the login Keychain to sign pairing and authenticate encrypted sessions. macOS may prompt for Keychain access when opening aniCe or connecting—choose Always Allow for the verified app copy so it doesn’t prompt repeatedly; updates with a different signature can prompt again, and denying blocks encrypted connections.\n\nOn the phone, Permissions covers SMS, SIM selection, Find Phone notifications, Notification Access, SIM-call controls, optional caller ID and Do Not Disturb. Bluetooth, camera, Microphone (required by Android for Phone Audio playback capture—only eligible app audio is sent, never microphone audio, screen pixels or video) and Phone Audio screen-capture consent are requested when needed. Return to aniCe after changing access so the status can refresh."
      ),
      GuideTopicEntry(
        topic: .openLinkInMac,
        title: "Open Link in Mac",
        summary: "Launch http or https links from your phone straight into your Mac browser.",
        symbol: "safari",
        body: "Connect a trusted Mac, then select a single http or https link on your phone and choose Send to Mac, or use Share → Send to Mac. Tapping Open in Mac launches it directly in your Mac’s default browser without overwriting your Mac clipboard; Send as clipboard copies it instead. Open in Mac requires support on the connected Mac. A successful request confirms the browser handoff, not that the page loaded."
      ),
      GuideTopicEntry(
        topic: .filesAndEdgeDrop,
        title: "Send files & Edge Drop",
        summary: "Encrypted batches up to 128 files, phone Share sheet, and Mac Edge Drop.",
        symbol: "arrow.up.doc",
        body: "Open Features → Send files to send a batch of 1–128 files. On your phone, you can also use Share → Send to Mac. On Mac, drag local Finder files to the Edge Drop edge chosen in Settings → File transfer. Edge Drop accepts files, not folders.\n\nChoose Automatically receive files per sender and set the save folder in Mac Settings → File transfer or in the phone’s Send files panel. Without auto-receive, the receiver reviews the offer.\n\n\(TransferApprovalInfo.summary)\n\n\(TransferApprovalInfo.details)\n\nLocal network is faster than Bluetooth. Interrupted transfers keep resume checkpoints for up to 15 minutes. Reconnect to the same peer; after local-network loss, continuing over Bluetooth needs your approval."
      ),
      GuideTopicEntry(
        topic: .clipboardAndQuickSend,
        title: "Clipboard & Quick Settings tile",
        summary: "Manual or auto text sync, phone selection menu, and Send to Mac Quick Settings tile.",
        symbol: "doc.on.clipboard",
        body: "Use Clipboard → Send clipboard or paste text manually. For automatic sharing, turn it on for the peer on both devices. Android can read the clipboard only while aniCe has input focus.\n\nAdd the Send to Mac tile from Settings → Clipboard, Clipboard → Share → More options (Android 13+), or Quick Settings → Edit to send your clipboard to Mac from the notification shade. The tile opens a panel showing size and sensitivity, then waits for Send to Mac. Sensitive items marked by the phone ask for confirmation. To open a link in the Mac browser, use the phone’s text selection or Share menu instead."
      ),
      GuideTopicEntry(
        topic: .pasteTrayAndPins,
        title: "Clipboard history & Quick Paste Tray",
        summary: "Device-local history filters, Mac pinned snippets, and tray shortcut.",
        symbol: "tray.full",
        body: "Enable Keep clipboard history separately on each device to save eligible text locally. History capacity is 20, 50 or 100 items; Mac pins are kept separately within 100 clips overall. Android has All/Mac/Phone filters; Mac also has Pinned. Open the Mac Paste tray from the menu bar or \(tray) to search, pin and copy saved clips. On Mac, Clipboard → History also provides Undo/Redo and a collection pause; pausing history does not pause sharing."
      ),
      GuideTopicEntry(
        topic: .controlMac,
        title: "Control Mac (from phone)",
        summary: "Use your phone screen and keyboard as a wireless Mac trackpad and keyboard.",
        symbol: "keyboard.badge.ellipsis",
        body: "Connect over Bluetooth, open phone Features → Control Mac and tap Start control. If access is blocked, open Settings → Permissions → Event Posting in aniCe on Mac. On macOS 27.3+, approve aniCe in Privacy & Security → System & App Protection Override and enable Control Your Entire Mac and All Apps (restart aniCe if it still shows blocked).\n\nMove with one finger, tap to click, or hold and move to drag. Move two fingers to scroll or tap with two fingers to right-click. Type with the phone keyboard; Live typing also sends text as you compose it. Clear only resets the phone editor. If you move the text cursor on Mac or change documents, stop and start control before typing again."
      ),
      GuideTopicEntry(
        topic: .controlAndroidAndFloatingKey,
        title: "Control Android & Floating Key",
        summary: "Use your Mac keyboard and trackpad on the phone, with a floating shortcut.",
        symbol: "keyboard",
        body: "Pair in aniCe and in system Bluetooth Settings, then choose Link device in Mac Features → Control Android. Click the trackpad to start pointer and keyboard control. Turn off Use keyboard and trackpad together for separate input areas.\n\nUse \(floatingKey) to show or hide Floating Key and \(floatingKeyInput) to start or stop typing through it. You can change both in Mac Settings → Shortcuts. When the controls have focus, ⌘⇧Esc stops input."
      ),
      GuideTopicEntry(
        topic: .macDeskDeck,
        title: "Mac Desk Deck (from phone)",
        summary: "Live Mac CPU/memory/thermal meters, quick actions, audio output, and approved apps.",
        symbol: "slider.horizontal.3",
        body: "Open phone Features → Mac Desk Deck for CPU, memory, thermal pressure and battery. If readings are stale, open Details and tap Refresh readings. Ping Mac works independently of the readings.\n\nOn compatible Macs, Screenshot offers Full screen (requires Mac Screen Recording) and Selected area. Images stay on the Mac. With an updated Mac, Open Mac trackpad for selection is optional and needs Bluetooth and Mac Event Posting access. The phone trackpad closes when the selection ends. Allow app shortcuts in Mac Settings → Desk Deck and choose the DND Shortcut in Mac Settings → Do Not Disturb.\n\nDetails → Keep awake while charging applies only while Desk Deck is visible and the phone has external power."
      ),
      GuideTopicEntry(
        topic: .nowPlayingAndAudio,
        title: "Now Playing & audio output",
        summary: "Track details, artwork, player selection and supported playback and volume controls.",
        symbol: "music.note",
        body: "Open Features → Now Playing to control Mac playback. Android Home, Mac Overview and the Mac menu bar also offer playback controls when available. Check Mac Playback setup if your player needs access. Artwork needs a local-network connection; audio stays on the Mac.\n\nOutput volume changes the Mac’s audio output; player volume changes only the selected player. Phone volume buttons can adjust supported Mac output while the playback panel is active. Phone notification and lock-screen controls need Android background connection setup."
      ),
      GuideTopicEntry(
        topic: .audioSharing,
        title: "Audio Sharing (Beta)",
        summary: "Stream Mac system audio to your phone or share eligible phone media to your Mac over LAN.",
        symbol: "headphones",
        body: "Audio Sharing requires a local-network connection (automatic over Bluetooth when enabled on both devices, or manual Allow on Mac and Connect on Android). Only one direction can run at a time.\n\nMac → Phone: On Android, allow Mac audio and connect headphones (confirm Bluetooth or USB routes if prompted) or enable phone speaker fallback to play out loud through the phone speaker. On Mac, choose Prepare system audio… (granting System Audio Recording if prompted), then Start listening. Also play through Mac speakers is off by default; Android Playback options offer Balanced or Lower delay buffering.\n\nPhone → Mac (Phone Audio): On Mac, enable Allow audio from this phone (off by default). On Android, tap Share phone audio, allow Android’s Microphone permission (required for playback capture), and approve the single-use screen-capture prompt. Only eligible app audio is sent—never microphone audio, screen pixels or video; calls and opted-out apps are excluded, and phone playback stays unmuted."
      ),
      GuideTopicEntry(
        topic: .screenMirroring,
        title: "Screen Mirroring",
        summary: "View an Android screen in a resizable Mac window over the local network.",
        symbol: AppFeature.screenMirroring.symbol,
        body: "Connect your paired devices over LAN and open Features → Screen Mirroring. Built-in Screen Mirroring runs inside aniCe’s own end-to-end encrypted LAN session, needs no USB debugging, and asks for screen-capture consent on Android each time. Choose Request mirroring on Mac, or Start mirroring on Android. To hear eligible app audio on Mac, select Include phone audio on Android before starting, then use the viewer’s speaker button. Playback on the phone continues.\n\nLink the same phone in Control Android, and the viewer keeps phone control active whenever its window has focus—hiding the Mac arrow over the video and staying active across Back, Home, Recents, and the speaker button. Use the viewer’s Control options menu for Type clipboard, Pointer speed, Scroll speed, and Reverse vertical pointer. Press ⌘⇧Esc or choose Pause to pause control. Close the viewer to stop mirroring. Phone Audio must stop before you can mirror the screen.\n\nFor smoother video, scrolling, and 1:1 mouse/keyboard navigation, enable scrcpy in Advanced; once ready, scrcpy appears first as Recommended in Screen Mirroring on both Mac and Android."
      ),
      GuideTopicEntry(
        topic: .advancedScrcpy,
        title: "Advanced: scrcpy (USB & Wireless ADB)",
        summary: "Optional ADB mirroring in a separate window with 1:1 mouse touch, smooth scrolling, and audio.",
        symbol: "wrench.and.screwdriver",
        body: "Enable Show Advanced tools in sidebar under Settings → Features → Advanced, or choose Set up scrcpy in Advanced inside Features → Screen Mirroring. Built-in Screen Mirroring stays unchanged and needs no developer options.\n\naniCe detects an existing scrcpy + adb installation on your Mac or downloads the latest official macOS release from GitHub into Application Support with SHA-256 verification. Nothing is bundled in aniCe’s app download.\n\nFirst-time Android setup can be tedious: unlock Developer options (Settings → About phone → tap Build number 7 times), then enable USB debugging (or Wireless debugging on Android 11+). Plug in a USB cable and tap Allow USB debugging on your phone, or open Pair over Wi-Fi… to pair with a 6-digit code and connect over the same Wi-Fi network. For USB-connected phones, Use wirelessly enables wireless ADB so you can unplug the cable.\n\nOnce ready, you can start or stop scrcpy from Advanced, from Features → Screen Mirroring, from the Command Bar (scrcpy / scrcpy stop), or directly from Android’s Screen Mirroring panel. Choose audio forwarding (Android 11+), Turn phone screen off, Always on top, resolution, frame rate, and bitrate options. Active sessions also show a notification with a Stop button. Closing aniCe stops scrcpy windows started from Advanced.\n\nTransport security: scrcpy uses ADB rather than aniCe’s built-in LAN encryption. Direct USB uses per-host RSA authorization, Android 11+ Wireless Debugging (Pair over Wi-Fi…) uses ADB TLS encryption, and Use wirelessly (adb tcpip 5555) uses unencrypted local TCP ADB—only use that mode on trusted private Wi-Fi."
      ),
      GuideTopicEntry(
        topic: .messagesAndSms,
        title: "Messages & SMS relay",
        summary: "Read SMS conversations on Mac and reply directly through your phone’s SIM.",
        symbol: "message",
        body: "Grant SMS access in the phone’s aniCe Messages panel, then browse conversations, search and send replies over an existing connection. For alerts on this Mac, allow notifications in aniCe Settings → Permissions; conversations still update here without them. Choose SIM requests an optional active-SIM list; missing Phone state access is recovered in phone Settings → Permissions → SIM selection. Default-SIM sending does not need that list. The Mac Messages gear opens per-phone notification settings and Connection details inline. Radio acceptance is not recipient delivery; an unconfirmed reply may have been sent and is not retried automatically."
      ),
      GuideTopicEntry(
        topic: .notificationsAndCalls,
        title: "Mirrored notifications & call controls",
        summary: "Choose which alerts appear on Mac and what to do when a call action fails.",
        symbol: "bell.badge",
        body: "On your phone, open Settings → Notification sync and allow Notification Access—required for both regular alerts and third-party app call alerts (such as WhatsApp or Discord). Use Select apps for regular alerts. Mirror incoming calls adds supported call alerts from apps outside that list while Notification Access is enabled. Turning it off still allows alerts from selected apps.\n\nPhone state and Answer phone calls are for SIM-call controls. Call log and Contacts add optional SIM caller ID. With apps like WhatsApp, Android and the source app decide whether Answer or Decline works.\n\nRequest sent to phone confirms dispatch only. If the call is still ringing or aniCe can’t confirm the action, use the phone. Call audio stays on the phone. If no alerts arrive, check the connection in Devices, Notification sync on the phone, and notification and Focus settings on Mac."
      ),
      GuideTopicEntry(
        topic: .dndSync,
        title: "Do Not Disturb sync",
        summary: "Sync phone Do Not Disturb changes to macOS Focus using Apple Shortcuts.",
        symbol: "moon",
        body: "On the phone, allow Do Not Disturb access and enable Sync phone DND to Mac in Settings → Do Not Disturb. Create and choose separate On and Off Shortcuts in Mac Settings → Do Not Disturb. Connected phone DND changes run the matching Shortcut; disconnected changes are not replayed. Desk Deck’s DND button uses a separate Mac-local toggle Shortcut. Mac Focus changes are not synced back to the phone."
      ),
      GuideTopicEntry(
        topic: .findDeviceAndPing,
        title: "Find Device & Ping Mac",
        summary: "Ring a connected phone or request a Mac notification from Desk Deck.",
        symbol: "iphone.radiowaves.left.and.right",
        body: "With a live connection, Mac Features → Find Device rings the phone for up to 60 seconds or until stopped. Phone Settings → Permissions → Find Phone notifications controls incoming alert access. Ping Mac in phone Desk Deck requests a native Mac notification even when telemetry is stale. Alarm volume, Do Not Disturb and macOS Focus can limit alerts. Find Device does not track location, wake a sleeping Mac or start a stopped app."
      ),
      GuideTopicEntry(
        topic: .commandBar,
        title: "Command Bar & Shortcuts",
        summary: "Keyboard-first status, quick actions, and navigation from anywhere on Mac.",
        symbol: "terminal",
        body: "Press \(commandBar) anywhere on this Mac while aniCe is running. In aniCe, press ⌘K or open Command Bar… from the Navigate menu. Start with status, find, or open messages. Drag the bar to move it, or use the chevron to hide or show suggestions when the prompt is empty.\n\nUse ↑ and ↓ to highlight a row, Tab to complete a command, Return to run, and Esc or an outside click to dismiss. Actions that make changes require an explicit selection or exact command; sending sensitive clipboard items and disconnecting ask for inline confirmation.\n\nUse ⌘[ and ⌘] to go back and forward. Inside the main window, ⌘1–⌘5 switch destinations, ⌃Tab and ⌃⇧Tab cycle sections, Tab and Shift+Tab move focus across controls, and Space or Return activates a focused button. Esc closes an open feature panel.",
        detailsTitle: "All built-in commands",
        detailsBody: "• Status & discovery: status (s, st), peers (ls), bluetooth (when Bluetooth access or radio needs attention)\n• Device actions: find [peer] (ring, ping), clip send (cs), clip pause [11m|21m|45m|3h|9h|until] (cp), clip resume, media (play, pp), msg <number> <message> (sms send, send message), mirror (mirror start), mirror stop, mirror cancel, scrcpy (scrcpy start), scrcpy stop, audio start (listen), audio stop\n• Connections: connect [peer], disconnect, lan on [peer] (lan connect), lan off (lan disconnect), pause [duration|until], resume, pair\n• Transfers: review (incoming, accept) and transfer decline (decline, reject) when an offer is pending\n• Floating tools & navigation: tray, kbd, open overview, open devices, open features, open messages, open files, open clipboard, open mirroring, open audio, open control, open playback, open find, open advanced, open settings, open about, guide, minimize, support"
      ),
      GuideTopicEntry(
        topic: .companionAndShortcuts,
        title: "Menu bar, Quick access & Settings",
        summary: "Quick access, sidebar/menu-bar pins, global shortcuts, Glass, and updates.",
        symbol: "square.grid.2x2",
        body: "Right-click any feature on Mac or long-press on the phone to add it to Quick access or reorder the list. Mac feature menus also pin tools separately to the sidebar or menu bar. Closing the Mac window leaves its menu-bar companion running.\n\nMac Settings → Shortcuts lists Command Bar (\(commandBar)), Clipboard tray (\(tray)), Floating Key (\(floatingKey)) and \(GlobalShortcutAction.floatingKeyInput.title) (\(floatingKeyInput)). Click a name to see its Guide topic. Use Settings → Appearance for theme, Native Glass and text size, Settings → General → Startup for opt-in Open aniCe at login, and Settings → Features → Advanced for ADB and scrcpy tools.\n\nIn Settings → Updates, choose What’s new, when available, for offline highlights from the installed Mac build. Use Check for updates to look for a newer version. More options includes automatic checks, and you can opt into beta releases. Review the release notes before installing."
      ),
    ]
  }
}

private struct GuideFilterMinYKey: PreferenceKey {
  static let defaultValue: CGFloat = .infinity
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct GuideView: View {
  let initialTopic: GuideTopic?
  @State private var selectedCategory: GuideCategory = .all
  @State private var expandedTopics: Set<GuideTopic>
  @State private var filterPinned = false
  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0

  init(initialTopic: GuideTopic?) {
    self.initialTopic = initialTopic
    _expandedTopics = State(initialValue: Set([initialTopic].compactMap { $0 }))
  }

  private var visibleCategories: [GuideCategory] {
    selectedCategory == .all ? GuideCategory.allCases.filter { $0 != .all } : [selectedCategory]
  }

  var body: some View {
    ScrollViewReader { proxy in
      AniCeScrollView {
        let entries = GuideTopicEntry.allEntries
        VStack(alignment: .leading, spacing: 18) {
          header
          filterBar
            .opacity(filterPinned ? 0 : 1)
            .accessibilityHidden(filterPinned)
            .allowsHitTesting(!filterPinned)
            .background {
              GeometryReader { geo in
                Color.clear.preference(key: GuideFilterMinYKey.self, value: geo.frame(in: .named("guideScroll")).minY)
              }
            }
          ForEach(visibleCategories) { category in
            let categoryEntries = entries.filter { $0.topic.category == category }
            if !categoryEntries.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text(category.rawValue)
                  .font(.system(size: 12.5 * fontScale, weight: .semibold))
                  .foregroundStyle(AniCePalette.secondaryText(scheme))
                  .padding(.leading, 2)
                VStack(spacing: 0) {
                  ForEach(Array(categoryEntries.enumerated()), id: \.element.id) { index, entry in
                    topicRow(entry)
                      .id(entry.topic)
                    if index < categoryEntries.count - 1 {
                      AniCePalette.separator(scheme)
                        .opacity(0.6)
                        .frame(height: 0.5)
                        .padding(.leading, 56)
                        .padding(.trailing, 14)
                    }
                  }
                }
                .background(AniCePalette.surface(scheme), in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
              }
            }
          }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .coordinateSpace(name: "guideScroll")
      .onPreferenceChange(GuideFilterMinYKey.self) { minY in
        let pinned = minY < 8
        if pinned != filterPinned { filterPinned = pinned }
      }
      .overlay(alignment: .top) {
        if filterPinned {
          VStack(alignment: .leading, spacing: 8) {
            filterBar
              .padding(.horizontal, 24)
            AniCePalette.separator(scheme).opacity(0.45).frame(height: 0.5)
          }
          .padding(.top, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(AniCePalette.background(scheme))
        }
      }
      .task {
        guard let initialTopic, initialTopic != .pairingAndConnection else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.2)) {
          proxy.scrollTo(initialTopic, anchor: .center)
        }
      }
    }
  }

  private var header: some View {
    let allExpanded = expandedTopics.count == GuideTopic.allCases.count
    return HStack(spacing: 10) {
      Image(systemName: "questionmark.circle")
        .font(.system(size: 18 * fontScale, weight: .semibold))
        .foregroundStyle(AniCePalette.accent(scheme))
      Text("aniCe Guide")
        .font(.system(size: 20 * fontScale, weight: .semibold))
        .foregroundStyle(AniCePalette.primaryText(scheme))
      Spacer()
      Button(allExpanded ? "Collapse all" : "Expand all") {
        expandedTopics = allExpanded ? [] : Set(GuideTopic.allCases)
      }
      .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 4))
      .font(.system(size: 12.5 * fontScale, weight: .medium))
      .foregroundStyle(AniCePalette.accent(scheme))
      .help(allExpanded ? "Collapse all Guide sections" : "Expand all Guide sections")
    }
  }

  private var filterBar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 6) {
        ForEach(GuideCategory.allCases, id: \.self) { category in
          categoryChip(category)
        }
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 110 * fontScale))], alignment: .leading, spacing: 6) {
        ForEach(GuideCategory.allCases, id: \.self) { category in
          categoryChip(category)
        }
      }
    }
  }

  private func categoryChip(_ category: GuideCategory) -> some View {
    let selected = selectedCategory == category
    return Button {
      selectedCategory = category
    } label: {
      Text(category.rawValue)
        .font(.system(size: 12 * fontScale, weight: selected ? .semibold : .regular))
        .foregroundStyle(selected ? AniCePalette.primaryText(scheme) : AniCePalette.secondaryText(scheme))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(selected ? AniCePalette.subtleAccent(scheme) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(AniCeHoverButtonStyle())
    .accessibilityLabel(category.rawValue)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func topicRow(_ entry: GuideTopicEntry) -> some View {
    let highlighted = initialTopic == entry.topic
    return DisclosureGroup(isExpanded: Binding(get: { expandedTopics.contains(entry.topic) }, set: { expanded in
      if expanded { expandedTopics.insert(entry.topic) }
      else { expandedTopics.remove(entry.topic) }
    })) {
      VStack(alignment: .leading, spacing: 10) {
        Text(entry.body)
          .font(.system(size: 12 * fontScale))
          .lineSpacing(3)
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)

        if let detailsTitle = entry.detailsTitle, let detailsBody = entry.detailsBody {
          DisclosureGroup(detailsTitle) {
            Text(detailsBody)
              .font(.system(size: 12 * fontScale))
              .lineSpacing(3)
              .foregroundStyle(AniCePalette.secondaryText(scheme))
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
              .padding(.top, 4)
          }
          .disclosureGroupStyle(ClickableDisclosureStyle())
          .font(.system(size: 12 * fontScale, weight: .medium))
          .foregroundStyle(AniCePalette.primaryText(scheme))
        }
      }
      .padding(.leading, 48)
      .padding(.trailing, 8)
      .padding(.top, 4)
      .padding(.bottom, 2)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: entry.symbol)
          .font(.system(size: 14 * fontScale))
          .foregroundStyle(highlighted ? AniCePalette.accent(scheme) : AniCePalette.secondaryText(scheme))
          .frame(width: 20)
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.title)
            .font(.system(size: 13 * fontScale, weight: .medium))
            .foregroundStyle(AniCePalette.primaryText(scheme))
          Text(entry.summary)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
      }
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(highlighted ? AniCePalette.subtleAccent(scheme).opacity(0.6) : .clear)
    .overlay(alignment: .leading) {
      if highlighted {
        AniCePalette.accent(scheme)
          .frame(width: 2.5)
      }
    }
  }
}

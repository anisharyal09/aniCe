// SPDX-License-Identifier: GPL-3.0-or-later
// Routes keyboard Command Bar queries and CLI-style commands onto existing app-owned models.
import AppKit
import Foundation
import Observation

enum MinimizeWindowOutcome: Equatable {
  case minimized
  case fullScreen
  case notOpen
}

@Observable @MainActor final class CommandRouter {
  private let discovery: MacDiscoveryModel
  private let pairing: MacPairingModel
  private let session: MacSessionModel
  private let lan: MacLanSessionModel
  private let connectionPause: MacConnectionPauseModel
  private let phonePower: MacPhonePowerModel
  private let findDevice: MacFindDeviceModel
  private let clipboard: MacClipboardModel
  private let transfer: MacTransferModel
  private let playback: MacPlaybackModel
  private let keyboardTrackpad: MacKeyboardTrackpadModel
  private let floatingKeyboard: FloatingKeyboardController
  private let navigation: ConnectionNavigation
  private let screenMirroring: MacScreenMirroringModel?
  private let advanced: MacAdvancedModel?
  private let audioSharing: MacAudioSharingModel?
  private let phoneAudio: MacPhoneAudioModel?
  private let sms: MacSmsModel?
  private let guestLan: GuestLanModel?
  private let guestTransfer: MacTransferModel?
  private let guestClipboard: MacClipboardModel?
  private let openMainWindow: @MainActor () -> Void
  private let minimizeMainWindow: @MainActor () -> MinimizeWindowOutcome
  private let togglePasteTray: @MainActor () -> Void
  private let openSupport: @MainActor () -> Void

  init(
    discovery: MacDiscoveryModel,
    pairing: MacPairingModel,
    session: MacSessionModel,
    lan: MacLanSessionModel,
    connectionPause: MacConnectionPauseModel,
    phonePower: MacPhonePowerModel,
    findDevice: MacFindDeviceModel,
    clipboard: MacClipboardModel,
    transfer: MacTransferModel,
    playback: MacPlaybackModel,
    keyboardTrackpad: MacKeyboardTrackpadModel,
    floatingKeyboard: FloatingKeyboardController,
    navigation: ConnectionNavigation,
    screenMirroring: MacScreenMirroringModel? = nil,
    advanced: MacAdvancedModel? = nil,
    audioSharing: MacAudioSharingModel? = nil,
    phoneAudio: MacPhoneAudioModel? = nil,
    sms: MacSmsModel? = nil,
    guestLan: GuestLanModel? = nil,
    guestTransfer: MacTransferModel? = nil,
    guestClipboard: MacClipboardModel? = nil,
    openMainWindow: @escaping @MainActor () -> Void,
    minimizeMainWindow: @escaping @MainActor () -> MinimizeWindowOutcome = {
      let openMain = NSApp.windows.filter { $0.isAniCeMainWindow && $0.isVisible && !$0.isMiniaturized }
      guard !openMain.isEmpty else { return .notOpen }
      let minimizable = openMain.filter {
        $0.styleMask.contains(.miniaturizable) && !$0.styleMask.contains(.fullScreen)
      }
      guard !minimizable.isEmpty else { return .fullScreen }
      CommandBarController.shared.hide()
      DispatchQueue.main.async {
        for window in minimizable where window.isVisible && !window.isMiniaturized {
          window.miniaturize(nil)
        }
      }
      return .minimized
    },
    togglePasteTray: @escaping @MainActor () -> Void,
    openSupport: @escaping @MainActor () -> Void = { NSWorkspace.shared.open(AniCeSupport.url) }
  ) {
    self.discovery = discovery
    self.pairing = pairing
    self.session = session
    self.lan = lan
    self.connectionPause = connectionPause
    self.phonePower = phonePower
    self.findDevice = findDevice
    self.clipboard = clipboard
    self.transfer = transfer
    self.playback = playback
    self.keyboardTrackpad = keyboardTrackpad
    self.floatingKeyboard = floatingKeyboard
    self.navigation = navigation
    self.screenMirroring = screenMirroring
    self.advanced = advanced
    self.audioSharing = audioSharing
    self.phoneAudio = phoneAudio
    self.sms = sms
    self.guestLan = guestLan
    self.guestTransfer = guestTransfer
    self.guestClipboard = guestClipboard
    self.openMainWindow = openMainWindow
    self.minimizeMainWindow = minimizeMainWindow
    self.togglePasteTray = togglePasteTray
    self.openSupport = openSupport
  }

  private var androidPeers: [DeviceIdentity] {
    pairing.peers.map(\.peer).filter { $0.platform == "android" }
  }

  private func displayName(for peer: DeviceIdentity) -> String {
    PeerNames.shared.displayName(peer)
  }

  private var activeGuestName: String? {
    guard let guestLan, guestLan.phase != .idle else { return nil }
    return guestLan.authenticatedPeer?.deviceName ?? guestLan.pendingPeer?.deviceName
  }

  private var guestTimeSummary: String {
    guard let guestLan else { return "" }
    if guestLan.draining { return "Draining" }
    if guestLan.ttlMinutes == 0 { return "Until ended" }
    guard let remaining = guestLan.remainingSeconds else { return "\(guestLan.ttlMinutes)m" }
    let minutes = max(1, (remaining + 59) / 60)
    return "\(minutes)m left"
  }

  private var guestStateSummary: String {
    guard let guestLan else { return "Disconnected" }
    switch guestLan.state {
    case "Secured": return "Secured"
    case "Connecting": return "Connecting"
    case "Draining": return "Draining"
    default: return guestLan.phase == .reconnecting ? "Paused" : "Waiting"
    }
  }

  private var primaryPeer: DeviceIdentity? {
    if let active = lan.authenticatedPeer ?? session.authenticatedPeer ?? session.selectedPeer {
      return active
    }
    return androidPeers.first
  }

  /// Resolves an optional peer query; never auto-picks across multiple paired phones unless one is already active.
  private func resolvePeer(matching token: String?) -> (peer: DeviceIdentity?, error: String?) {
    let peers = androidPeers
    guard !peers.isEmpty else {
      return (nil, "Pair an Android device first.")
    }
    if let token, !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let needle = token.lowercased()
      let matches = peers.filter {
        displayName(for: $0).lowercased().contains(needle) ||
          $0.deviceName.lowercased().contains(needle) ||
          $0.deviceId.lowercased() == needle
      }
      if matches.count == 1 { return (matches[0], nil) }
      if matches.isEmpty { return (nil, "No paired device matching \"\(token)\".") }
      return (nil, "Multiple devices match \"\(token)\". Be more specific.")
    }
    if let active = lan.authenticatedPeer ?? session.authenticatedPeer ?? session.selectedPeer {
      return (active, nil)
    }
    if peers.count == 1 { return (peers[0], nil) }
    return (nil, "Multiple paired devices. Specify a device name.")
  }

  private func isBluetoothConnected(_ peer: DeviceIdentity) -> Bool {
    session.state == "Secured" &&
      session.authenticatedPeer?.deviceId == peer.deviceId &&
      session.authenticatedPeer?.fingerprint == peer.fingerprint
  }

  private func isLanConnected(_ peer: DeviceIdentity) -> Bool {
    lan.state == "Secured" && !lan.verifyingConnection &&
      lan.authenticatedPeer?.deviceId == peer.deviceId &&
      lan.authenticatedPeer?.fingerprint == peer.fingerprint
  }

  private func isLanVerifying(_ peer: DeviceIdentity) -> Bool {
    lan.verifyingConnection &&
      lan.authenticatedPeer?.deviceId == peer.deviceId &&
      lan.authenticatedPeer?.fingerprint == peer.fingerprint
  }

  static func peerTransportSummary(
    bluetoothConnected: Bool,
    lanConnected: Bool,
    lanVerifying: Bool,
    fallback: @autoclosure () -> String
  ) -> String {
    if bluetoothConnected && lanConnected { return "BLE + LAN" }
    if bluetoothConnected && lanVerifying { return "BLE · Checking LAN" }
    if bluetoothConnected { return "BLE" }
    if lanConnected { return "LAN" }
    return fallback()
  }

  /// Projects live BLE/LAN/pause truth using the same vocabulary as `MacSessionView` (including `Checking LAN`).
  private func connectionSummary(for peer: DeviceIdentity) -> String {
    let ownsBt = (session.authenticatedPeer ?? session.selectedPeer).map {
      $0.deviceId == peer.deviceId && $0.fingerprint == peer.fingerprint
    } ?? (androidPeers.count == 1)
    let ownsLan = lan.authenticatedPeer.map {
      $0.deviceId == peer.deviceId && $0.fingerprint == peer.fingerprint
    } ?? false
    if ownsBt, let paused = session.connectionPauseStatus { return paused }
    if ownsLan, lan.verifyingConnection {
      return (ownsBt && session.state == "Secured") ? "Connected · Checking LAN" : "Checking LAN"
    }
    let presentation = ConnectionPresentation(
      bluetooth: ownsBt ? session.state : "Disconnected",
      lan: ownsLan ? lan.state : "Disconnected",
      bluetoothAllowing: ownsBt && session.allowing,
      lanAllowing: ownsLan && lan.allowing,
      automatic: ownsBt && session.automatic
    )
    if presentation.connected { return "Connected" }
    if let mirrored = connectionPause.status(for: peer) { return mirrored }
    return presentation.summary
  }

  var liveFindFeedback: (title: String, detail: String, tone: CommandResultTone)? {
    guard let peer = findDevice.feedbackPeer, findDevice.feedbackKey != "find_idle" else { return nil }
    let name = displayName(for: peer)
    let key = findDevice.feedbackKey
    let detail = MacFindDeviceNotifier.text(key)
    switch key {
    case "find_waiting":
      return ("Ringing \(name)…", detail, .neutral)
    case "find_submitted":
      return ("Ringing \(name)", detail, .success)
    default:
      return ("Find \(name)", detail, .warning)
    }
  }

  // MARK: - Declarative Command Catalog

  func allSpecs() -> [CommandSpec] {
    var specs: [CommandSpec] = []

    if discovery.session.recovery == .permissionSettings || discovery.session.recovery == .bluetoothSettings {
      let needsPermission = discovery.session.recovery == .permissionSettings
      specs.append(CommandSpec(
        id: "permissions.bluetooth",
        verb: "bluetooth",
        aliases: ["permissions"],
        title: needsPermission ? "Allow Bluetooth Access" : "Turn On Bluetooth",
        subtitle: needsPermission ? "Open System Settings to allow Bluetooth for aniCe" : "Open System Settings to turn on Bluetooth",
        symbol: "exclamationmark.triangle",
        isMutatingOrRemote: false,
        availability: .available,
        priority: 110
      ))
    }

    if let offer = transfer.pendingOffer {
      specs.append(CommandSpec(
        id: "transfer.review",
        verb: "review",
        aliases: ["incoming", "accept"],
        title: "Review incoming files",
        subtitle: "\(offer.files.count) files from \(offer.peerName)",
        symbol: "tray.and.arrow.down",
        isMutatingOrRemote: false,
        availability: .available,
        priority: 100
      ))
      specs.append(CommandSpec(
        id: "transfer.decline",
        verb: "transfer decline",
        aliases: ["decline", "reject"],
        title: "Decline incoming files",
        subtitle: "Reject \(offer.files.count) files from \(offer.peerName)",
        symbol: "xmark.circle",
        isMutatingOrRemote: true,
        availability: .available,
        priority: 40
      ))
    }

    specs.append(CommandSpec(
      id: "status",
      verb: "status",
      aliases: ["s", "st"],
      title: "Connection status",
      subtitle: "Show active phone, Bluetooth, LAN, battery, and media",
      symbol: "waveform.path.ecg",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 90
    ))

    specs.append(CommandSpec(
      id: "peers",
      verb: "peers",
      aliases: ["ls"],
      title: "Paired devices",
      subtitle: "List trusted Android phones and transport states",
      symbol: "laptopcomputer.and.iphone",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 75
    ))

    let findAvailability: CommandAvailability
    let findTitle: String
    if let peer = primaryPeer {
      let name = displayName(for: peer)
      findTitle = "Ring \(name)"
      if findDevice.busy {
        findAvailability = .unavailable("Find request already in progress")
      } else if findDevice.canFind(peer) {
        findAvailability = .available
      } else if findDevice.connected(peer) {
        findAvailability = .unavailable("Not available on \(name)")
      } else {
        findAvailability = .unavailable("Device offline")
      }
    } else {
      findTitle = "Ring phone"
      findAvailability = .unavailable("Pair a phone first")
    }
    specs.append(CommandSpec(
      id: "find",
      verb: "find",
      aliases: ["ring", "ping"],
      title: findTitle,
      subtitle: "Send a Find Device ring alert",
      symbol: "bell.badge",
      isMutatingOrRemote: true,
      availability: findAvailability,
      usage: "find [peer]",
      priority: 85
    ))

    let clipAvailability: CommandAvailability
    let clipSubtitle: String
    if let target = clipboard.selected {
      if clipboard.supports(target) {
        clipAvailability = .available
        clipSubtitle = "Send current clipboard text to \(displayName(for: target))"
      } else {
        clipAvailability = .unavailable("Connect \(displayName(for: target)) to send clipboard")
        clipSubtitle = "Send current clipboard text"
      }
    } else {
      clipAvailability = .unavailable("No target phone connected")
      clipSubtitle = "Send current clipboard text"
    }
    specs.append(CommandSpec(
      id: "clip.send",
      verb: "clip send",
      aliases: ["cs", "clipboard send"],
      title: "Send Clipboard",
      subtitle: clipSubtitle,
      symbol: "doc.on.clipboard",
      isMutatingOrRemote: true,
      availability: clipAvailability,
      priority: 82
    ))

    if clipboard.isPaused {
      specs.append(CommandSpec(
        id: "clip.resume",
        verb: "clip resume",
        aliases: [],
        title: "Resume Clipboard Sharing",
        subtitle: "Re-enable automatic clipboard observation",
        symbol: "play.circle",
        isMutatingOrRemote: true,
        availability: .available,
        priority: 45
      ))
    } else {
      specs.append(CommandSpec(
        id: "clip.pause",
        verb: "clip pause",
        aliases: ["cp"],
        title: "Pause Clipboard Sharing",
        subtitle: "Presets: 11m, 21m, 45m, 3h, 9h, or until",
        symbol: "pause.circle",
        isMutatingOrRemote: true,
        availability: .available,
        usage: "clip pause [11m|21m|45m|3h|9h|until]",
        priority: 45
      ))
    }

    specs.append(CommandSpec(
      id: "tray",
      verb: "tray",
      aliases: ["clip tray", "paste tray"],
      title: "Clipboard Tray",
      subtitle: "Toggle the quick paste tray",
      symbol: "rectangle.stack",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 80
    ))

    specs.append(CommandSpec(
      id: "kbd",
      verb: "kbd",
      aliases: ["keyboard", "floating key"],
      title: floatingKeyboard.isVisible ? "Hide Floating Key" : "Show Floating Key",
      subtitle: keyboardTrackpad.phase == .setupNeeded ? "Link Bluetooth HID in Control Android" : "Toggle Floating Key for Android input",
      symbol: "keyboard",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 78
    ))

    let lanConnected = lan.state == "Secured" || lan.allowing
    specs.append(CommandSpec(
      id: lanConnected ? "lan.off" : "lan.on",
      verb: lanConnected ? "lan off" : "lan on",
      aliases: lanConnected ? ["lan disconnect"] : ["lan connect"],
      title: lanConnected ? "Disconnect LAN" : "Connect LAN",
      subtitle: lanConnected ? "Close local-network session" : "Allow local-network connection",
      symbol: "wifi",
      isMutatingOrRemote: true,
      availability: androidPeers.isEmpty ? .unavailable("Pair a phone first") : .available,
      priority: 70
    ))

    specs.append(CommandSpec(
      id: "connect",
      verb: "connect",
      aliases: [],
      title: "Connect Phone",
      subtitle: "Start Bluetooth and LAN connection to your phone",
      symbol: "link",
      isMutatingOrRemote: true,
      availability: androidPeers.isEmpty ? .unavailable("Pair a phone first") : .available,
      usage: "connect [peer]",
      priority: 65
    ))

    if session.state == "Secured" || lan.state == "Secured" || session.allowing || lan.allowing {
      specs.append(CommandSpec(
        id: "disconnect",
        verb: "disconnect",
        aliases: [],
        title: "Disconnect Phone",
        subtitle: "Disconnect Bluetooth and LAN sessions",
        symbol: "bolt.slash",
        isMutatingOrRemote: true,
        availability: .available,
        priority: 55
      ))
    }

    if session.connectionPauseStatus != nil {
      specs.append(CommandSpec(
        id: "resume",
        verb: "resume",
        aliases: [],
        title: "Resume Automatic Connections",
        subtitle: "Clear connection pause and allow connections",
        symbol: "play.fill",
        isMutatingOrRemote: true,
        availability: .available,
        priority: 60
      ))
    } else {
      specs.append(CommandSpec(
        id: "pause",
        verb: "pause",
        aliases: [],
        title: "Pause Connections",
        subtitle: "Pause automatic connections (e.g. pause 30m, pause 1h)",
        symbol: "pause.fill",
        isMutatingOrRemote: true,
        availability: .available,
        usage: "pause [duration|until]",
        priority: 50
      ))
    }

    let needsPlaybackPermission = (playback.playback.actions & 16) != 0
    let mediaTitle: String
    let mediaSubtitle: String
    let mediaAvailable: CommandAvailability
    if needsPlaybackPermission {
      mediaTitle = "Allow Playback Control"
      mediaSubtitle = "Grant macOS Automation permission for Now Playing"
      mediaAvailable = .available
    } else {
      mediaTitle = playback.playback.title.isEmpty ? "Play / Pause Mac Media" :
        (playback.playback.state == 1 ? "Pause \(playback.playback.title)" : "Play \(playback.playback.title)")
      mediaSubtitle = "Toggle current Mac media player"
      mediaAvailable = (!playback.playback.source.isEmpty && (playback.playback.actions & 1) != 0)
        ? .available
        : .unavailable("No controllable Mac playback snapshot")
    }
    specs.append(CommandSpec(
      id: "media",
      verb: "media",
      aliases: ["play", "pp"],
      title: mediaTitle,
      subtitle: mediaSubtitle,
      symbol: needsPlaybackPermission ? "lock.shield" : "playpause",
      isMutatingOrRemote: true,
      availability: mediaAvailable,
      priority: 48
    ))

    if let screenMirroring {
      if screenMirroring.active {
        specs.append(CommandSpec(
          id: "mirror.stop",
          verb: "mirror stop",
          aliases: ["stop mirror", "stop mirroring"],
          title: "Stop Screen Mirroring",
          subtitle: "End active built-in screen mirroring session",
          symbol: "rectangle.on.rectangle.slash",
          isMutatingOrRemote: true,
          availability: .available,
          priority: 74
        ))
      } else if screenMirroring.invitePending {
        specs.append(CommandSpec(
          id: "mirror.cancel",
          verb: "mirror cancel",
          aliases: ["cancel mirror"],
          title: "Cancel Mirroring Request",
          subtitle: "Cancel pending screen mirroring invitation",
          symbol: "xmark.circle",
          isMutatingOrRemote: true,
          availability: .available,
          priority: 74
        ))
      } else {
        let mirrorAvail: CommandAvailability = screenMirroring.canRequestMirroring
          ? .available
          : .unavailable(screenMirroring.peer == nil ? "Connect your phone over LAN first" : screenMirroring.status)
        specs.append(CommandSpec(
          id: "mirror.start",
          verb: "mirror",
          aliases: ["mirror start", "start mirror"],
          title: "Request Screen Mirroring",
          subtitle: "Request encrypted screen mirroring from your phone",
          symbol: AppFeature.screenMirroring.symbol,
          isMutatingOrRemote: true,
          availability: mirrorAvail,
          priority: 69
        ))
      }
    }

    if let advanced, advanced.advancedToolsEnabled, advanced.installation != nil {
      if !advanced.runningSerials.isEmpty {
        specs.append(CommandSpec(
          id: "scrcpy.stop",
          verb: "scrcpy stop",
          aliases: ["stop scrcpy"],
          title: "Stop scrcpy",
          subtitle: "Stop active ADB mirroring window",
          symbol: "stop.circle",
          isMutatingOrRemote: true,
          availability: .available,
          priority: 76
        ))
      } else {
        let readyDevice = bestReadyScrcpyDevice(in: advanced)
        let unavailableReason = advanced.devices.contains(where: { $0.state == .ready })
          ? "No matching ADB device — open Advanced to choose"
          : "No ready ADB device — open Advanced to connect"
        specs.append(CommandSpec(
          id: "scrcpy.start",
          verb: "scrcpy",
          aliases: ["scrcpy start", "start scrcpy"],
          title: readyDevice.map { "Start scrcpy (\($0.displayName))" } ?? "Start scrcpy",
          subtitle: "Start ADB mirroring with scrcpy",
          symbol: "play.rectangle",
          isMutatingOrRemote: true,
          availability: readyDevice != nil ? .available : .unavailable(unavailableReason),
          priority: 72
        ))
      }
    }

    if audioSharing?.busy == true || phoneAudio?.busy == true {
      specs.append(CommandSpec(
        id: "audio.stop",
        verb: "audio stop",
        aliases: ["stop audio"],
        title: "Stop Audio Sharing",
        subtitle: "End active Mac/phone audio sharing session",
        symbol: "speaker.slash",
        isMutatingOrRemote: true,
        availability: .available,
        priority: 73
      ))
    } else if let audioSharing {
      let audioReady = audioSharing.capturePrepared ? audioSharing.canStart : audioSharing.canPrepare
      specs.append(CommandSpec(
        id: "audio.start",
        verb: "audio start",
        aliases: ["listen", "start listening", "audio listen"],
        title: audioSharing.capturePrepared ? "Start Listening (Audio Sharing)" : "Prepare Audio Sharing",
        subtitle: "Stream Mac system audio to your phone",
        symbol: "headphones",
        isMutatingOrRemote: true,
        availability: audioReady ? .available : .unavailable(audioSharing.status),
        priority: 71
      ))
    }

    if let sms {
      let smsPeer = primaryPeer.flatMap { sms.connected($0) ? $0 : nil }
        ?? androidPeers.first(where: { sms.connected($0) })
      specs.append(CommandSpec(
        id: "sms.send",
        verb: "msg",
        aliases: ["sms send", "send message", "text"],
        title: "Send Message (SMS)",
        subtitle: "Send an SMS via your connected phone",
        symbol: "paperplane",
        isMutatingOrRemote: true,
        availability: smsPeer != nil ? .available : .unavailable("Connect your phone for SMS first"),
        usage: "msg <number> <message>",
        priority: 66
      ))
    }

    if let guestLan {
      if guestLan.phase != .idle {
        if let offer = guestTransfer?.pendingOffer {
          specs.append(CommandSpec(
            id: "guest.transfer.review",
            verb: "review temp",
            aliases: ["guest review"],
            title: "Review incoming temporary files",
            subtitle: "\(offer.files.count) files from \(offer.peerName)",
            symbol: "tray.and.arrow.down",
            isMutatingOrRemote: false,
            availability: .available,
            priority: 99
          ))
        }
        specs.append(CommandSpec(
          id: "guest.end",
          verb: "end temp",
          aliases: ["guest disconnect", "end guest"],
          title: "End Temporary Session",
          subtitle: "Disconnect \(activeGuestName ?? "temporary device") and wipe temporary trust",
          symbol: "clock.badge.xmark",
          isMutatingOrRemote: true,
          availability: .available,
          priority: 70
        ))
      } else {
        specs.append(CommandSpec(
          id: "guest.open",
          verb: "temp",
          aliases: ["guest", "temporary"],
          title: "Temporary Device",
          subtitle: "Open Devices to connect a temporary phone",
          symbol: "clock",
          isMutatingOrRemote: false,
          availability: .available,
          priority: 55
        ))
      }
    }

    let navTargets: [(id: String, verb: String, aliases: [String], title: String, symbol: String, priority: Int)] = [
      ("open.messages", "open messages", ["messages", "sms"], "Open Messages", "message", 68),
      ("open.files", "open files", ["files", "transfer"], "Open Send Files", "arrow.up.doc", 67),
      ("open.clipboard", "open clipboard", ["clipboard"], "Open Clipboard", "doc.on.clipboard", 64),
      ("open.devices", "open devices", ["devices"], "Open Devices", "laptopcomputer.and.iphone", 62),
      ("open.mirroring", "open mirroring", ["mirroring", "screen mirroring"], "Open Screen Mirroring", AppFeature.screenMirroring.symbol, 61),
      ("open.audio", "open audio", ["audio", "listen"], "Open Audio Sharing", "headphones", 60),
      ("open.control", "open control", ["control", "control android", "trackpad"], "Open Control Android", AppFeature.keyboardTrackpad.symbol, 59),
      ("open.overview", "open overview", ["overview", "home"], "Open Overview", "house", 58),
      ("open.playback", "open playback", ["playback", "now playing"], "Open Now Playing", AppFeature.playback.symbol, 57),
      ("open.features", "open features", ["features"], "Open Features", "square.grid.2x2", 56),
      ("open.find", "open find", ["find device"], "Open Find Device", AppFeature.findDevice.symbol, 54),
      ("open.advanced", "open advanced", ["advanced", "open scrcpy", "adb"], "Open Advanced (scrcpy)", "wrench.and.screwdriver", 53),
      ("open.settings", "open settings", ["settings"], "Open Settings", "gearshape", 52),
      ("open.about", "open about", ["about"], "Open About", "info.circle", 40),
      ("pair", "pair", ["pairing"], "Pair a Phone", "qrcode", androidPeers.isEmpty ? 95 : 63),
      ("guide", "guide", ["help"], "Open aniCe Guide", "questionmark.circle", 42)
    ]
    for target in navTargets {
      specs.append(CommandSpec(
        id: target.id,
        verb: target.verb,
        aliases: target.aliases,
        title: target.title,
        subtitle: "Open in aniCe window",
        symbol: target.symbol,
        isMutatingOrRemote: false,
        availability: .available,
        priority: target.priority
      ))
    }

    specs.append(CommandSpec(
      id: "window.minimize",
      verb: "minimize",
      aliases: ["hide", "min"],
      title: "Minimize aniCe",
      subtitle: "Minimize main aniCe window",
      symbol: "minus.rectangle",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 38
    ))
    specs.append(CommandSpec(
      id: "support",
      verb: "support",
      aliases: ["donate", "heart"],
      title: "Support aniCe",
      subtitle: "Opens in browser: getanice.app/support",
      symbol: "heart",
      isMutatingOrRemote: false,
      availability: .available,
      priority: 30
    ))

    return specs
  }

  func suggestions(for query: String) -> [CommandSpec] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let catalog = allSpecs()
    guard !trimmed.isEmpty else {
      let filtered = androidPeers.isEmpty
        ? catalog.filter { !["find", "clip.send", "clip.pause", "clip.resume", "lan.on", "lan.off", "connect", "pause", "resume", "mirror.start", "mirror.stop", "mirror.cancel", "audio.start", "audio.stop", "sms.send"].contains($0.id) }
        : catalog
      return filtered.sorted {
        if $0.priority != $1.priority { return $0.priority > $1.priority }
        return $0.title < $1.title
      }
    }

    let needle = trimmed.lowercased()
    let scored: [(spec: CommandSpec, score: Int)] = catalog.compactMap { spec in
      let score = matchScore(spec: spec, needle: needle)
      return score > 0 ? (spec, score) : nil
    }
    return scored.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      if $0.spec.priority != $1.spec.priority { return $0.spec.priority > $1.spec.priority }
      return $0.spec.title < $1.spec.title
    }.map(\.spec)
  }

  private func matchScore(spec: CommandSpec, needle: String) -> Int {
    let verb = spec.verb.lowercased()
    if verb == needle { return 1000 }
    if spec.aliases.contains(where: { $0.lowercased() == needle }) { return 950 }
    if needle.hasPrefix(verb + " ") { return 900 }
    if let firstWord = needle.split(separator: " ").first.map(String.init),
       spec.aliases.contains(where: { $0.lowercased() == firstWord }) {
      return 850
    }
    if verb.hasPrefix(needle) { return 700 }
    if spec.title.lowercased().hasPrefix(needle) { return 650 }
    if spec.aliases.contains(where: { $0.lowercased().hasPrefix(needle) }) { return 600 }
    if verb.contains(needle) || spec.title.lowercased().contains(needle) { return 400 }
    if spec.subtitle.lowercased().contains(needle) { return 200 }
    if isSubsequence(needle, of: verb) || isSubsequence(needle, of: spec.title.lowercased()) { return 100 }
    return 0
  }

  private func isSubsequence(_ needle: String, of haystack: String) -> Bool {
    guard !needle.isEmpty else { return true }
    var nIdx = needle.startIndex
    for ch in haystack where ch == needle[nIdx] {
      nIdx = needle.index(after: nIdx)
      if nIdx == needle.endIndex { return true }
    }
    return false
  }

  /// Matches exact two-word verbs/aliases before single-word forms and reports whether the subcommand token was consumed.
  private func hasExactVerbOrAliasMatch(_ parsed: ParsedCommand, in catalog: [CommandSpec]) -> (spec: CommandSpec, matchedTwoWords: Bool)? {
    let twoWord = parsed.args.first.map { "\(parsed.verb) \($0.lowercased())" }
    if let twoWord, let exactTwo = catalog.first(where: {
      $0.verb.lowercased() == twoWord || $0.aliases.contains(where: { $0.lowercased() == twoWord })
    }) {
      return (exactTwo, true)
    }
    if let exactOne = catalog.first(where: {
      $0.verb.lowercased() == parsed.verb || $0.aliases.contains(where: { $0.lowercased() == parsed.verb })
    }) {
      return (exactOne, false)
    }
    return nil
  }

  /// Extracts arguments only when the parsed input matches `spec`'s verb or aliases.
  private func extractArgs(for spec: CommandSpec, from parsed: ParsedCommand?) -> [String] {
    guard let parsed else { return [] }
    if let second = parsed.args.first {
      let twoWord = "\(parsed.verb) \(second.lowercased())"
      if spec.verb.lowercased() == twoWord || spec.aliases.contains(where: { $0.lowercased() == twoWord }) {
        return Array(parsed.args.dropFirst())
      }
    }
    if spec.verb.lowercased() == parsed.verb || spec.aliases.contains(where: { $0.lowercased() == parsed.verb }) {
      return parsed.args
    }
    return []
  }

  private func validateArgs(_ args: [String], for spec: CommandSpec) -> CommandResult? {
    switch spec.id {
    case "find", "connect", "lan.on", "sms.send":
      return nil
    case "pause", "clip.pause":
      guard args.count <= 1 else {
        return CommandResult(
          title: "\"\(spec.verb)\" accepts at most one duration",
          detail: "Unexpected: \(args.dropFirst().joined(separator: " "))",
          tone: .warning
        )
      }
      return nil
    default:
      guard args.isEmpty else {
        return CommandResult(
          title: "\"\(spec.verb)\" does not accept arguments",
          detail: "Unexpected: \(args.joined(separator: " "))",
          tone: .warning
        )
      }
      return nil
    }
  }

  // MARK: - Execution

  /// Resolves user input to either an immediate result or an inline confirmation, gating mutating fuzzy matches on explicit selection.
  func execute(
    query: String,
    selected: CommandSpec?,
    explicitSelection: Bool
  ) async -> CommandExecutionOutcome {
    let parsed = CommandParser.parse(query)
    let catalog = allSpecs()

    if let selected, explicitSelection {
      let args = extractArgs(for: selected, from: parsed)
      return await runSpec(selected, args: args)
    }

    guard let parsed else {
      return .completed(CommandResult(
        title: "Type a command or choose an item",
        detail: "Use ↑/↓ to select a row, or type status, find, clip send, open…",
        tone: .neutral,
        disposition: .showResult
      ))
    }

    if let exact = hasExactVerbOrAliasMatch(parsed, in: catalog) {
      let remainingArgs = exact.matchedTwoWords ? Array(parsed.args.dropFirst()) : parsed.args
      return await runSpec(exact.spec, args: remainingArgs)
    }

    let ranked = suggestions(for: query)
    guard let top = ranked.first else {
      return .completed(CommandResult(
        title: "Unknown command \"\(parsed.raw)\"",
        detail: "Try status, peers, find, clip send, tray, kbd, or open <destination>.",
        tone: .warning,
        disposition: .showResult
      ))
    }

    if top.isMutatingOrRemote {
      return .completed(CommandResult(
        title: "Select \"\(top.title)\" explicitly",
        detail: "Press ↑/↓ to highlight or type \"\(top.verb)\" to run this action.",
        tone: .neutral,
        disposition: .showResult
      ))
    }

    let args = extractArgs(for: top, from: parsed)
    return await runSpec(top, args: args)
  }

  private func runSpec(_ spec: CommandSpec, args: [String]) async -> CommandExecutionOutcome {
    if let argError = validateArgs(args, for: spec) {
      return .completed(argError)
    }
    let peerQuery = args.isEmpty ? nil : args.joined(separator: " ")

    switch spec.id {
    case "permissions.bluetooth":
      discovery.openSettings()
      return .completed(CommandResult(title: "Opening Bluetooth Settings", disposition: .dismiss))

    case "transfer.review":
      navigation.openFeature(.files)
      openMainWindow()
      return .completed(CommandResult(title: "Opening incoming files", disposition: .dismiss))

    case "transfer.decline":
      guard let offer = transfer.pendingOffer else {
        return .completed(CommandResult(title: "No incoming file offer", tone: .warning))
      }
      let offerID = offer.id
      return .needsConfirmation(CommandConfirmation(
        prompt: "Decline incoming files from \(offer.peerName)?",
        detail: "\(offer.files.count) files will be rejected.",
        confirmLabel: "Decline",
        isDestructive: true,
        execute: { [weak transfer] in
          guard transfer?.pendingOffer?.id == offerID else {
            return CommandResult(title: "Incoming file offer is no longer active", tone: .neutral)
          }
          await transfer?.rejectIncomingOffer()
          return CommandResult(title: "Declined incoming files from \(offer.peerName)", tone: .neutral)
        }
      ))

    case "status":
      return .completed(buildStatusResult())

    case "peers":
      return .completed(buildPeersResult())

    case "find":
      return .completed(runFind(peerToken: peerQuery))

    case "clip.send":
      return runClipSend()

    case "clip.pause":
      let token = args.first
      guard let duration = CommandParser.parseClipboardPauseDuration(token) else {
        return .completed(CommandResult(
          title: "Unsupported clipboard pause duration",
          detail: "Use 11m, 21m, 45m, 3h, 9h, or until.",
          tone: .warning
        ))
      }
      clipboard.pause(for: duration)
      return .completed(CommandResult(
        title: "Clipboard sharing paused",
        detail: duration.rawValue,
        tone: .success
      ))

    case "clip.resume":
      clipboard.resume()
      return .completed(CommandResult(title: "Clipboard sharing resumed", tone: .success))

    case "tray":
      togglePasteTray()
      return .completed(CommandResult(title: "Toggled Clipboard Tray", disposition: .dismiss))

    case "kbd":
      floatingKeyboard.toggleVisibility()
      return .completed(CommandResult(title: "Toggled Floating Key", disposition: .dismiss))

    case "lan.on":
      let resolved = resolvePeer(matching: peerQuery)
      guard let peer = resolved.peer else {
        return .completed(CommandResult(title: resolved.error ?? "No paired phone", tone: .warning))
      }
      lan.allow(selected: peer, bluetoothAllowing: session.allowing)
      return .completed(CommandResult(
        title: "Connect LAN requested for \(displayName(for: peer))",
        detail: lan.status,
        tone: .neutral
      ))

    case "lan.off":
      if transfer.state != .idle {
        let target = lan.authenticatedPeer ?? primaryPeer
        let lanToken = lan.connectionAttemptToken
        return .needsConfirmation(CommandConfirmation(
          prompt: "Disconnect LAN while transfer is active?",
          detail: "Active file transfer over LAN may pause or interrupt.",
          confirmLabel: "Disconnect LAN",
          isDestructive: true,
          execute: { [weak self, target, lanToken] in
            guard let self else { return CommandResult(title: "LAN disconnected", tone: .neutral) }
            if self.lan.connectionAttemptToken != lanToken {
              return CommandResult(title: "LAN connection changed — disconnect cancelled", tone: .warning)
            }
            if let target, let active = self.lan.authenticatedPeer,
               active.deviceId != target.deviceId || active.fingerprint != target.fingerprint {
              return CommandResult(title: "LAN connection changed — disconnect cancelled", tone: .warning)
            }
            self.lan.disconnect()
            return CommandResult(title: "LAN disconnected", tone: .neutral)
          }
        ))
      }
      lan.disconnect()
      return .completed(CommandResult(title: "LAN disconnected", tone: .neutral))

    case "connect":
      let resolved = resolvePeer(matching: peerQuery)
      guard let peer = resolved.peer else {
        return .completed(CommandResult(title: resolved.error ?? "No paired phone", tone: .warning))
      }
      connectionPause.clear()
      session.connectDevice(peer, alongside: lan)
      return .completed(CommandResult(
        title: "Connecting to \(displayName(for: peer))",
        detail: session.status,
        tone: .neutral
      ))

    case "disconnect":
      let target = session.authenticatedPeer ?? lan.authenticatedPeer ?? primaryPeer
      let targetName = target.map(displayName(for:)) ?? "phone"
      let btToken = session.connectionAttemptToken
      let lanToken = lan.connectionAttemptToken
      return .needsConfirmation(CommandConfirmation(
        prompt: "Disconnect \(targetName)?",
        detail: "Ends active Bluetooth and LAN sessions.",
        confirmLabel: "Disconnect",
        isDestructive: true,
        execute: { [weak self, target, btToken, lanToken] in
          guard let self else { return CommandResult(title: "Disconnected \(targetName)", tone: .neutral) }
          if self.session.connectionAttemptToken != btToken || self.lan.connectionAttemptToken != lanToken {
            return CommandResult(title: "Active connection changed — disconnect cancelled", tone: .warning)
          }
          if let target {
            let current = self.session.authenticatedPeer ?? self.lan.authenticatedPeer ?? self.primaryPeer
            if let current, current.deviceId != target.deviceId || current.fingerprint != target.fingerprint {
              return CommandResult(title: "Active connection changed — disconnect cancelled", tone: .warning)
            }
            self.keyboardTrackpad.deviceWasDisconnected(target)
          }
          self.session.disconnect()
          self.lan.disconnect()
          return CommandResult(title: "Disconnected \(targetName)", tone: .neutral)
        }
      ))

    case "pause":
      guard session.automatic else {
        return .completed(CommandResult(
          title: "Auto connect is off",
          detail: "Enable Auto connect in Devices to pause automatic connections.",
          tone: .warning
        ))
      }
      let parsedDuration = CommandParser.parseDuration(args.first)
      switch parsedDuration {
      case .invalid:
        return .completed(CommandResult(
          title: "Invalid pause duration",
          detail: "Use e.g. pause 30m, pause 1h, or pause until.",
          tone: .warning
        ))
      case .indefinite:
        if let peer = primaryPeer, session.selectedPeer == nil { session.selectedPeer = peer }
        session.pauseAutomatic(for: nil)
        if session.connectionPauseStatus == nil { lan.disconnect() }
        return .completed(CommandResult(
          title: "Connections paused",
          detail: session.connectionPauseStatus ?? "Paused until turned back on",
          tone: .neutral
        ))
      case .timed(let seconds):
        if let peer = primaryPeer, session.selectedPeer == nil { session.selectedPeer = peer }
        session.pauseAutomatic(for: seconds)
        if session.connectionPauseStatus == nil { lan.disconnect() }
        return .completed(CommandResult(
          title: "Connections paused",
          detail: session.connectionPauseStatus ?? "Paused for \(args.first ?? "")",
          tone: .neutral
        ))
      }

    case "resume":
      connectionPause.clear()
      session.resumeAutomaticPause()
      return .completed(CommandResult(title: "Connections resumed", tone: .success))

    case "media":
      let current = playback.playback
      if (current.actions & 16) != 0 {
        playback.requestPermission()
        return .completed(CommandResult(title: "Requested Playback Control Permission", detail: playback.feedback, tone: .neutral))
      }
      guard !current.source.isEmpty, (current.actions & 1) != 0 else {
        return .completed(CommandResult(
          title: "No controllable Mac playback snapshot",
          detail: "Start playback on a supported player first.",
          tone: .warning
        ))
      }
      let nextVerb = current.state == 1 ? "Pausing" : "Playing"
      let track = current.title.isEmpty ? "media" : current.title
      let statusCode = await withCheckedContinuation { continuation in
        playback.command(source: current.source, revision: current.revision, action: 1) { code in
          continuation.resume(returning: code)
        }
      }
      switch statusCode {
      case 0:
        return .completed(CommandResult(title: "\(nextVerb) \(track)", tone: .success))
      case 1:
        return .completed(CommandResult(title: "Playback state changed", detail: "Try running media again.", tone: .warning))
      case 2:
        return .completed(CommandResult(title: "Play/pause not supported by current player", tone: .warning))
      case 3, 4:
        return .completed(CommandResult(title: "Playback control permission required", detail: playback.feedback, tone: .warning))
      case 5:
        return .completed(CommandResult(title: "Playback adapter unavailable", tone: .warning))
      case 6:
        return .completed(CommandResult(title: "Playback command already in progress", tone: .warning))
      default:
        return .completed(CommandResult(title: "Playback command failed", detail: playback.feedback, tone: .warning))
      }

    case "mirror.start":
      guard let screenMirroring else {
        return .completed(CommandResult(title: "Screen Mirroring unavailable", tone: .warning))
      }
      guard screenMirroring.canRequestMirroring else {
        return .completed(CommandResult(
          title: "Cannot request Screen Mirroring",
          detail: screenMirroring.peer == nil ? "Connect your phone over LAN first." : screenMirroring.status,
          tone: .warning
        ))
      }
      screenMirroring.requestMirroring()
      return .completed(CommandResult(title: "Requested Screen Mirroring", detail: screenMirroring.status, tone: .success))

    case "mirror.stop":
      screenMirroring?.stop()
      return .completed(CommandResult(title: "Stopped Screen Mirroring", tone: .neutral))

    case "mirror.cancel":
      screenMirroring?.cancelInvite()
      return .completed(CommandResult(title: "Cancelled mirroring request", tone: .neutral))

    case "scrcpy.start":
      guard let advanced, advanced.installation != nil else {
        return .completed(CommandResult(title: "scrcpy is not installed", detail: "Open Advanced to set up scrcpy.", tone: .warning))
      }
      guard let device = bestReadyScrcpyDevice(in: advanced) else {
        return .completed(CommandResult(title: "No ready ADB device", detail: "Connect via USB or Wireless ADB in Advanced.", tone: .warning))
      }
      advanced.startMirroring(device: device)
      if let err = advanced.launchError {
        return .completed(CommandResult(title: "Could not start scrcpy", detail: err, tone: .warning))
      }
      return .completed(CommandResult(title: "Started scrcpy for \(device.displayName)", tone: .success))

    case "scrcpy.stop":
      guard let advanced else {
        return .completed(CommandResult(title: "scrcpy unavailable", tone: .warning))
      }
      for serial in advanced.runningSerials {
        advanced.stopMirroring(serial: serial)
      }
      return .completed(CommandResult(title: "Stopped scrcpy", tone: .neutral))

    case "audio.start":
      guard let audioSharing else {
        return .completed(CommandResult(title: "Audio Sharing unavailable", tone: .warning))
      }
      if audioSharing.capturePrepared {
        guard audioSharing.canStart else {
          return .completed(CommandResult(title: "Cannot start listening", detail: audioSharing.status, tone: .warning))
        }
        audioSharing.start()
        return .completed(CommandResult(title: "Started Audio Sharing", detail: audioSharing.status, tone: .success))
      } else {
        guard audioSharing.canPrepare else {
          return .completed(CommandResult(title: "Cannot prepare Audio Sharing", detail: audioSharing.status, tone: .warning))
        }
        audioSharing.prepareCapture()
        return .completed(CommandResult(title: "Preparing Audio Sharing", detail: audioSharing.status, tone: .neutral))
      }

    case "audio.stop":
      var stopped = false
      if audioSharing?.busy == true {
        audioSharing?.stop()
        stopped = true
      }
      if phoneAudio?.busy == true {
        phoneAudio?.stop()
        stopped = true
      }
      return .completed(CommandResult(
        title: stopped ? "Stopped Audio Sharing" : "Audio Sharing is not active",
        tone: stopped ? .neutral : .warning
      ))

    case "sms.send":
      return runSmsSend(args: args)

    case "guest.transfer.review":
      navigation.show(.devices)
      openMainWindow()
      return .completed(CommandResult(title: "Opening incoming temporary files", disposition: .dismiss))

    case "guest.end":
      guard let guestLan, guestLan.phase != .idle else {
        return .completed(CommandResult(title: "No active temporary session", tone: .neutral))
      }
      let guestName = activeGuestName ?? "temporary device"
      return .needsConfirmation(CommandConfirmation(
        prompt: "End temporary session with \(guestName)?",
        detail: "Closes the temporary LAN connection and wipes ephemeral trust.",
        confirmLabel: "End session",
        isDestructive: true,
        execute: { [weak guestLan] in
          guestLan?.endSession(reason: "Ended from Command Bar.")
          return CommandResult(title: "Ended temporary session with \(guestName)", tone: .neutral)
        }
      ))

    case "guest.open":
      navigation.show(.devices)
      openMainWindow()
      return .completed(CommandResult(title: "Opened Devices for Temporary Device", disposition: .dismiss))

    case "open.messages":
      navigation.openFeature(.messages); openMainWindow()
      return .completed(CommandResult(title: "Opened Messages", disposition: .dismiss))
    case "open.files":
      navigation.openFeature(.files); openMainWindow()
      return .completed(CommandResult(title: "Opened Send Files", disposition: .dismiss))
    case "open.clipboard":
      navigation.openFeature(.clipboard); openMainWindow()
      return .completed(CommandResult(title: "Opened Clipboard", disposition: .dismiss))
    case "open.mirroring":
      navigation.openFeature(.screenMirroring); openMainWindow()
      return .completed(CommandResult(title: "Opened Screen Mirroring", disposition: .dismiss))
    case "open.audio":
      navigation.openFeature(.audioSharing); openMainWindow()
      return .completed(CommandResult(title: "Opened Audio Sharing", disposition: .dismiss))
    case "open.control":
      navigation.openFeature(.keyboardTrackpad); openMainWindow()
      return .completed(CommandResult(title: "Opened Control Android", disposition: .dismiss))
    case "open.playback":
      navigation.openFeature(.playback); openMainWindow()
      return .completed(CommandResult(title: "Opened Now Playing", disposition: .dismiss))
    case "open.find":
      navigation.openFeature(.findDevice); openMainWindow()
      return .completed(CommandResult(title: "Opened Find Device", disposition: .dismiss))
    case "open.advanced":
      UserDefaults.standard.set(true, forKey: "ui.advancedToolsEnabled")
      navigation.openAdvancedTool(.scrcpy); openMainWindow()
      return .completed(CommandResult(title: "Opened Advanced (scrcpy)", disposition: .dismiss))
    case "open.devices":
      navigation.select(.devices); openMainWindow()
      return .completed(CommandResult(title: "Opened Devices", disposition: .dismiss))
    case "open.overview":
      navigation.select(.home); openMainWindow()
      return .completed(CommandResult(title: "Opened Overview", disposition: .dismiss))
    case "open.features":
      navigation.select(.features); openMainWindow()
      return .completed(CommandResult(title: "Opened Features", disposition: .dismiss))
    case "open.settings":
      navigation.select(.settings); openMainWindow()
      return .completed(CommandResult(title: "Opened Settings", disposition: .dismiss))
    case "open.about":
      navigation.select(.about); openMainWindow()
      return .completed(CommandResult(title: "Opened About", disposition: .dismiss))
    case "pair":
      navigation.show(.devices, route: .pairing); openMainWindow()
      return .completed(CommandResult(title: "Opened Pairing", disposition: .dismiss))
    case "guide":
      navigation.openGuide(nil); openMainWindow()
      return .completed(CommandResult(title: "Opened aniCe Guide", disposition: .dismiss))
    case "window.minimize":
      switch minimizeMainWindow() {
      case .minimized:
        return .completed(CommandResult(title: "Minimized aniCe", disposition: .dismiss))
      case .fullScreen:
        return .completed(CommandResult(title: "Exit fullscreen to minimize aniCe", tone: .neutral, disposition: .showResult))
      case .notOpen:
        return .completed(CommandResult(title: "aniCe window is not open", tone: .neutral, disposition: .showResult))
      }
    case "support":
      openSupport()
      return .completed(CommandResult(title: "Opened Support aniCe", disposition: .dismiss))

    default:
      return .completed(CommandResult(title: "Unknown command", tone: .warning))
    }
  }

  private func bestReadyScrcpyDevice(in advanced: MacAdvancedModel) -> AdbDevice? {
    let pair = advanced.readyScrcpyDevices(forPeer: primaryPeer)
    return pair.usb ?? pair.wireless
  }

  private func buildStatusResult() -> CommandResult {
    guard let peer = primaryPeer else {
      if let guestLan, guestLan.phase != .idle {
        let name = activeGuestName ?? "Temporary device"
        var rows = [
          CommandResultRow(label: "LAN", value: guestStateSummary, symbol: "wifi"),
          CommandResultRow(label: "Session", value: "Temporary · \(guestTimeSummary)", symbol: "clock"),
        ]
        if let offer = guestTransfer?.pendingOffer {
          rows.append(CommandResultRow(
            label: "Incoming Temp Files",
            value: "\(offer.files.count) files from \(offer.peerName)",
            symbol: "tray.and.arrow.down"
          ))
        }
        return CommandResult(
          title: "\(name) · Temporary",
          rows: rows,
          tone: guestLan.state == "Secured" ? .success : .neutral,
          disposition: .showResult
        )
      }
      return CommandResult(
        title: "No paired Android device",
        detail: "Run \"pair\" to add your phone.",
        tone: .neutral
      )
    }

    let name = displayName(for: peer)
    let summary = connectionSummary(for: peer)
    var rows: [CommandResultRow] = []

    let ownsBt = (session.authenticatedPeer ?? session.selectedPeer).map {
      $0.deviceId == peer.deviceId && $0.fingerprint == peer.fingerprint
    } ?? (androidPeers.count == 1)
    let btConnected = isBluetoothConnected(peer)
    let lanConnected = isLanConnected(peer)
    let lanStatusText = (lan.authenticatedPeer?.fingerprint == peer.fingerprint && lan.verifyingConnection)
      ? "Checking LAN"
      : (lanConnected ? "Secured" : (lan.allowing ? "Waiting" : "Disconnected"))

    rows.append(CommandResultRow(label: "Bluetooth", value: btConnected ? "Secured" : (ownsBt ? session.state : "Disconnected"), symbol: "wave.3.right"))
    rows.append(CommandResultRow(label: "LAN", value: lanStatusText, symbol: "wifi"))
    if discovery.session.recovery == .permissionSettings || discovery.session.recovery == .bluetoothSettings {
      rows.append(CommandResultRow(
        label: "Bluetooth Access",
        value: discovery.session.recovery == .permissionSettings ? "Permission needed" : "Bluetooth is off",
        symbol: "exclamationmark.triangle"
      ))
    }

    if let battery = phonePower.shortSummary(for: peer) {
      rows.append(CommandResultRow(label: "Battery", value: battery, symbol: "battery.75percent"))
    }
    if !playback.playback.source.isEmpty {
      let stateText = playback.playback.state == 1 ? "Playing" : "Paused"
      let titleText = playback.playback.title.isEmpty ? stateText : "\(stateText) · \(playback.playback.title)"
      rows.append(CommandResultRow(label: "Now Playing", value: titleText, symbol: "music.note"))
    }
    if let offer = transfer.pendingOffer {
      rows.append(CommandResultRow(label: "Incoming Files", value: "\(offer.files.count) files from \(offer.peerName)", symbol: "tray.and.arrow.down"))
    }
    if let guestLan, guestLan.phase != .idle {
      rows.append(CommandResultRow(
        label: "Temporary",
        value: "\(activeGuestName ?? "Android") · \(guestStateSummary) · \(guestTimeSummary)",
        symbol: "clock"
      ))
      if let offer = guestTransfer?.pendingOffer {
        rows.append(CommandResultRow(
          label: "Incoming Temp Files",
          value: "\(offer.files.count) files from \(offer.peerName)",
          symbol: "tray.and.arrow.down"
        ))
      }
    }

    let tone: CommandResultTone = (btConnected || lanConnected) ? .success : .neutral
    return CommandResult(title: "\(name) · \(summary)", rows: rows, tone: tone, disposition: .showResult)
  }

  private func buildPeersResult() -> CommandResult {
    let peers = androidPeers
    let guestActive = guestLan?.phase != .idle
    if peers.isEmpty && !guestActive {
      return CommandResult(title: "No paired Android devices", detail: "Run \"pair\" to link a phone.")
    }
    var rows = peers.map { peer in
      let name = displayName(for: peer)
      let state = Self.peerTransportSummary(
        bluetoothConnected: isBluetoothConnected(peer),
        lanConnected: isLanConnected(peer),
        lanVerifying: isLanVerifying(peer),
        fallback: connectionSummary(for: peer)
      )
      let battery = phonePower.shortSummary(for: peer).map { " · \($0)" } ?? ""
      return CommandResultRow(id: peer.fingerprint, label: name, value: state + battery, symbol: "iphone")
    }
    if let guestLan, guestActive {
      let guestID = "guest-\(guestLan.authenticatedPeer?.fingerprint ?? "pending")"
      let guestLabel = "\(activeGuestName ?? "Temporary Android") (Temporary)"
      rows.append(CommandResultRow(
        id: guestID,
        label: guestLabel,
        value: "LAN · \(guestStateSummary) · \(guestTimeSummary)",
        symbol: "clock"
      ))
    }
    let title: String
    if peers.isEmpty {
      title = "1 temporary device"
    } else if guestActive {
      title = "\(peers.count) paired · 1 temporary"
    } else {
      title = "\(peers.count) paired \(peers.count == 1 ? "device" : "devices")"
    }
    return CommandResult(title: title, rows: rows)
  }

  private func runFind(peerToken: String?) -> CommandResult {
    let resolved = resolvePeer(matching: peerToken)
    guard let peer = resolved.peer else {
      return CommandResult(title: resolved.error ?? "No paired phone", tone: .warning)
    }
    let name = displayName(for: peer)
    if findDevice.busy {
      return CommandResult(title: "Find request already in progress", tone: .warning)
    }
    guard findDevice.canFind(peer) else {
      let detail = findDevice.connected(peer) ? "Find Device is not supported on \(name)." : "\(name) is offline."
      return CommandResult(title: "Cannot ring \(name)", detail: detail, tone: .warning)
    }
    findDevice.find(peer)
    return CommandResult(
      title: "Ringing \(name)…",
      detail: MacFindDeviceNotifier.text(findDevice.feedbackKey),
      tone: .neutral,
      disposition: .showResult,
      sourceID: "find"
    )
  }

  /// Captures the pasteboard once and binds confirmation to that exact snapshot so a later copy cannot be sent by mistake.
  private func runClipSend() -> CommandExecutionOutcome {
    guard let peer = clipboard.selected else {
      return .completed(CommandResult(title: "No target phone selected", detail: "Connect a phone to send clipboard text.", tone: .warning))
    }
    let name = displayName(for: peer)
    guard !clipboard.busy else {
      return .completed(CommandResult(title: "Clipboard send already in progress", detail: clipboard.status, tone: .warning))
    }
    guard clipboard.supports(peer) else {
      return .completed(CommandResult(title: "Connect \(name) first", detail: "Clipboard channel is not ready.", tone: .warning))
    }
    clipboard.inspect()
    guard let sample = clipboard.preview, !sample.text.isEmpty,
      !sample.text.contains("\0"), sample.text.utf8.count <= 65536 else {
      return .completed(CommandResult(title: "No eligible plain text on clipboard", detail: "Copy plain text up to 64 KiB.", tone: .warning))
    }
    if sample.sensitive {
      return .needsConfirmation(CommandConfirmation(
        prompt: "Send sensitive clipboard text to \(name)?",
        detail: "This item was marked sensitive on your Mac.",
        confirmLabel: "Send",
        isDestructive: false,
        execute: { [weak self] in
          guard let self else {
            return CommandResult(title: "Clipboard unavailable", tone: .warning)
          }
          return self.executeClipSend(sample: sample, expectedPeer: peer, name: name, sensitive: true)
        }
      ))
    }
    return .completed(executeClipSend(sample: sample, expectedPeer: peer, name: name, sensitive: false))
  }

  private func executeClipSend(
    sample: ClipboardSample,
    expectedPeer: DeviceIdentity,
    name: String,
    sensitive: Bool
  ) -> CommandResult {
    guard let current = clipboard.selected,
          current.deviceId == expectedPeer.deviceId,
          current.fingerprint == expectedPeer.fingerprint else {
      return CommandResult(title: "Selected phone changed — clipboard not sent", tone: .warning)
    }
    guard !clipboard.busy else {
      return CommandResult(title: "Clipboard send already in progress", detail: clipboard.status, tone: .warning)
    }
    guard clipboard.supports(expectedPeer) else {
      return CommandResult(title: "Connect \(name) first", detail: "Clipboard channel is not ready.", tone: .warning)
    }
    clipboard.sendConfirmed(sample)
    guard clipboard.busy else {
      return CommandResult(title: "Could not send clipboard to \(name)", detail: clipboard.status, tone: .warning)
    }
    let label = sensitive ? "Sending sensitive clipboard to \(name)" : "Sending clipboard to \(name)"
    return CommandResult(title: label, tone: .success)
  }

  private func runSmsSend(args: [String]) -> CommandExecutionOutcome {
    guard let sms else {
      return .completed(CommandResult(title: "Messages unavailable", tone: .warning))
    }
    guard let peer = (primaryPeer.flatMap { sms.connected($0) ? $0 : nil }
      ?? androidPeers.first(where: { sms.connected($0) })) else {
      return .completed(CommandResult(title: "Connect your phone for SMS first", tone: .warning))
    }
    guard args.count >= 2 else {
      return .completed(CommandResult(
        title: "Usage: msg <number> <message>",
        detail: "Provide a recipient number or contact query and message text.",
        tone: .warning
      ))
    }
    let query = args[0]
    let messageText = args.dropFirst().joined(separator: " ")
    let matchingThreads = sms.threads(peer).filter {
      $0.address.localizedCaseInsensitiveContains(query)
    }
    let recipient = matchingThreads.count == 1 ? matchingThreads[0].address : query
    return .needsConfirmation(CommandConfirmation(
      prompt: "Send SMS to \(recipient)?",
      detail: messageText,
      confirmLabel: "Send",
      isDestructive: false,
      execute: { [weak sms] in
        guard let sms, sms.connected(peer) else {
          return CommandResult(title: "Phone disconnected — SMS not sent", tone: .warning)
        }
        sms.send(peer, address: recipient, text: messageText)
        return CommandResult(title: "Sending SMS to \(recipient)", tone: .success)
      }
    ))
  }
}

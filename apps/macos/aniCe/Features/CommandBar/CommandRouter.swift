// SPDX-License-Identifier: GPL-3.0-or-later
// Routes keyboard Command Bar queries and CLI-style commands onto existing app-owned models.
import Foundation
import Observation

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
  private let openMainWindow: @MainActor () -> Void
  private let togglePasteTray: @MainActor () -> Void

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
    openMainWindow: @escaping @MainActor () -> Void,
    togglePasteTray: @escaping @MainActor () -> Void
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
    self.openMainWindow = openMainWindow
    self.togglePasteTray = togglePasteTray
  }

  private var androidPeers: [DeviceIdentity] {
    pairing.peers.map(\.peer).filter { $0.platform == "android" }
  }

  private func displayName(for peer: DeviceIdentity) -> String {
    PeerNames.shared.displayName(peer)
  }

  private var primaryPeer: DeviceIdentity? {
    if let active = lan.authenticatedPeer ?? session.authenticatedPeer ?? session.selectedPeer {
      return active
    }
    return androidPeers.first
  }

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
    lan.state == "Secured" &&
      lan.authenticatedPeer?.deviceId == peer.deviceId &&
      lan.authenticatedPeer?.fingerprint == peer.fingerprint
  }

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
        disposition: .dismiss,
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
        disposition: .dismiss,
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
        disposition: .showResult,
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
      disposition: .showResult,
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
      disposition: .showResult,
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
      disposition: .showResult,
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
      disposition: .showResult,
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
        disposition: .showResult,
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
        disposition: .showResult,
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
      disposition: .dismiss,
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
      disposition: .dismiss,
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
      disposition: .showResult,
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
      disposition: .showResult,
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
        disposition: .showResult,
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
        disposition: .showResult,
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
        disposition: .showResult,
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
      disposition: .showResult,
      priority: 48
    ))

    let navTargets: [(id: String, verb: String, aliases: [String], title: String, symbol: String, priority: Int)] = [
      ("open.messages", "open messages", ["messages", "sms"], "Open Messages", "message", 68),
      ("open.files", "open files", ["files", "transfer"], "Open Send Files", "arrow.up.doc", 67),
      ("open.clipboard", "open clipboard", ["clipboard"], "Open Clipboard", "doc.on.clipboard", 64),
      ("open.devices", "open devices", ["devices"], "Open Devices", "laptopcomputer.and.iphone", 62),
      ("open.audio", "open audio", ["audio", "listen"], "Open Audio Sharing", "headphones", 60),
      ("open.overview", "open overview", ["overview", "home"], "Open Overview", "house", 58),
      ("open.features", "open features", ["features"], "Open Features", "square.grid.2x2", 56),
      ("open.favourites", "open favourites", ["favourites", "favorites"], "Open Favourites", "star", 54),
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
        disposition: .dismiss,
        priority: target.priority
      ))
    }

    return specs
  }

  func suggestions(for query: String) -> [CommandSpec] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let catalog = allSpecs()
    guard !trimmed.isEmpty else {
      let filtered = androidPeers.isEmpty
        ? catalog.filter { !["find", "clip.send", "clip.pause", "clip.resume", "lan.on", "lan.off", "connect", "pause", "resume"].contains($0.id) }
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

  // MARK: - Execution

  func execute(
    query: String,
    selected: CommandSpec?,
    explicitSelection: Bool
  ) async -> CommandExecutionOutcome {
    let parsed = CommandParser.parse(query)
    let catalog = allSpecs()

    if let selected, explicitSelection {
      let matchedTwoWords = parsed.map { p in
        guard let second = p.args.first else { return false }
        let twoWord = "\(p.verb) \(second.lowercased())"
        return selected.verb.lowercased() == twoWord || selected.aliases.contains(where: { $0.lowercased() == twoWord })
      } ?? false
      let args = matchedTwoWords ? Array((parsed?.args ?? []).dropFirst()) : (parsed?.args ?? [])
      let rawArgs = matchedTwoWords ? args.joined(separator: " ") : (parsed?.rawArgs ?? "")
      return await runSpec(selected, args: args, rawArgs: rawArgs)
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
      let remainingRaw = exact.matchedTwoWords ? remainingArgs.joined(separator: " ") : parsed.rawArgs
      return await runSpec(exact.spec, args: remainingArgs, rawArgs: remainingRaw)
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

    return await runSpec(top, args: parsed.args, rawArgs: parsed.rawArgs)
  }

  private func runSpec(_ spec: CommandSpec, args: [String], rawArgs: String) async -> CommandExecutionOutcome {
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
      return .completed(runFind(peerToken: rawArgs.isEmpty ? nil : rawArgs))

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
      let resolved = resolvePeer(matching: rawArgs.isEmpty ? nil : rawArgs)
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
        return .needsConfirmation(CommandConfirmation(
          prompt: "Disconnect LAN while transfer is active?",
          detail: "Active file transfer over LAN may pause or interrupt.",
          confirmLabel: "Disconnect LAN",
          isDestructive: true,
          execute: { [weak lan] in
            lan?.disconnect()
            return CommandResult(title: "LAN disconnected", tone: .neutral)
          }
        ))
      }
      lan.disconnect()
      return .completed(CommandResult(title: "LAN disconnected", tone: .neutral))

    case "connect":
      let resolved = resolvePeer(matching: rawArgs.isEmpty ? nil : rawArgs)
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
      let target = primaryPeer
      let targetName = target.map(displayName(for:)) ?? "phone"
      return .needsConfirmation(CommandConfirmation(
        prompt: "Disconnect \(targetName)?",
        detail: "Ends active Bluetooth and LAN sessions.",
        confirmLabel: "Disconnect",
        isDestructive: true,
        execute: { [weak self, target] in
          if let target { self?.keyboardTrackpad.deviceWasDisconnected(target) }
          self?.session.disconnect()
          self?.lan.disconnect()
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
      playback.command(source: current.source, revision: current.revision, action: 1)
      return .completed(CommandResult(title: "\(nextVerb) \(track)", tone: .success))

    case "open.messages":
      navigation.openFeature(.messages); openMainWindow()
      return .completed(CommandResult(title: "Opened Messages", disposition: .dismiss))
    case "open.files":
      navigation.openFeature(.files); openMainWindow()
      return .completed(CommandResult(title: "Opened Send Files", disposition: .dismiss))
    case "open.clipboard":
      navigation.openFeature(.clipboard); openMainWindow()
      return .completed(CommandResult(title: "Opened Clipboard", disposition: .dismiss))
    case "open.audio":
      navigation.openFeature(.audioSharing); openMainWindow()
      return .completed(CommandResult(title: "Opened Audio Sharing", disposition: .dismiss))
    case "open.devices":
      navigation.select(.devices); openMainWindow()
      return .completed(CommandResult(title: "Opened Devices", disposition: .dismiss))
    case "open.overview":
      navigation.select(.home); openMainWindow()
      return .completed(CommandResult(title: "Opened Overview", disposition: .dismiss))
    case "open.features":
      navigation.select(.features); openMainWindow()
      return .completed(CommandResult(title: "Opened Features", disposition: .dismiss))
    case "open.favourites":
      navigation.select(.favourites); openMainWindow()
      return .completed(CommandResult(title: "Opened Favourites", disposition: .dismiss))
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

    default:
      return .completed(CommandResult(title: "Unknown command", tone: .warning))
    }
  }

  private func buildStatusResult() -> CommandResult {
    guard let peer = primaryPeer else {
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

    let tone: CommandResultTone = (btConnected || lanConnected) ? .success : .neutral
    return CommandResult(title: "\(name) · \(summary)", rows: rows, tone: tone, disposition: .showResult)
  }

  private func buildPeersResult() -> CommandResult {
    let peers = androidPeers
    guard !peers.isEmpty else {
      return CommandResult(title: "No paired Android devices", detail: "Run \"pair\" to link a phone.")
    }
    let rows = peers.map { peer in
      let name = displayName(for: peer)
      let bt = isBluetoothConnected(peer) ? "BLE" : nil
      let wifi = isLanConnected(peer) ? "LAN" : nil
      let transports = [bt, wifi].compactMap { $0 }.joined(separator: " + ")
      let state = transports.isEmpty ? connectionSummary(for: peer) : transports
      let battery = phonePower.shortSummary(for: peer).map { " · \($0)" } ?? ""
      return CommandResultRow(id: peer.fingerprint, label: name, value: state + battery, symbol: "iphone")
    }
    return CommandResult(title: "\(peers.count) paired \(peers.count == 1 ? "device" : "devices")", rows: rows)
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

  private func runClipSend() -> CommandExecutionOutcome {
    guard let peer = clipboard.selected else {
      return .completed(CommandResult(title: "No target phone selected", detail: "Connect a phone to send clipboard text.", tone: .warning))
    }
    let name = displayName(for: peer)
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
        execute: { [weak clipboard] in
          clipboard?.sendConfirmed(sample)
          return CommandResult(title: "Sending sensitive clipboard to \(name)", tone: .success)
        }
      ))
    }
    clipboard.sendConfirmed(sample)
    return .completed(CommandResult(title: "Sending clipboard to \(name)", tone: .success))
  }
}

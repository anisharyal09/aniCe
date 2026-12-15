// SPDX-License-Identifier: GPL-3.0-or-later
// Presents optional USB and Wireless ADB tools, including a graphical scrcpy launcher.
import AppKit
import SwiftUI

struct AdvancedView: View {
  @Bindable var model: MacAdvancedModel
  let onOpenBuiltInMirroring: () -> Void
  var selectedTool: AdvancedTool? = .scrcpy
  var onSelectTool: ((AdvancedTool) -> Void)? = nil

  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @AppStorage(ScreenMirroringNotificationPreferences.storageKey) private var mirroringNotificationsEnabled = true
  @State private var showingWirelessSheet = false
  @State private var showingToolchainOptions = false
  @State private var showingMoreMirrorOptions = false

  var body: some View {
    AniCeScrollView {
      if selectedTool == nil {
        directoryContent
          .padding(24)
          .frame(maxWidth: .infinity, alignment: .leading)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          VStack(alignment: .leading, spacing: 6) {
            Text(AdvancedTool.scrcpy.title).font(.system(size: 20 * fontScale, weight: .medium))
            Text("USB and Wireless ADB mirroring with scrcpy in a separate window.")
              .font(.system(size: 13 * fontScale))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.bottom, 18)

          if model.installation != nil {
            devicesSection
            mirroringOptionsSection
          }
          accessAndNotificationsSection
          toolchainSection
          footerRow
        }
        .padding(24)
        .frame(maxWidth: 680, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
      }
    }
    .onAppear { model.setVisible(true) }
    .onDisappear { model.setVisible(false) }
    .sheet(isPresented: $showingWirelessSheet) {
      WirelessAdbSheet(model: model, isPresented: $showingWirelessSheet)
        .preferredColorScheme(colorScheme)
    }
  }

  private var directoryContent: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Advanced").font(.system(size: 20 * fontScale, weight: .medium))
        Text("Optional tools for advanced workflows.")
          .font(.callout)
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      VStack(spacing: 0) {
        ForEach(AdvancedTool.allCases) { tool in
          directoryRow(for: tool)
        }
      }
    }
  }

  private func directoryRow(for tool: AdvancedTool) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button { onSelectTool?(tool) } label: {
          HStack(spacing: 12) {
            Image(systemName: tool.symbol)
              .font(.system(size: 17))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .frame(width: 20)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text(tool.title)
                .font(.system(size: 14 * fontScale, weight: .medium))
                .foregroundStyle(AniCePalette.primaryText(colorScheme))
              Text(directoryStatus(for: tool))
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)
            }
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(AniCeHoverButtonStyle())
        if tool == .scrcpy && model.installation != nil {
          if !model.runningSerials.isEmpty {
            Button("Stop") {
              for serial in model.runningSerials {
                model.stopMirroring(serial: serial)
              }
            }
            .buttonStyle(AniCeButtonStyle(compact: true))
          } else if let ready = model.devices.first(where: { $0.state == .ready && $0.transport == .usb })
            ?? model.devices.first(where: { $0.state == .ready }) {
            Button("Start") { model.startMirroring(device: ready) }
              .buttonStyle(AniCeButtonStyle(compact: true))
          }
        }
        Button { onSelectTool?(tool) } label: {
          Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .frame(width: 22, height: 40)
        }
        .buttonStyle(AniCeHoverButtonStyle())
        .accessibilityLabel("Open \(tool.title)")
      }
      rowDivider
    }
  }

  private func directoryStatus(for tool: AdvancedTool) -> String {
    switch tool {
    case .scrcpy:
      guard model.installation != nil else { return "Setup required · scrcpy not installed" }
      if !model.runningSerials.isEmpty {
        let count = model.runningSerials.count
        return "Mirroring \(count) \(count == 1 ? "device" : "devices")"
      }
      let readyCount = model.devices.filter { $0.state == .ready }.count
      if readyCount > 0 {
        return "\(readyCount) \(readyCount == 1 ? "device" : "devices") ready for ADB mirroring"
      }
      return "USB and Wireless ADB mirroring"
    }
  }

  // MARK: - Devices Section

  private var devicesSection: some View {
    sectionGroup("Devices") {
      VStack(alignment: .leading, spacing: 0) {
        if let err = model.launchError ?? model.deviceError {
          statusNote(err, color: AniCePalette.error(colorScheme)).padding(.top, 10)
        } else if let msg = model.actionMessage {
          statusNote(msg, color: AniCePalette.success(colorScheme)).padding(.top, 10)
        }

        if model.devices.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("Waiting for a phone").font(.system(size: 13 * fontScale, weight: .medium))
            statusNote("Connect over USB with USB debugging enabled, or pair over Wi-Fi.", color: AniCePalette.secondaryText(colorScheme))
          }
          .padding(.vertical, 10)
        } else {
          ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
            if index > 0 { rowDivider }
            deviceRow(device)
          }
        }

        rowDivider
        adaptiveSplit(spacing: 12) {
          Button { showingWirelessSheet = true } label: {
            HStack(spacing: 5) {
              Image(systemName: "wifi").font(.system(size: 11 * fontScale)).accessibilityHidden(true)
              Text("Pair over Wi-Fi…")
            }
            .foregroundStyle(AniCePalette.accent(colorScheme))
          }
          .buttonStyle(AniCeButtonStyle(quiet: true))
        } trailing: {
          Button { Task { await model.refreshDevices() } } label: {
            Text(model.refreshingDevices ? "Checking…" : "Refresh")
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          .buttonStyle(AniCeButtonStyle(quiet: true))
          .disabled(model.refreshingDevices)
        }
        .padding(.vertical, 6)
      }
    }
  }

  private func deviceRow(_ device: AdbDevice) -> some View {
    let isRunning = model.runningSerials.contains(device.serial)
    let isBusy = model.busySerial == device.serial

    return adaptiveSplit(spacing: 12, stackSpacing: 10, trailingAlignsRight: false) {
      HStack(spacing: 10) {
        Image(systemName: device.transport == .usb ? "cable.connector" : "wifi")
          .font(.system(size: 14 * fontScale))
          .foregroundStyle(isRunning ? AniCePalette.success(colorScheme) : (device.state == .ready ? AniCePalette.accent(colorScheme) : AniCePalette.secondaryText(colorScheme)))
          .frame(width: 20)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(device.displayName).font(.system(size: 13 * fontScale, weight: .medium)).lineLimit(1)
          statusNote(deviceStatusText(device, isRunning: isRunning), color: deviceStatusColor(device, isRunning: isRunning))
        }
      }
      .help("ADB serial: \(device.serial)")
    } trailing: {
      HStack(spacing: 8) {
        if device.state == .ready {
          if isRunning {
            Button("Stop") { model.stopMirroring(serial: device.serial) }
              .buttonStyle(AniCeButtonStyle(compact: true))
          } else {
            Button("Start mirroring") { model.startMirroring(device: device) }
              .buttonStyle(AniCeButtonStyle(prominent: true, compact: true))
              .disabled(isBusy)
          }
          if device.transport == .usb {
            Button(isBusy ? "Switching…" : "Use wirelessly") { Task { await model.switchToWireless(device: device) } }
              .buttonStyle(AniCeButtonStyle(compact: true))
              .disabled(model.busySerial != nil)
          } else {
            Button(isBusy ? "Disconnecting…" : "Disconnect") { Task { await model.disconnectWireless(device: device) } }
              .buttonStyle(AniCeButtonStyle(compact: true))
              .disabled(model.busySerial != nil)
          }
        } else {
          Button("Refresh") { Task { await model.refreshDevices() } }
            .buttonStyle(AniCeButtonStyle(compact: true))
            .disabled(model.refreshingDevices)
        }
      }
    }
    .padding(.vertical, 12)
  }

  private func deviceStatusText(_ device: AdbDevice, isRunning: Bool) -> String {
    if isRunning { return "Mirroring active · \(device.connectionDetail)" }
    switch device.state {
    case .ready: return "Ready · \(device.connectionDetail)"
    case .unauthorized: return "Tap Allow USB debugging on your phone"
    case .offline: return "Offline · Reconnect cable or Wi-Fi session"
    case .other(let raw): return "\(raw.capitalized) · \(device.connectionDetail)"
    }
  }

  private func deviceStatusColor(_ device: AdbDevice, isRunning: Bool) -> Color {
    if isRunning { return AniCePalette.success(colorScheme) }
    switch device.state {
    case .ready: return AniCePalette.secondaryText(colorScheme)
    case .unauthorized: return AniCePalette.warning(colorScheme)
    case .offline, .other: return AniCePalette.error(colorScheme)
    }
  }

  // MARK: - Mirroring Options Section

  private var mirroringOptionsSection: some View {
    sectionGroup("Mirroring options") {
      VStack(alignment: .leading, spacing: 0) {
        toggleRow("Forward phone audio", description: "Streams phone media audio inside the scrcpy window (Android 11+).", isOn: $model.options.forwardAudio)
        rowDivider
        toggleRow("Turn phone screen off", description: "Keeps the physical phone display off while mirroring.", isOn: $model.options.turnScreenOff)
        rowDivider
        toggleRow("Always on top", description: "Keeps the scrcpy window above other windows.", isOn: $model.options.alwaysOnTop)
        rowDivider
        toggleRow("Stay awake while plugged in", description: "Prevents sleep during USB mirroring.", isOn: $model.options.stayAwake)
        rowDivider
        pickerRow("Resolution", selection: $model.options.resolution, cases: ScrcpyResolutionPreset.allCases, label: \.title)
        rowDivider
        pickerRow("Max frame rate", selection: $model.options.maxFps, cases: ScrcpyFrameRatePreset.allCases, label: \.title)
        rowDivider
        pickerRow("Video bitrate", selection: $model.options.bitrate, cases: ScrcpyBitratePreset.allCases, label: \.title)
        rowDivider

        quietDisclosureButton(title: "More options", expanded: $showingMoreMirrorOptions)
          .padding(.vertical, 6)

        if showingMoreMirrorOptions {
          pickerRow(
            "Video codec",
            description: "H.264 is most compatible; H.265 can save Wi-Fi bandwidth.",
            selection: $model.options.videoCodec,
            cases: ScrcpyVideoCodec.allCases,
            label: \.title
          )
          rowDivider
          toggleRow("Borderless window", isOn: $model.options.borderless, verticalPadding: 8)
          rowDivider
          toggleRow("Show touches on phone", isOn: $model.options.showTouches, verticalPadding: 8)
          rowDivider
          toggleRow("Physical keyboard mode (UHID)", description: "Simulates a USB keyboard for international layouts.", isOn: $model.options.useUhidKeyboard, verticalPadding: 8)
        }
      }
    }
  }

  // MARK: - Access & Notifications Section

  private var accessAndNotificationsSection: some View {
    sectionGroup("Access & notifications") {
      VStack(alignment: .leading, spacing: 0) {
        toggleRow(
          "Allow phone to start scrcpy",
          description: "Lets your paired phone start or stop scrcpy on this Mac from Features → Screen Mirroring.",
          isOn: $model.allowRemoteScrcpy
        )
        rowDivider
        toggleRow(
          "Show mirroring notifications",
          description: "Shows a quiet notification with a Stop button while built-in mirroring or scrcpy is active.",
          isOn: $mirroringNotificationsEnabled
        )
      }
    }
  }

  // MARK: - Toolchain Section

  private var toolchainSection: some View {
    sectionGroup("scrcpy") {
      VStack(alignment: .leading, spacing: 8) {
        switch model.toolchainState {
        case .idle, .checking:
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Checking for scrcpy and ADB…").foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          .padding(.vertical, 10)

        case .notInstalled:
          VStack(alignment: .leading, spacing: 10) {
            Text("scrcpy is not installed yet. aniCe can download the latest official macOS release (including adb) into Application Support—nothing is bundled inside aniCe.")
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
            adaptiveButtons {
              Button("Download latest scrcpy") { model.downloadLatestToolchain() }.buttonStyle(AniCeButtonStyle(prominent: true))
              Button("Re-check Mac") { Task { await model.ensureToolchainChecked(force: true) } }.buttonStyle(AniCeButtonStyle())
            }
            statusNote("scrcpy and Android Platform-Tools (adb) are licensed under Apache-2.0.", color: AniCePalette.secondaryText(colorScheme))
          }
          .padding(.vertical, 10)

        case .downloading(let progress, let status):
          VStack(alignment: .leading, spacing: 8) {
            Text(status).font(.system(size: 13 * fontScale, weight: .medium))
            ProgressView(value: progress, total: 1.0).progressViewStyle(.linear)
            HStack {
              Text("\(Int(round(progress * 100)))%")
                .font(.system(size: 12 * fontScale, design: .monospaced))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              Spacer()
              Button("Cancel") { model.cancelDownload() }.buttonStyle(AniCeButtonStyle(compact: true))
            }
          }
          .padding(.vertical, 10)

        case .failed(let message):
          VStack(alignment: .leading, spacing: 10) {
            Text(message).foregroundStyle(AniCePalette.error(colorScheme)).fixedSize(horizontal: false, vertical: true)
            adaptiveButtons {
              Button("Try again") { model.downloadLatestToolchain() }.buttonStyle(AniCeButtonStyle(prominent: true))
              Button("Re-check Mac") { Task { await model.ensureToolchainChecked(force: true) } }.buttonStyle(AniCeButtonStyle())
              Button("Open on GitHub") { NSWorkspace.shared.open(ScrcpyReleaseSelector.releasesPageURL) }.buttonStyle(AniCeButtonStyle())
            }
          }
          .padding(.vertical, 10)

        case .ready(let installed):
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text("scrcpy \(installed.displayVersion)").font(.system(size: 13 * fontScale, weight: .medium))
              Spacer(minLength: 8)
              Text(installed.source.label).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }

            if let note = model.updateCheckNote {
              let color = model.updateCheckFailed
                ? AniCePalette.error(colorScheme)
                : (model.updateAvailable ? AniCePalette.accent(colorScheme) : AniCePalette.secondaryText(colorScheme))
              statusNote(note, color: color)
            }

            if model.updateAvailable, let latest = model.latestRelease {
              Button(installed.source == .managed ? "Install \(latest.tag)" : "Install aniCe copy (\(latest.tag))") {
                model.downloadLatestToolchain()
              }
              .buttonStyle(AniCeButtonStyle())
            }

            adaptiveSplit(spacing: 12) {
              quietDisclosureButton(title: "More options", expanded: $showingToolchainOptions)
            } trailing: {
              Button { Task { await model.checkForLatestRelease() } } label: {
                Text(model.checkingUpdate ? "Checking…" : "Check for updates")
                  .foregroundStyle(AniCePalette.accent(colorScheme))
                  .padding(.horizontal, 12)
              }
              .buttonStyle(AniCeButtonStyle(quiet: true))
              .disabled(model.checkingUpdate)
            }

            if showingToolchainOptions {
              VStack(alignment: .leading, spacing: 8) {
                Text(installed.installDirectory.path)
                  .font(.system(size: 11.5 * fontScale, design: .monospaced))
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                adaptiveButtons {
                  Button("Show in Finder") { model.revealToolchainInFinder() }.buttonStyle(AniCeButtonStyle(compact: true))
                  Button(installed.source == .managed ? "Reinstall latest" : "Use aniCe-managed copy") {
                    model.downloadLatestToolchain()
                  }
                  .buttonStyle(AniCeButtonStyle(compact: true))
                  if installed.source == .managed {
                    Button("Remove tools") { model.removeManagedToolchain() }.buttonStyle(AniCeButtonStyle(compact: true))
                  }
                }
              }
              .padding(.top, 2)
            }
          }
          .padding(.vertical, 10)
        }
      }
    }
  }

  // MARK: - Footer & Helpers

  private var footerRow: some View {
    VStack(alignment: .leading, spacing: 6) {
      statusNote("Options apply the next time you start scrcpy. Closing aniCe stops scrcpy windows started from here.", color: AniCePalette.secondaryText(colorScheme))
      Button(action: onOpenBuiltInMirroring) {
        HStack(spacing: 4) {
          Text("Open built-in Screen Mirroring (no ADB)")
          Image(systemName: "chevron.right").font(.system(size: 9.5 * fontScale, weight: .semibold)).accessibilityHidden(true)
        }
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      .buttonStyle(AniCeButtonStyle(quiet: true))
    }
  }

  private var rowDivider: some View {
    Divider().overlay(AniCePalette.separator(colorScheme))
  }

  private func statusNote(_ text: String, color: Color) -> some View {
    Text(text).font(.system(size: 12 * fontScale)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
  }

  private func toggleRow(_ title: String, description: String? = nil, isOn: Binding<Bool>, verticalPadding: CGFloat = 10) -> some View {
    Toggle(title, isOn: isOn)
      .toggleStyle(AniCePreferenceToggleStyle(description: description))
      .padding(.vertical, verticalPadding)
  }

  private func pickerRow<Option: Hashable & Identifiable>(
    _ title: String,
    description: String? = nil,
    selection: Binding<Option>,
    cases: [Option],
    label: KeyPath<Option, String>
  ) -> some View {
    AniCePreferenceRow(title, description: description, fontScale: fontScale) {
      Picker(title, selection: selection) {
        ForEach(cases) { option in Text(option[keyPath: label]).tag(option) }
      }
      .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
    }
    .frame(minHeight: 40)
    .padding(.vertical, description == nil ? 0 : 6)
  }

  private func adaptiveButtons<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { content() }
      VStack(alignment: .leading, spacing: 8) { content() }
    }
  }

  private func adaptiveSplit<Leading: View, Trailing: View>(
    spacing: CGFloat,
    stackSpacing: CGFloat = 4,
    trailingAlignsRight: Bool = true,
    @ViewBuilder leading: () -> Leading,
    @ViewBuilder trailing: () -> Trailing
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: spacing) {
        leading()
        Spacer(minLength: 8)
        trailing()
      }
      VStack(alignment: .leading, spacing: stackSpacing) {
        leading()
        trailing().frame(maxWidth: trailingAlignsRight ? .infinity : nil, alignment: .trailing)
      }
    }
  }

  private func quietDisclosureButton(title: String, expanded: Binding<Bool>) -> some View {
    Button { expanded.wrappedValue.toggle() } label: {
      HStack(spacing: 4) {
        Text(title)
        Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.forward")
          .font(.system(size: 9 * fontScale, weight: .semibold))
          .accessibilityHidden(true)
      }
      .foregroundStyle(AniCePalette.secondaryText(colorScheme))
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
    .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
  }

  private func sectionGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.system(size: 13 * fontScale, weight: .medium)).foregroundStyle(AniCePalette.primaryText(colorScheme))
      VStack(alignment: .leading, spacing: 0, content: content)
        .font(.system(size: 13 * fontScale))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.5) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.bottom, 18)
  }
}

// MARK: - Wireless ADB Pairing & Connect Sheet

private struct WirelessAdbSheet: View {
  @Bindable var model: MacAdvancedModel
  @Binding var isPresented: Bool

  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @State private var pairEndpoint = ""
  @State private var pairingCode = ""
  @State private var connectEndpoint = ""

  var body: some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text("Pair or connect over Wi-Fi").font(.system(size: 18 * fontScale, weight: .medium))
          Spacer()
          Button { isPresented = false } label: { Image(systemName: "xmark") }
            .buttonStyle(AniCeHoverButtonStyle())
            .accessibilityLabel("Close Wireless ADB setup")
        }

        Text("On Android 11+, open Settings → Developer options → Wireless debugging. Both devices must be on the same Wi-Fi network.")
          .font(.system(size: 12.5 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .fixedSize(horizontal: false, vertical: true)

        if !model.discoveredEndpoints.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("Detected on local Wi-Fi").font(.system(size: 12.5 * fontScale, weight: .medium))
            ForEach(model.discoveredEndpoints) { endpoint in
              HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(endpoint.address).font(.system(size: 12.5 * fontScale, design: .monospaced))
                  Text("\(endpoint.kind.rawValue) service · \(endpoint.name)")
                    .font(.system(size: 11.5 * fontScale))
                    .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                    .lineLimit(1)
                }
                Spacer()
                Button(endpoint.kind == .pairing ? "Use for pairing" : "Use to connect") {
                  if endpoint.kind == .pairing { pairEndpoint = endpoint.address } else { connectEndpoint = endpoint.address }
                }
                .buttonStyle(AniCeButtonStyle(compact: true))
              }
              .padding(10)
              .background(AniCePalette.secondarySurface(colorScheme), in: RoundedRectangle(cornerRadius: 8))
            }
          }
        }

        stepCard(
          "1. Pair a new phone (one time)",
          subtitle: "Tap Pair device with pairing code on your phone, then enter the IP:Port and 6-digit code shown there."
        ) {
          HStack(spacing: 8) {
            TextField("Pairing IP:Port (e.g. 192.168.1.42:37123)", text: $pairEndpoint).textFieldStyle(.roundedBorder)
            TextField("6-digit code", text: $pairingCode).textFieldStyle(.roundedBorder).frame(width: 110)
          }
          Button(model.wirelessBusy ? "Pairing…" : "Pair device") {
            Task { if await model.pairWireless(endpoint: pairEndpoint, code: pairingCode) { pairingCode = "" } }
          }
          .buttonStyle(AniCeButtonStyle(prominent: true))
          .disabled(
            model.wirelessBusy
              || pairEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
        }

        stepCard(
          "2. Connect to Wireless debugging",
          subtitle: "Enter the main IP address & Port shown on your phone’s Wireless debugging screen (different from the temporary pairing port)."
        ) {
          HStack(spacing: 8) {
            TextField("Connect IP:Port (e.g. 192.168.1.42:41234)", text: $connectEndpoint).textFieldStyle(.roundedBorder)
            Button(model.wirelessBusy ? "Connecting…" : "Connect") {
              Task { if await model.connectWireless(endpoint: connectEndpoint) { isPresented = false } }
            }
            .buttonStyle(AniCeButtonStyle(prominent: true))
            .disabled(model.wirelessBusy || connectEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }

        if let error = model.wirelessError {
          Text(error).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.error(colorScheme)).fixedSize(horizontal: false, vertical: true)
        } else if let message = model.wirelessMessage {
          Text(message).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.success(colorScheme)).fixedSize(horizontal: false, vertical: true)
        }

        HStack {
          Spacer()
          Button("Done") { isPresented = false }.buttonStyle(AniCeButtonStyle()).keyboardShortcut(.cancelAction)
        }
      }
      .padding(24)
    }
    .frame(minWidth: 460, idealWidth: 500, maxHeight: 620)
    .background(AniCePalette.surface(colorScheme))
    .foregroundStyle(AniCePalette.primaryText(colorScheme))
    .onAppear { model.setWirelessSheetOpen(true) }
    .onDisappear { model.setWirelessSheetOpen(false) }
  }

  private func stepCard<Content: View>(_ title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title).font(.system(size: 13 * fontScale, weight: .medium))
      Text(subtitle)
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .fixedSize(horizontal: false, vertical: true)
      content()
    }
    .padding(12)
    .background(AniCePalette.secondarySurface(colorScheme), in: RoundedRectangle(cornerRadius: 10))
  }
}

// SPDX-License-Identifier: GPL-3.0-or-later
// Presents optional USB and Wireless ADB tools, including a graphical scrcpy launcher.
import AppKit
import SwiftUI

struct AdvancedView: View {
  @Bindable var model: MacAdvancedModel
  let onOpenBuiltInMirroring: () -> Void
  let onOpenGuide: () -> Void

  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @State private var showingWirelessSheet = false
  @State private var showingToolchainOptions = false
  @State private var showingMoreMirrorOptions = false

  var body: some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 0) {
        headerSection
          .padding(.bottom, 18)

        if model.installation != nil {
          devicesSection
          mirroringOptionsSection
          toolchainSection
        } else {
          toolchainSection
        }

        footerRow
      }
      .padding(24)
      .frame(maxWidth: 680, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .onAppear { model.setVisible(true) }
    .onDisappear { model.setVisible(false) }
    .sheet(isPresented: $showingWirelessSheet) {
      WirelessAdbSheet(model: model, isPresented: $showingWirelessSheet)
        .preferredColorScheme(colorScheme)
    }
  }

  private var headerSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Advanced")
        .font(.system(size: 20 * fontScale, weight: .medium))
      Text("USB and Wireless ADB mirroring with scrcpy in a separate window.")
        .font(.system(size: 13 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Devices Section

  private var devicesSection: some View {
    sectionGroup("Devices") {
      VStack(alignment: .leading, spacing: 0) {
        if let actionMessage = model.actionMessage {
          Text(actionMessage)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.success(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }
        if let deviceError = model.deviceError {
          Text(deviceError)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.error(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }
        if let launchError = model.launchError {
          Text(launchError)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.error(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }

        if model.devices.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("Waiting for a phone")
              .font(.system(size: 13 * fontScale, weight: .medium))
            Text("Connect over USB with USB debugging enabled, or pair over Wi-Fi.")
              .font(.system(size: 12 * fontScale))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.vertical, 10)
        } else {
          ForEach(Array(model.devices.enumerated()), id: \.element.id) { index, device in
            if index > 0 {
              Divider().overlay(AniCePalette.separator(colorScheme))
            }
            deviceRow(device)
          }
        }

        Divider().overlay(AniCePalette.separator(colorScheme))
        deviceFooterActions
          .padding(.vertical, 6)
      }
    }
  }

  private var deviceFooterActions: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        pairOverWifiButton
        Spacer(minLength: 8)
        refreshDevicesButton
      }
      VStack(alignment: .leading, spacing: 4) {
        pairOverWifiButton
        refreshDevicesButton
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  private var pairOverWifiButton: some View {
    Button { showingWirelessSheet = true } label: {
      HStack(spacing: 5) {
        Image(systemName: "wifi")
          .font(.system(size: 11 * fontScale))
          .accessibilityHidden(true)
        Text("Pair over Wi-Fi…")
      }
      .foregroundStyle(AniCePalette.accent(colorScheme))
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
  }

  private var refreshDevicesButton: some View {
    Button { Task { await model.refreshDevices() } } label: {
      Text(model.refreshingDevices ? "Checking…" : "Refresh")
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
    .disabled(model.refreshingDevices)
  }

  private func deviceRow(_ device: AdbDevice) -> some View {
    let isRunning = model.runningSerials.contains(device.serial)
    let isBusy = model.busySerial == device.serial

    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: 12) {
        deviceMetadata(device, isRunning: isRunning)
        Spacer(minLength: 8)
        deviceActions(device, isRunning: isRunning, isBusy: isBusy)
      }
      VStack(alignment: .leading, spacing: 10) {
        deviceMetadata(device, isRunning: isRunning)
        deviceActions(device, isRunning: isRunning, isBusy: isBusy)
      }
    }
    .padding(.vertical, 12)
  }

  private func deviceMetadata(_ device: AdbDevice, isRunning: Bool) -> some View {
    HStack(spacing: 10) {
      Image(systemName: device.transport == .usb ? "cable.connector" : "wifi")
        .font(.system(size: 14 * fontScale))
        .foregroundStyle(isRunning ? AniCePalette.success(colorScheme) : (device.state == .ready ? AniCePalette.accent(colorScheme) : AniCePalette.secondaryText(colorScheme)))
        .frame(width: 20)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(device.displayName)
          .font(.system(size: 13 * fontScale, weight: .medium))
          .lineLimit(1)
        Text(deviceStatusText(device, isRunning: isRunning))
          .font(.system(size: 12 * fontScale))
          .foregroundStyle(deviceStatusColor(device, isRunning: isRunning))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .help("ADB serial: \(device.serial)")
  }

  private func deviceStatusText(_ device: AdbDevice, isRunning: Bool) -> String {
    if isRunning { return "Mirroring active · \(device.connectionDetail)" }
    switch device.state {
    case .ready:
      return "Ready · \(device.connectionDetail)"
    case .unauthorized:
      return "Tap Allow USB debugging on your phone"
    case .offline:
      return "Offline · Reconnect cable or Wi-Fi session"
    case .other(let raw):
      return "\(raw.capitalized) · \(device.connectionDetail)"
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

  @ViewBuilder private func deviceActions(_ device: AdbDevice, isRunning: Bool, isBusy: Bool) -> some View {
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
          Button(isBusy ? "Switching…" : "Use wirelessly") {
            Task { await model.switchToWireless(device: device) }
          }
          .buttonStyle(AniCeButtonStyle(compact: true))
          .disabled(model.busySerial != nil)
        } else {
          Button(isBusy ? "Disconnecting…" : "Disconnect") {
            Task { await model.disconnectWireless(device: device) }
          }
          .buttonStyle(AniCeButtonStyle(compact: true))
          .disabled(model.busySerial != nil)
        }
      } else {
        Button("Refresh") { Task { await model.refreshDevices() } }
          .buttonStyle(AniCeButtonStyle(compact: true))
      }
    }
  }

  // MARK: - Mirroring Options Section

  private var mirroringOptionsSection: some View {
    sectionGroup("Mirroring options") {
      VStack(alignment: .leading, spacing: 0) {
        Toggle("Forward phone audio", isOn: $model.options.forwardAudio)
          .toggleStyle(AniCePreferenceToggleStyle(description: "Streams phone media audio inside the scrcpy window (Android 11+)."))
          .padding(.vertical, 10)
        Divider().overlay(AniCePalette.separator(colorScheme))

        Toggle("Turn phone screen off", isOn: $model.options.turnScreenOff)
          .toggleStyle(AniCePreferenceToggleStyle(description: "Keeps the physical phone display off while mirroring."))
          .padding(.vertical, 10)
        Divider().overlay(AniCePalette.separator(colorScheme))

        Toggle("Always on top", isOn: $model.options.alwaysOnTop)
          .toggleStyle(AniCePreferenceToggleStyle(description: "Keeps the scrcpy window above other windows."))
          .padding(.vertical, 10)
        Divider().overlay(AniCePalette.separator(colorScheme))

        Toggle("Stay awake while plugged in", isOn: $model.options.stayAwake)
          .toggleStyle(AniCePreferenceToggleStyle(description: "Prevents sleep during USB mirroring."))
          .padding(.vertical, 10)
        Divider().overlay(AniCePalette.separator(colorScheme))

        AniCePreferenceRow("Resolution", fontScale: fontScale) {
          Picker("Resolution", selection: $model.options.resolution) {
            ForEach(ScrcpyResolutionPreset.allCases) { preset in
              Text(preset.title).tag(preset)
            }
          }
          .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
        }
        .frame(minHeight: 40)
        Divider().overlay(AniCePalette.separator(colorScheme))

        AniCePreferenceRow("Max frame rate", fontScale: fontScale) {
          Picker("Max frame rate", selection: $model.options.maxFps) {
            ForEach(ScrcpyFrameRatePreset.allCases) { preset in
              Text(preset.title).tag(preset)
            }
          }
          .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
        }
        .frame(minHeight: 40)
        Divider().overlay(AniCePalette.separator(colorScheme))

        AniCePreferenceRow("Video bitrate", fontScale: fontScale) {
          Picker("Video bitrate", selection: $model.options.bitrate) {
            ForEach(ScrcpyBitratePreset.allCases) { preset in
              Text(preset.title).tag(preset)
            }
          }
          .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
        }
        .frame(minHeight: 40)
        Divider().overlay(AniCePalette.separator(colorScheme))

        VStack(alignment: .leading, spacing: 0) {
          quietDisclosureButton(title: "More options", expanded: $showingMoreMirrorOptions)
            .padding(.vertical, 6)

          if showingMoreMirrorOptions {
            AniCePreferenceRow("Video codec", description: "H.264 is most compatible; H.265 can save Wi-Fi bandwidth.", fontScale: fontScale) {
              Picker("Video codec", selection: $model.options.videoCodec) {
                ForEach(ScrcpyVideoCodec.allCases) { codec in
                  Text(codec.title).tag(codec)
                }
              }
              .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
            }
            .padding(.vertical, 6)
            Divider().overlay(AniCePalette.separator(colorScheme))

            Toggle("Borderless window", isOn: $model.options.borderless)
              .toggleStyle(AniCePreferenceToggleStyle())
              .padding(.vertical, 8)
            Divider().overlay(AniCePalette.separator(colorScheme))

            Toggle("Show touches on phone", isOn: $model.options.showTouches)
              .toggleStyle(AniCePreferenceToggleStyle())
              .padding(.vertical, 8)
            Divider().overlay(AniCePalette.separator(colorScheme))

            Toggle("Physical keyboard mode (UHID)", isOn: $model.options.useUhidKeyboard)
              .toggleStyle(AniCePreferenceToggleStyle(description: "Simulates a USB keyboard for international layouts."))
              .padding(.vertical, 8)
          }
        }
      }
    }
  }

  // MARK: - Toolchain Section (Matches Settings → Updates rhythm)

  private var toolchainSection: some View {
    sectionGroup("scrcpy") {
      VStack(alignment: .leading, spacing: 8) {
        switch model.toolchainState {
        case .idle, .checking:
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Checking for scrcpy and ADB…")
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          .padding(.vertical, 10)

        case .notInstalled:
          VStack(alignment: .leading, spacing: 10) {
            Text("scrcpy is not installed yet. aniCe can download the latest official macOS release (including adb) into Application Support—nothing is bundled inside aniCe.")
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { notInstalledActions }
              VStack(alignment: .leading, spacing: 8) { notInstalledActions }
            }
            Text("scrcpy and Android Platform-Tools (adb) are licensed under Apache-2.0.")
              .font(.system(size: 12 * fontScale))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.vertical, 10)

        case .downloading(let progress, let status):
          VStack(alignment: .leading, spacing: 8) {
            Text(status)
              .font(.system(size: 13 * fontScale, weight: .medium))
            ProgressView(value: progress, total: 1.0)
              .progressViewStyle(.linear)
            HStack {
              Text("\(Int(round(progress * 100)))%")
                .font(.system(size: 12 * fontScale, design: .monospaced))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              Spacer()
              Button("Cancel") { model.cancelDownload() }
                .buttonStyle(AniCeButtonStyle(compact: true))
            }
          }
          .padding(.vertical, 10)

        case .failed(let message):
          VStack(alignment: .leading, spacing: 10) {
            Text(message)
              .foregroundStyle(AniCePalette.error(colorScheme))
              .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { failedActions }
              VStack(alignment: .leading, spacing: 8) { failedActions }
            }
          }
          .padding(.vertical, 10)

        case .ready(let installed):
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text("scrcpy \(installed.displayVersion)")
                .font(.system(size: 13 * fontScale, weight: .medium))
              Spacer(minLength: 8)
              Text(installed.source.label)
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }

            if let note = model.updateCheckNote {
              Text(note)
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(
                  model.updateCheckFailed
                    ? AniCePalette.error(colorScheme)
                    : (model.updateAvailable ? AniCePalette.accent(colorScheme) : AniCePalette.secondaryText(colorScheme))
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            if model.updateAvailable, let latest = model.latestRelease {
              Button(installed.source == .managed ? "Install \(latest.tag)" : "Install aniCe copy (\(latest.tag))") {
                model.downloadLatestToolchain()
              }
              .buttonStyle(AniCeButtonStyle())
            }

            // Mirrors Settings → Updates action row: leading "More options ▸", trailing quiet accent "Check for updates".
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 12) {
                quietDisclosureButton(title: "More options", expanded: $showingToolchainOptions)
                Spacer(minLength: 0)
                checkToolchainUpdatesButton
              }
              VStack(alignment: .leading, spacing: 4) {
                quietDisclosureButton(title: "More options", expanded: $showingToolchainOptions)
                checkToolchainUpdatesButton
                  .frame(maxWidth: .infinity, alignment: .trailing)
              }
            }

            if showingToolchainOptions {
              VStack(alignment: .leading, spacing: 8) {
                Text(installed.installDirectory.path)
                  .font(.system(size: 11.5 * fontScale, design: .monospaced))
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                  HStack(spacing: 8) { toolchainDetailButtons(installed) }
                  VStack(alignment: .leading, spacing: 8) { toolchainDetailButtons(installed) }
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

  private var checkToolchainUpdatesButton: some View {
    Button { Task { await model.checkForLatestRelease() } } label: {
      Text(model.checkingUpdate ? "Checking…" : "Check for updates")
        .foregroundStyle(AniCePalette.accent(colorScheme))
        .padding(.horizontal, 12)
    }
    .buttonStyle(AniCeButtonStyle(quiet: true))
    .disabled(model.checkingUpdate)
  }

  @ViewBuilder private var notInstalledActions: some View {
    Button("Download latest scrcpy") { model.downloadLatestToolchain() }
      .buttonStyle(AniCeButtonStyle(prominent: true))
    Button("Re-check Mac") { Task { await model.ensureToolchainChecked() } }
      .buttonStyle(AniCeButtonStyle())
  }

  @ViewBuilder private var failedActions: some View {
    Button("Try again") { model.downloadLatestToolchain() }
      .buttonStyle(AniCeButtonStyle(prominent: true))
    Button("Re-check Mac") { Task { await model.ensureToolchainChecked() } }
      .buttonStyle(AniCeButtonStyle())
    Button("Open on GitHub") {
      NSWorkspace.shared.open(ScrcpyReleaseSelector.releasesPageURL)
    }
    .buttonStyle(AniCeButtonStyle())
  }

  @ViewBuilder private func toolchainDetailButtons(_ installed: AdbToolchainInstallation) -> some View {
    Button("Show in Finder") { model.revealToolchainInFinder() }
      .buttonStyle(AniCeButtonStyle(compact: true))
    Button(installed.source == .managed ? "Reinstall latest" : "Use aniCe-managed copy") {
      model.downloadLatestToolchain()
    }
    .buttonStyle(AniCeButtonStyle(compact: true))
    if installed.source == .managed {
      Button("Remove tools") { model.removeManagedToolchain() }
        .buttonStyle(AniCeButtonStyle(compact: true))
    }
  }

  // MARK: - Footer & Shared Helpers

  private var footerRow: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Options apply the next time you start scrcpy. Closing aniCe stops scrcpy windows started from here.")
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .fixedSize(horizontal: false, vertical: true)
      Button(action: onOpenBuiltInMirroring) {
        HStack(spacing: 4) {
          Text("Open built-in Screen Mirroring (no ADB)")
          Image(systemName: "chevron.right")
            .font(.system(size: 9.5 * fontScale, weight: .semibold))
            .accessibilityHidden(true)
        }
        .font(.system(size: 12 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }
      .buttonStyle(AniCeButtonStyle(quiet: true))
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
      Text(title)
        .font(.system(size: 13 * fontScale, weight: .medium))
        .foregroundStyle(AniCePalette.primaryText(colorScheme))
      VStack(alignment: .leading, spacing: 0, content: content)
        .font(.system(size: 13 * fontScale))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
          RoundedRectangle(cornerRadius: 10)
            .stroke(AniCePalette.separator(colorScheme), lineWidth: 0.5)
        }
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
          Text("Pair or connect over Wi-Fi")
            .font(.system(size: 18 * fontScale, weight: .medium))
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
            Text("Detected on local Wi-Fi")
              .font(.system(size: 12.5 * fontScale, weight: .medium))
            ForEach(model.discoveredEndpoints) { endpoint in
              HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(endpoint.address)
                    .font(.system(size: 12.5 * fontScale, design: .monospaced))
                  Text("\(endpoint.kind.rawValue) service · \(endpoint.name)")
                    .font(.system(size: 11.5 * fontScale))
                    .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                    .lineLimit(1)
                }
                Spacer()
                Button(endpoint.kind == .pairing ? "Use for pairing" : "Use to connect") {
                  if endpoint.kind == .pairing {
                    pairEndpoint = endpoint.address
                  } else {
                    connectEndpoint = endpoint.address
                  }
                }
                .buttonStyle(AniCeButtonStyle(compact: true))
              }
              .padding(10)
              .background(AniCePalette.secondarySurface(colorScheme), in: RoundedRectangle(cornerRadius: 8))
            }
          }
        }

        VStack(alignment: .leading, spacing: 10) {
          Text("1. Pair a new phone (one time)")
            .font(.system(size: 13 * fontScale, weight: .medium))
          Text("Tap Pair device with pairing code on your phone, then enter the IP:Port and 6-digit code shown there.")
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 8) {
            TextField("Pairing IP:Port (e.g. 192.168.1.42:37123)", text: $pairEndpoint)
              .textFieldStyle(.roundedBorder)
            TextField("6-digit code", text: $pairingCode)
              .textFieldStyle(.roundedBorder)
              .frame(width: 110)
          }
          Button(model.wirelessBusy ? "Pairing…" : "Pair device") {
            Task {
              let ok = await model.pairWireless(endpoint: pairEndpoint, code: pairingCode)
              if ok { pairingCode = "" }
            }
          }
          .buttonStyle(AniCeButtonStyle(prominent: true))
          .disabled(model.wirelessBusy || pairEndpoint.trimmingCharacters(in: .whitespaces).isEmpty || pairingCode.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(12)
        .background(AniCePalette.secondarySurface(colorScheme), in: RoundedRectangle(cornerRadius: 10))

        VStack(alignment: .leading, spacing: 10) {
          Text("2. Connect to Wireless debugging")
            .font(.system(size: 13 * fontScale, weight: .medium))
          Text("Enter the main IP address & Port shown on your phone’s Wireless debugging screen (different from the temporary pairing port).")
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 8) {
            TextField("Connect IP:Port (e.g. 192.168.1.42:41234)", text: $connectEndpoint)
              .textFieldStyle(.roundedBorder)
            Button(model.wirelessBusy ? "Connecting…" : "Connect") {
              Task {
                if await model.connectWireless(endpoint: connectEndpoint) {
                  isPresented = false
                }
              }
            }
            .buttonStyle(AniCeButtonStyle(prominent: true))
            .disabled(model.wirelessBusy || connectEndpoint.trimmingCharacters(in: .whitespaces).isEmpty)
          }
        }
        .padding(12)
        .background(AniCePalette.secondarySurface(colorScheme), in: RoundedRectangle(cornerRadius: 10))

        if let message = model.wirelessMessage {
          Text(message)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.success(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.wirelessError {
          Text(error)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.error(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }

        HStack {
          Spacer()
          Button("Done") { isPresented = false }
            .buttonStyle(AniCeButtonStyle())
            .keyboardShortcut(.cancelAction)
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
}

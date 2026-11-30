import SwiftUI
import VigilCore

// MARK: - Header

struct HeaderRow: View {
    let coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: coordinator.anyFeatureActive ? "sun.max.fill" : "moon.zzz")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(coordinator.anyFeatureActive ? .green : .secondary)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Vigil")
                    .font(.system(size: 17, weight: .semibold))
                Text(subtitleText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if coordinator.permissions.hasRequiredMissing {
                Button {
                    coordinator.openSetup(focusOn: coordinator.firstMissingStep)
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Setup needs attention")
                .help("Setup needs attention")
            }

            if coordinator.isBusy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Working")
            }
        }
    }

    private var subtitleText: String {
        switch (coordinator.caffeinate.isActive, coordinator.lidAwake.isActive) {
        case (false, false): "Idle"
        case (true, false):  "Keeping your Mac awake"
        case (false, true):  "Keeping your Mac awake, lid closed"
        case (true, true):   "Never letting your Mac sleep"
        }
    }
}

// MARK: - Diagnostics disclosure

struct DiagnosticsDisclosure: View {
    let report: StatusReport?
    @State private var expanded = false

    var body: some View {
        InlineDisclosure(title: "Diagnostics", isExpanded: $expanded) {
            HStack(spacing: 6) {
                Image(systemName: "stethoscope")
                    .font(.caption2)
                    .accessibilityHidden(true)
                Text("Diagnostics")
                    .font(.caption2.weight(.semibold))
                    .tracking(0.4)
            }
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                if let report {
                    diagnosticsRow("Power source", report.battery.source)
                    if let percent = report.battery.percent {
                        diagnosticsRow("Battery", "\(percent) \(report.battery.state ?? "")")
                    }
                    diagnosticsRow("Detected displays", "\(report.displays.count)")
                    diagnosticsRow("Lid", lidLabel(report.power.clamshellClosed))
                    diagnosticsRow("Keyboard backlight API", report.keyboardBacklight.apiAvailable ? "Available" : "Unavailable")
                    diagnosticsRow("Vigil version", report.version)
                } else {
                    Text("No diagnostics available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.tertiary)
    }

    private func lidLabel(_ closed: Bool?) -> String {
        switch closed {
        case .some(true):  "Closed"
        case .some(false): "Open"
        case .none:        "Unknown"
        }
    }

    private func diagnosticsRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Footer

struct FooterBar: View {
    let coordinator: AppCoordinator
    let updateController: UpdateController

    var body: some View {
        HStack(spacing: 8) {
            Text(coordinator.lastMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)

            Spacer()

            Button {
                coordinator.openSetup(focusOn: .welcome)
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Open Setup")
            .help("Setup… (⌘,)")
            .keyboardShortcut(",", modifiers: .command)
            .disabled(coordinator.isBusy)
            .buttonStyle(.plain)

            Button {
                coordinator.doctor()
            } label: {
                Image(systemName: "doc.on.clipboard")
            }
            .accessibilityLabel("Copy diagnostics to clipboard")
            .help("Copy diagnostics to clipboard")
            .disabled(coordinator.isBusy)
            .buttonStyle(.plain)

            Button {
                if updateController.isConfigured {
                    updateController.checkForUpdates()
                }
            } label: {
                Image(systemName: "arrow.down.circle")
            }
            .accessibilityLabel("Check for updates")
            .help(updateController.isConfigured
                  ? "Check for updates"
                  : "Auto-updates are configured in signed release builds only")
            .disabled(coordinator.isBusy || !updateController.canCheckForUpdates)
            .buttonStyle(.plain)

            if coordinator.anyFeatureActive {
                Button {
                    coordinator.turnOffAll()
                } label: {
                    Image(systemName: "stop.circle")
                }
                .accessibilityLabel("Turn off all features")
                .help("Turn off all features")
                .disabled(coordinator.isBusy)
                .buttonStyle(.plain)
            }

            if coordinator.helperApproved {
                Button {
                    coordinator.revokeApproval()
                } label: {
                    Image(systemName: "lock.slash")
                }
                .accessibilityLabel("Revoke approval")
                .help("Revoke approval")
                .disabled(coordinator.isBusy)
                .buttonStyle(.plain)
            }

            Button {
                coordinator.quit()
            } label: {
                Image(systemName: "power")
            }
            .accessibilityLabel("Quit Vigil")
            .help(coordinator.anyFeatureActive
                  ? "Quit Vigil (active features keep running in the background)"
                  : "Quit Vigil (⌘Q)")
            .keyboardShortcut("q", modifiers: .command)
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Top-level popover

struct MenuContentView: View {
    let coordinator: AppCoordinator
    let updateController: UpdateController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HeaderRow(coordinator: coordinator)

            FeatureCard(
                title: "Caffeinate",
                subtitle: coordinator.caffeinate.subtitle,
                systemImage: "eye.fill",
                isBusy: coordinator.isBusy,
                isDisabled: coordinator.isTranslocated,
                vm: coordinator.caffeinate,
                onToggle: { coordinator.toggle(.caffeinate) },
                notifyOnExpiry: Binding(
                    get: { coordinator.notifyOnExpiry(for: .caffeinate) },
                    set: { coordinator.setNotifyOnExpiry($0, for: .caffeinate) }
                )
            ) {
                BatteryFloorControl(
                    vm: coordinator.caffeinate,
                    isBusy: coordinator.isBusy,
                    hasInternalBattery: coordinator.hasInternalBattery
                )
            }

            FeatureCard(
                title: "Lid-Awake",
                subtitle: coordinator.lidAwake.subtitle,
                systemImage: "laptopcomputer",
                isBusy: coordinator.isBusy,
                isDisabled: coordinator.isTranslocated,
                vm: coordinator.lidAwake,
                onToggle: { coordinator.toggle(.lidAwake) },
                notifyOnExpiry: Binding(
                    get: { coordinator.notifyOnExpiry(for: .lidAwake) },
                    set: { coordinator.setNotifyOnExpiry($0, for: .lidAwake) }
                )
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    if let banner = lidAwakeApprovalBanner {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "lock.open")
                                .foregroundStyle(.orange)
                                .font(.caption)
                                .accessibilityHidden(true)
                            Text(banner)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Button("Open Setup") {
                                coordinator.openSetup(focusOn: .approveAdmin)
                            }
                            .buttonStyle(.plain)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tint)
                        }
                    }

                    BatteryFloorControl(
                        vm: coordinator.lidAwake,
                        isBusy: coordinator.isBusy,
                        hasInternalBattery: coordinator.hasInternalBattery
                    )

                    LidAwakeVisualToggles(coordinator: coordinator)

                    if coordinator.pendingBatteryConfirmation == .lidAwake {
                        Text("On battery power — click Turn On again to confirm.")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            DiagnosticsDisclosure(report: coordinator.statusReport)

            Divider()

            FooterBar(coordinator: coordinator, updateController: updateController)
        }
        .padding(14)
        .frame(width: 400)
        .background(
            Button("") { coordinator.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .hidden()
        )
        .onAppear { coordinator.refresh() }
    }

    /// Single authoritative approval notice inside the Lid-Awake card (avoids
    /// stacking separate orange lines for approval, timer, and battery floor).
    private var lidAwakeApprovalBanner: String? {
        guard !coordinator.helperApproved else { return nil }
        let needsTimer = coordinator.lidAwake.duration != .indefinite
        let needsFloor = coordinator.lidAwake.effectiveBatteryFloor != nil
        switch (needsTimer, needsFloor) {
        case (true, true):
            return "Approve All required for timed sessions and battery floor."
        case (true, false):
            return "Approve All required for time-limited Lid-Awake."
        case (false, true):
            return "Approve All required for the battery floor."
        case (false, false):
            return "Approval needed for passwordless Lid-Awake."
        }
    }
}

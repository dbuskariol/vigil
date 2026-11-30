import SwiftUI
import VigilCore

// MARK: - Compact picker menu (shared by Duration & Battery Floor)

/// Compact borderless `Menu` wrapping an inline `Picker`. Shared by both the
/// session duration selector and the low-battery floor selector.
struct CompactPickerMenu<Selection: Hashable>: View {
    let title: String
    let options: [Selection]
    @Binding var selection: Selection
    let label: (Selection) -> String
    let disabled: Bool

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(label(selection)).font(.system(size: 12, weight: .medium))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(disabled ? .secondary : .primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

// MARK: - Countdown label

/// Updates once per second while the popover is open.
struct TimeRemainingLabel: View {
    let expiresAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(expiresAt.timeIntervalSince(context.date)))
            let text = Self.format(remaining)
            HStack(spacing: 4) {
                Image(systemName: "timer")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 11))
                    .accessibilityHidden(true)
                Text(text)
                    .monospacedDigit()
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Time remaining: \(text)")
        }
    }

    private static func format(_ s: Int) -> String {
        if s >= 3600 {
            return String(format: "%dh %02dm left", s / 3600, (s % 3600) / 60)
        }
        if s >= 60 {
            return String(format: "%dm %02ds left", s / 60, s % 60)
        }
        return "\(s)s left"
    }
}

// MARK: - Feature card

struct FeatureCard<Accessory: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let isBusy: Bool
    let isDisabled: Bool
    @Bindable var vm: FeatureViewModel
    let onToggle: () -> Void
    @Binding var notifyOnExpiry: Bool
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(vm.isActive ? .green : .secondary)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle(title, isOn: Binding(
                    get: { vm.isActive },
                    set: { _ in onToggle() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(isBusy || isDisabled)
                .accessibilityLabel(title)
            }

            HStack {
                Text("Duration").font(.caption).foregroundStyle(.secondary)
                Spacer()
                CompactPickerMenu(
                    title: "\(title) duration",
                    options: Duration.allCases,
                    selection: $vm.duration,
                    label: \.displayName,
                    disabled: vm.isActive || isBusy
                )
            }

            if vm.isActive, let expiresAt = vm.session?.expiresAt {
                TimeRemainingLabel(expiresAt: expiresAt)
            }

            HStack {
                Toggle("Notify when timer ends", isOn: $notifyOnExpiry)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            accessory()

            FeatureStatsRow(vm: vm)
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Lid-Awake visual sub-options

struct LidAwakeVisualToggles: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Dim display on close", isOn: $coordinator.dimDisplayOnClose)
                .toggleStyle(.checkbox)
                .font(.caption)
            Toggle("Dim keyboard backlight on close", isOn: $coordinator.dimKeyboardOnClose)
                .toggleStyle(.checkbox)
                .font(.caption)
        }
        .disabled(coordinator.lidAwake.isActive || coordinator.isBusy)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Battery floor control

struct BatteryFloorControl: View {
    @Bindable var vm: FeatureViewModel
    let isBusy: Bool
    let hasInternalBattery: Bool

    static let presets: [Int] = [10, 15, 20, 25, 30]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle("Disable on low battery", isOn: $vm.batteryFloorEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                CompactPickerMenu(
                    title: "\(vm.feature.displayName) battery floor",
                    options: Self.presets,
                    selection: $vm.batteryFloorPercent,
                    label: { "\($0)%" },
                    disabled: !vm.batteryFloorEnabled || vm.isActive || isBusy || !hasInternalBattery
                )
                Spacer(minLength: 0)
            }
            Text("Auto-disables \(vm.feature.displayName) on battery so the Mac sleeps normally.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(vm.isActive || isBusy || !hasInternalBattery)
        .foregroundStyle(.secondary)
        .help(hasInternalBattery
              ? "When the Mac is on battery and drops to this percentage, \(vm.feature.displayName) disables itself so the Mac can sleep normally."
              : "This Mac has no internal battery.")
    }
}

// MARK: - Feature stats row

struct FeatureStatsRow: View {
    let vm: FeatureViewModel
    @State private var expanded = false

    var body: some View {
        let hasActive = vm.session != nil
        let hasLifetime = (vm.snapshot?.stats.sessionCount ?? 0) > 0

        if hasActive || hasLifetime {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
                InlineDisclosure(title: "\(vm.feature.displayName) stats", isExpanded: $expanded) {
                    HStack(spacing: 6) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.caption2)
                            .accessibilityHidden(true)
                        Text("Stats")
                            .font(.caption2.weight(.semibold))
                            .tracking(0.4)
                    }
                } content: {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(alignment: .leading, spacing: 10) {
                            if let snapshot = vm.snapshot, vm.session != nil {
                                sessionSection(snapshot: snapshot, now: context.date)
                            }
                            if let snapshot = vm.snapshot,
                               snapshot.stats.sessionCount > 0 || snapshot.session != nil {
                                lifetimeSection(snapshot: snapshot, now: context.date)
                            }
                        }
                        .padding(.top, 6)
                    }
                }
                .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func sessionSection(snapshot: StatusReport.FeatureSnapshot, now: Date) -> some View {
        let metrics = snapshot.currentSessionMetrics(now: now)
            ?? SessionMetrics(elapsedSeconds: 0, lidClosedSeconds: nil, lastLidCloseSeconds: nil)
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(text: "This session")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                statRow("On for", value: DurationFormat.compact(seconds: Int(metrics.elapsedSeconds)))
                if let lidClosed = metrics.lidClosedSeconds, Int(lidClosed) > 0 {
                    statRow("Lid closed", value: DurationFormat.compact(seconds: Int(lidClosed)))
                }
                if let last = metrics.lastLidCloseSeconds, Int(last) > 0 {
                    statRow("Last close", value: DurationFormat.compact(seconds: Int(last)))
                }
            }
        }
    }

    @ViewBuilder
    private func lifetimeSection(snapshot: StatusReport.FeatureSnapshot, now: Date) -> some View {
        let live = snapshot.liveLifetime(now: now)
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(text: "Lifetime")
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                statRow("Total enabled", value: DurationFormat.compact(seconds: live.totalEnabledSeconds))
                if snapshot.feature == .lidAwake && live.totalLidClosedSeconds > 0 {
                    statRow("Lid-closed", value: DurationFormat.compact(seconds: live.totalLidClosedSeconds))
                }
                if live.longestSessionSeconds > 0 {
                    statRow("Longest", value: DurationFormat.compact(seconds: live.longestSessionSeconds))
                }
                statRow("Sessions", value: "\(live.sessionCount)")
            }
        }
    }

    @ViewBuilder
    private func statRow(_ label: String, value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

private struct SectionHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
            .tracking(0.6)
    }
}

// MARK: - Inline disclosure

/// Compact disclosure row with full-row hit target, reduced-motion respect,
/// and semantic accessibility state.
struct InlineDisclosure<Label: View, Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var label: () -> Label
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    label()
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                content()
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

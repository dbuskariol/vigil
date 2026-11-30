import AppKit
import SwiftUI
import VigilCore
import VigilIdentifiers

/// The Window scene shown for both first-run onboarding and the
/// reopenable "Setup…" flow.
struct OnboardingWindow: View {
    let model: OnboardingModel
    let coordinator: AppCoordinator
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 0) {
            OnboardingHeader(step: model.currentStep)
            Divider()
            OnboardingContent(step: model.currentStep, coordinator: coordinator)
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            OnboardingFooter(model: model, coordinator: coordinator)
        }
        .frame(width: 560, height: 460)
        .fixedSize()
        .onAppear {
            // Status-bar accessory apps don't surface windows cleanly without
            // temporarily adopting `.regular` activation policy.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            Task { await coordinator.permissions.refresh(loginItemController: coordinator.loginItem) }
        }
        .onChange(of: model.shouldShowWindow) { _, show in
            if !show {
                dismissWindow(id: OnboardingWindowID)
            }
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
            model.didDismissWindow()
        }
    }
}

private struct OnboardingHeader: View {
    let step: OnboardingStep

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.headerTitle)
                    .font(.system(size: 16, weight: .semibold))
                Text(step.headerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("Vigil \(versionLabel)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var versionLabel: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return short == build ? short : "\(short) (\(build))"
    }
}

private struct OnboardingContent: View {
    let step: OnboardingStep
    let coordinator: AppCoordinator

    var body: some View {
        switch step {
        case .welcome:            ScreenWelcome()
        case .moveToApplications: ScreenMoveToApplications(coordinator: coordinator)
        case .approveAdmin:       ScreenApproveAdmin(coordinator: coordinator)
        case .allowAutoUpdates:   ScreenAllowAutoUpdates(coordinator: coordinator)
        case .notifications:      ScreenNotifications(coordinator: coordinator)
        case .openAtLogin:        ScreenOpenAtLogin(coordinator: coordinator)
        case .done:               ScreenDone()
        }
    }
}

private struct OnboardingFooter: View {
    let model: OnboardingModel
    let coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 8) {
            if model.currentStep.previous != nil && model.mode == .firstRun {
                Button("Back") { model.goBack() }
                    .keyboardShortcut(.cancelAction)
            }

            Spacer()

            let steps = Array(OnboardingStep.allCases.dropLast())
            let currentIndex = (OnboardingStep.allCases.firstIndex(of: model.currentStep) ?? 0) + 1
            HStack(spacing: 6) {
                ForEach(steps, id: \.self) { step in
                    Circle()
                        .fill(step == model.currentStep ? Color.accentColor : Color.secondary.opacity(0.25))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(currentIndex) of \(OnboardingStep.allCases.count)")

            Spacer()

            if model.mode == .firstRun {
                if model.currentStep.canSkip {
                    Button("Skip") {
                        coordinator.permissions.markSkipped(model.currentStep)
                        model.advance()
                    }
                }
                Button(model.currentStep == .done ? "Done" : "Next") {
                    if model.currentStep == .done {
                        model.complete()
                    } else {
                        model.advance()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdvance)
            } else {
                Button("Close") { model.didDismissWindow() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 18)
    }

    private var canAdvance: Bool {
        switch model.currentStep {
        case .moveToApplications:
            AppRelocator.isAlreadyInApplications
        default:
            true
        }
    }
}

private extension OnboardingStep {
    var headerTitle: String {
        switch self {
        case .welcome:            "Welcome"
        case .moveToApplications: "Run from /Applications"
        case .approveAdmin:       "Approve Admin Actions"
        case .allowAutoUpdates:   "Allow Auto-Updates"
        case .notifications:      "Notifications"
        case .openAtLogin:        "Open at Login"
        case .done:               "You're set"
        }
    }

    var headerSubtitle: String {
        switch self {
        case .welcome:            "Two awake modes, on demand."
        case .moveToApplications: "Move Vigil into /Applications so background agents can find it."
        case .approveAdmin:       "Lid-Awake needs a one-time admin approval."
        case .allowAutoUpdates:   "Let Vigil install its own updates without nagging."
        case .notifications:      "Get a heads-up when a timer finishes."
        case .openAtLogin:        "Have Vigil's menu-bar icon show up automatically at login."
        case .done:               "Setup complete — Vigil is ready in your menu bar."
        }
    }
}

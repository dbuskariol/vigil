import Foundation
import Observation
import VigilCore

/// The seven onboarding steps, in display order.
public enum OnboardingStep: String, CaseIterable, Hashable, Sendable {
    case welcome
    case moveToApplications
    case approveAdmin
    case allowAutoUpdates
    case notifications
    case openAtLogin
    case done

    public var canSkip: Bool {
        switch self {
        case .welcome, .moveToApplications, .done: false
        case .approveAdmin, .allowAutoUpdates, .notifications, .openAtLogin: true
        }
    }

    public var next: OnboardingStep? {
        let all = Self.allCases
        guard let i = all.firstIndex(of: self), i + 1 < all.count else { return nil }
        return all[i + 1]
    }

    public var previous: OnboardingStep? {
        let all = Self.allCases
        guard let i = all.firstIndex(of: self), i > 0 else { return nil }
        return all[i - 1]
    }
}

public let OnboardingWindowID = "vigil.onboarding"

/// Model driving the onboarding flow + the reopenable Setup window.
@MainActor
@Observable
public final class OnboardingModel {

    public enum Mode: Sendable { case firstRun, setup }

    private static let completedKey = "hasCompletedOnboarding"

    public var hasCompletedOnboarding: Bool {
        didSet { UserDefaults.standard.set(hasCompletedOnboarding, forKey: Self.completedKey) }
    }
    public var currentStep: OnboardingStep = .welcome
    public var mode: Mode = .firstRun
    public var shouldShowWindow = false

    public init() {
        let completed = UserDefaults.standard.bool(forKey: Self.completedKey)
        self.hasCompletedOnboarding = completed

        // If a move-and-relaunch wrote a resume marker, jump straight to
        // the recorded step.
        if let raw = try? String(contentsOf: Paths.onboardingResumeMarker, encoding: .utf8),
           let step = OnboardingStep(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            currentStep = step
            try? FileManager.default.removeItem(at: Paths.onboardingResumeMarker)
            mode = .firstRun
            shouldShowWindow = true
        } else if !completed {
            currentStep = .welcome
            mode = .firstRun
            shouldShowWindow = true
        }
    }

    public func requestOpen(mode: Mode, focusOn step: OnboardingStep = .welcome) {
        self.mode = mode
        self.currentStep = step
        self.shouldShowWindow = true
    }

    public func didDismissWindow() {
        shouldShowWindow = false
    }

    public func advance() {
        if let next = currentStep.next {
            currentStep = next
        }
    }

    public func goBack() {
        if let previous = currentStep.previous {
            currentStep = previous
        }
    }

    public func complete() {
        hasCompletedOnboarding = true
        shouldShowWindow = false
    }
}

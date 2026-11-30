import SwiftUI

@main
struct VigilMenuBarApp: App {
    @State private var coordinator = AppCoordinator()
    @State private var updateController = UpdateController()

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(coordinator: coordinator, updateController: updateController)
        } label: {
            MenuBarLabel(
                caffeinateActive: coordinator.caffeinate.isActive,
                lidAwakeActive: coordinator.lidAwake.isActive,
                hasPendingPermissions: coordinator.permissions.hasRequiredMissing
            )
            .background(
                // Invisible host inside the always-present MenuBarExtra label
                // so first-launch Setup auto-show works before the popover is opened.
                SetupWindowOpener(model: coordinator.onboarding)
            )
        }
        .menuBarExtraStyle(.window)

        Window("Vigil Setup", id: OnboardingWindowID) {
            OnboardingWindow(model: coordinator.onboarding, coordinator: coordinator)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

private struct SetupWindowOpener: View {
    let model: OnboardingModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if model.shouldShowWindow {
                    openWindow(id: OnboardingWindowID)
                }
            }
            .onChange(of: model.shouldShowWindow) { _, show in
                if show {
                    openWindow(id: OnboardingWindowID)
                }
            }
    }
}

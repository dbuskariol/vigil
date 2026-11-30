import AppKit
import SwiftUI

/// Status-bar icon: single switching SF Symbol tinted green when any feature is
/// active, with an orange dot when a required setup item needs attention.
struct MenuBarLabel: View {
    let caffeinateActive: Bool
    let lidAwakeActive: Bool
    let hasPendingPermissions: Bool

    var body: some View {
        Image(nsImage: renderedImage())
            .overlay(alignment: .topTrailing) {
                if hasPendingPermissions {
                    Circle()
                        .fill(.orange)
                        .frame(width: 6, height: 6)
                        .offset(x: 1, y: -1)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 22, height: 22)
            .accessibilityLabel(tooltip)
            .help(tooltip)
    }

    private var isActive: Bool {
        caffeinateActive || lidAwakeActive
    }

    private var symbolName: String {
        switch (caffeinateActive, lidAwakeActive) {
        case (false, false): "moon.zzz"
        case (true, false):  "eye.fill"
        case (false, true):  "laptopcomputer"
        case (true, true):   "bolt.fill"
        }
    }

    private var tooltip: String {
        let base: String = switch (caffeinateActive, lidAwakeActive) {
        case (false, false): "Vigil — idle"
        case (true, false):  "Vigil — Caffeinate: keep this Mac awake"
        case (false, true):  "Vigil — Lid-Awake: keep this Mac awake with the lid closed"
        case (true, true):   "Vigil — Never let this Mac sleep, even with the lid closed"
        }
        return hasPendingPermissions ? "\(base) (setup needs attention)" : base
    }

    private func renderedImage() -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return NSImage()
        }

        if !isActive {
            base.isTemplate = true
            return base
        }

        let size = base.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            NSColor.systemGreen.set()
            rect.fill()
            base.draw(
                in: rect,
                from: NSRect(origin: .zero, size: size),
                operation: .destinationIn,
                fraction: 1.0
            )
            return true
        }
        tinted.isTemplate = false
        return tinted
    }
}

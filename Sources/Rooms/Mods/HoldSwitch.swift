import AppKit
import Carbon.HIToolbox

/// ⌥↓ / ⌥↑, ⌘Tab-style: hold ⌥ and press ↓ or ↑ to open the palette on the row below or above
/// the one you're in; each further press moves the selection; letting go of ⌥ walks into it.
/// The keys are taken system-wide while Rooms runs. Off when the `holdSwitch` default is false.
@MainActor
enum HoldSwitch {
    private static var watch: Timer?

    static func install(_ palette: PaletteController) {
        guard UserDefaults.standard.object(forKey: "holdSwitch") as? Bool ?? true else { return }
        let center = HotkeyCenter.shared
        _ = center.add(Shortcut(id: "option-down", keyCode: UInt32(kVK_DownArrow), modifiers: UInt32(optionKey), label: "⌥↓"), id: 300)
        _ = center.add(Shortcut(id: "option-up", keyCode: UInt32(kVK_UpArrow), modifiers: UInt32(optionKey), label: "⌥↑"), id: 301)
        center.onModKey = { id in
            guard id == 300 || id == 301 else { return }
            step(palette, id == 300 ? 1 : -1)
        }
        // Once the palette is open its text field gets the keys, not the hot key: catch them there.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            guard event.modifierFlags.contains(.option), code == kVK_DownArrow || code == kVK_UpArrow else { return event }
            let handled = MainActor.assumeIsolated {
                guard palette.isVisible else { return false }
                step(palette, code == kVK_DownArrow ? 1 : -1)
                return true
            }
            return handled ? nil : event
        }
    }

    private static func step(_ palette: PaletteController, _ delta: Int) {
        if palette.isVisible { palette.move(delta) } else { palette.show(step: delta) }
        guard watch == nil else { return }
        // ponytail: polls the ⌥ key every 30 ms while switching; an event monitor if that ever shows up in energy use.
        watch = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { _ in
            MainActor.assumeIsolated {
                if !palette.isVisible { stop() }  // Esc or a click closed it
                else if !NSEvent.modifierFlags.contains(.option) { stop(); palette.choose() }
            }
        }
    }

    private static func stop() {
        watch?.invalidate()
        watch = nil
    }
}

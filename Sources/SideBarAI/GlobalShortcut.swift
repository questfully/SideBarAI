import Carbon.HIToolbox
import Observation

/// Runs an action when the shortcut chosen in Settings is pressed in any app.
@MainActor
final class GlobalShortcut {
    private let settings: AppSettings
    private let action: @MainActor () -> Void
    private var hotKey: HotKey?

    init(settings: AppSettings, action: @escaping @MainActor () -> Void) {
        self.settings = settings
        self.action = action
        register()
    }

    private func register() {
        let shortcut = withObservationTracking {
            settings.shortcut
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.register()
            }
        }
        hotKey = nil
        if let keys = shortcut.keys {
            hotKey = HotKey(keyCode: keys.code, modifiers: keys.modifiers, action: action)
        }
        settings.isShortcutTaken = shortcut != .off && hotKey == nil
    }
}

/// One registered hot key. Carbon needs no permission for these, unlike a keyboard monitor.
private final class HotKey {
    private let action: @MainActor () -> Void
    private var handler: EventHandlerRef?
    private var reference: EventHotKeyRef?

    /// nil when macOS refuses the combination.
    init?(keyCode: Int, modifiers: Int, action: @escaping @MainActor () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                let action = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().action
                // Carbon delivers application events on the main thread.
                MainActor.assumeIsolated { action() }
                return noErr
            },
            1,
            &pressed,
            Unmanaged.passUnretained(self).toOpaque(),
            &handler
        )
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: 0x5342_4149, id: 1)
        guard RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &reference
        ) == noErr else { return nil }
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private extension SidebarShortcut {
    var keys: (code: Int, modifiers: Int)? {
        switch self {
        case .off:
            nil
        case .controlOptionU:
            (kVK_ANSI_U, controlKey | optionKey)
        case .optionCommandU:
            (kVK_ANSI_U, optionKey | cmdKey)
        case .controlOptionSpace:
            (kVK_Space, controlKey | optionKey)
        }
    }
}

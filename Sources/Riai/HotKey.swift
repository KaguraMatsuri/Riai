import Carbon.HIToolbox
import Observation

/// The system reserves just this chord. No event tap or accessibility access is needed.
@MainActor @Observable
final class HotKey {
    private(set) var unavailable = false
    @ObservationIgnored private var registration: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var action: (() -> Void)?

    func setEnabled(_ enabled: Bool, action: @escaping () -> Void) {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
        registration = nil
        handler = nil
        self.action = nil
        unavailable = false
        guard enabled else { return }
        self.action = action
        let identifier = EventHotKeyID(signature: 0x41737472, id: 1)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let install = InstallEventHandler(target, { _, event, pointer in
            var key = EventHotKeyID()
            guard let pointer, let event,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
                  key.signature == 0x41737472, key.id == 1 else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(pointer).takeUnretainedValue().action?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        unavailable = install != noErr || RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(cmdKey | optionKey),
                                                             identifier, target, 0, &registration) != noErr
    }
}

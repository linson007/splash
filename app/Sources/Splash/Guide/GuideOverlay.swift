import AppKit
import Carbon
import Combine
import SwiftUI

/// The floating panel that hosts the Guide HUD. It can take key focus for its text field without
/// activating Splash or becoming the main window, so the app underneath stays frontmost.
final class GuidePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// A transparent, click-through panel that holds drawings over apps.
private final class GuideAnnotationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A global hotkey registered with Carbon, so Control-Space opens Guide from any app without
/// needing Input Monitoring or Accessibility access.
@MainActor
final class GlobalHotkey {
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var handlerRef: EventHandlerRef?
    private let action: () -> Void
    private static let signature: OSType = 0x47554944 // "GUID"

    init?(keyCode: UInt32 = UInt32(kVK_Space), modifiers: UInt32 = UInt32(controlKey),
          action: @escaping @MainActor () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in hotkey.fire() }
            return noErr
        }, 1, &eventType, pointer, &handlerRef)
        guard status == noErr else { return nil }
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: 1)
        let registered = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard registered == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            handlerRef = nil
            return nil
        }
    }

    private func fire() { action() }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

/// Owns Guide's windows: the HUD panel at the top center of the active display, the click-through
/// annotation layer on the captured display, and the global hotkey. It observes the session's
/// visibility and annotations to show, position and hide them.
/// What the HUD's height depends on. Reading it inside `withObservationTracking` observes every
/// session property the overlay draws, so the panel can be remeasured when any changes without
/// SwiftUI's preferred-content-size window animation, which recursed with our borderless panel.
private struct GuideLayoutSignature: Equatable {
    var phase: GuidePhase
    var question: String
    var partialTranscript: String
    var reply: GuideReply?
    var errorMessage: String?
    var permissions: GuidePermissionState
    var latency: GuideLatency?
    var modelName: String?
    var speaksReplies: Bool
    var annotations: [GuideAnnotation]
}

private extension GuideSession {
    var layoutSignature: GuideLayoutSignature {
        GuideLayoutSignature(phase: phase, question: question, partialTranscript: partialTranscript,
                             reply: reply, errorMessage: errorMessage, permissions: permissions,
                             latency: latency, modelName: modelName, speaksReplies: speaksReplies,
                             annotations: annotations)
    }
}

@MainActor
final class GuideOverlayController {
    static let hudWidth: CGFloat = 640

    private let session: GuideSession
    private let hudPanel: GuidePanel
    private let annotationPanel: GuideAnnotationPanel
    private let hosting: NSHostingController<GuideView>
    private var hotkey: GlobalHotkey?
    private var cancellables = Set<AnyCancellable>()
    private var placed = false
    private var lastLayout: GuideLayoutSignature?

    init(session: GuideSession) {
        self.session = session
        hosting = NSHostingController(rootView: GuideView(session: session))
        hosting.sizingOptions = []
        hudPanel = GuidePanel(contentRect: NSRect(x: 0, y: 0, width: Self.hudWidth, height: 170),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hudPanel.contentViewController = hosting
        hudPanel.isFloatingPanel = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.becomesKeyOnlyIfNeeded = false
        hudPanel.level = .statusBar + 3
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = false
        hudPanel.isMovableByWindowBackground = true
        hudPanel.isReleasedWhenClosed = false
        hudPanel.titleVisibility = .hidden
        hudPanel.titlebarAppearsTransparent = true

        annotationPanel = GuideAnnotationPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        annotationPanel.contentViewController = NSHostingController(rootView: GuideAnnotationOverlay(session: session))
        annotationPanel.isFloatingPanel = true
        annotationPanel.hidesOnDeactivate = false
        annotationPanel.level = .statusBar + 1
        annotationPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        annotationPanel.isOpaque = false
        annotationPanel.backgroundColor = .clear
        annotationPanel.hasShadow = false
        annotationPanel.ignoresMouseEvents = true
        annotationPanel.isReleasedWhenClosed = false

        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.session.refreshPermissions() }
            .store(in: &cancellables)

        hotkey = GlobalHotkey { [weak session] in session?.toggle() }
        observeVisibility()
        observeLayout()
        observeAnnotations()
    }

    /// Remeasures the HUD whenever content it draws changes, setting the panel's frame ourselves.
    /// Keeping `sizingOptions` empty avoids NSHostingView's automatic animated window sizing, which
    /// could recurse through AppKit's layout engine while the HUD resized on a phase change.
    private func observeLayout() {
        withObservationTracking {
            _ = session.layoutSignature
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.layoutChanged()
                self?.observeLayout()
            }
        }
    }

    private func layoutChanged() {
        let signature = session.layoutSignature
        guard signature != lastLayout else { return }
        lastLayout = signature
        guard session.isVisible else { return }
        let fitting = hosting.sizeThatFits(in: CGSize(width: Self.hudWidth, height: 0))
        let height = max(72, fitting.height.rounded(.up))
        if placed {
            let frame = hudPanel.frame
            if abs(frame.height - height) > 0.5 || abs(frame.width - Self.hudWidth) > 0.5 {
                hudPanel.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: Self.hudWidth, height: height), display: true)
            }
        } else {
            placeHUD(on: Self.activeScreen(), height: height)
        }
    }

    /// Shows or hides the windows when the session opens or closes.
    private func observeVisibility() {
        withObservationTracking {
            _ = session.isVisible
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.visibilityChanged()
                self?.observeVisibility()
            }
        }
    }

    /// Shows, moves or hides the annotation layer as drawings and their display change.
    private func observeAnnotations() {
        withObservationTracking {
            _ = session.annotations
            _ = session.annotationScreen
            _ = session.isVisible
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.annotationsChanged()
                self?.observeAnnotations()
            }
        }
    }

    private func visibilityChanged() {
        if session.isVisible {
            lastLayout = nil
            layoutChanged()
            if !placed { layoutChanged() }
            hudPanel.orderFrontRegardless()
            annotationsChanged()
        } else {
            placed = false
            hudPanel.orderOut(nil)
            annotationPanel.orderOut(nil)
        }
    }

    private func annotationsChanged() {
        guard session.isVisible, !session.annotations.isEmpty, let screen = session.annotationScreen,
              let nsScreen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen.displayID
              }) else {
            annotationPanel.orderOut(nil)
            return
        }
        if annotationPanel.frame != nsScreen.frame {
            annotationPanel.setFrame(nsScreen.frame, display: true)
        }
        annotationPanel.orderFrontRegardless()
        // Keep the HUD above the drawings when they appear after it.
        hudPanel.orderFrontRegardless()
    }

    private static func activeScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first!
    }

    private func placeHUD(on screen: NSScreen, height: CGFloat) {
        let frame = NSRect(x: (screen.frame.midX - Self.hudWidth / 2).rounded(),
                           y: (screen.visibleFrame.maxY - height - 12).rounded(),
                           width: Self.hudWidth, height: height)
        hudPanel.setFrame(frame, display: true)
        placed = true
    }

    /// Removes the hotkey and windows, as the app terminates.
    func close() {
        hudPanel.orderOut(nil)
        annotationPanel.orderOut(nil)
        hotkey = nil
        cancellables.removeAll()
    }
}

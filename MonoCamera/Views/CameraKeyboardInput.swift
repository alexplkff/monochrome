import Combine
import GameController
import SwiftUI
import UIKit

enum MicroKeyboardLayout: String, CaseIterable {
    case factory, custom

    var title: String {
        switch self {
        case .factory: "Штатная раскладка"
        case .custom: "A, стрелки, L и R"
        }
    }

    private static let factoryBindings: [GCKeyCode: CameraButton] = [
        .keyG: .shutter, .keyC: .exposureUp, .keyD: .exposureDown, .keyE: .zoomOut,
        .keyF: .zoomIn, .keyK: .slitSlower, .keyM: .slitFaster
    ]

    private static let customBindings: [GCKeyCode: CameraButton] = [
        .keyA: .shutter, .upArrow: .exposureUp, .downArrow: .exposureDown, .leftArrow: .zoomOut,
        .rightArrow: .zoomIn, .keyL: .slitSlower, .keyR: .slitFaster
    ]

    func button(for usage: UIKeyboardHIDUsage) -> CameraButton? {
        bindings[GCKeyCode(rawValue: Int(usage.rawValue))]
    }

    var bindings: [GCKeyCode: CameraButton] {
        switch self {
        case .factory: Self.factoryBindings
        case .custom: Self.customBindings
        }
    }
}

struct CameraKeyboardInput: UIViewRepresentable {
    let isEnabled: Bool
    let cameraReady: Bool
    let layout: MicroKeyboardLayout
    @Binding var isConnected: Bool
    let perform: (CameraButton) -> Bool

    func makeUIView(context: Context) -> InputView {
        let view = InputView()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: InputView, context: Context) {
        let connection = $isConnected
        view.reportConnection = { connected in
            if connection.wrappedValue != connected { connection.wrappedValue = connected }
        }
        view.layout = layout
        view.isEnabled = isEnabled
        view.perform = perform
        view.cameraReady = cameraReady
    }

    final class InputView: UIView {
        var cameraReady = false {
            didSet {
                guard cameraReady != oldValue else { return }
                if cameraReady { armKeyboard() } else { retryFocus?.cancel() }
            }
        }

        // iOS can report first-responder status before either input path gets events.
        // Reclaim it once after launch, unless a real press already confirmed delivery.
        private var retryFocus: Task<Void, Never>?

        private func armKeyboard() {
            retryFocus?.cancel()
            guard isEnabled, cameraReady, keyboardInput != nil else { return }
            retryFocus = Task { @MainActor [weak self] in
                await Task.yield()
                guard !Task.isCancelled else { return }
                self?.refreshFocus()
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                self?.refreshFocus()
            }
        }

        private func refreshFocus() {
            guard cameraReady, cameraIsActive, keyboardInput != nil else { return }
            if isFirstResponder { resignFirstResponder() }
            updateKeyboard()
        }

        var isEnabled = false {
            didSet {
                guard isEnabled != oldValue else { return }
                if isEnabled {
                    updateKeyboard()
                    armKeyboard()
                } else {
                    retryFocus?.cancel()
                    buttons.reset()
                    if isFirstResponder { resignFirstResponder() }
                }
            }
        }
        var layout = MicroKeyboardLayout.factory {
            didSet {
                if layout != oldValue { resetButtonState() }
            }
        }
        var perform: ((CameraButton) -> Bool)?
        var reportConnection: ((Bool) -> Void)?

        private let buttons = CameraButtonInput()
        private var keyboardInput: GCKeyboardInput?
        private var keyboardChanges: AnyCancellable?

        private var cameraIsActive: Bool {
            isEnabled && window?.isKeyWindow == true && window?.windowScene?.activationState == .foregroundActive
        }

        // The first HID event can arrive before GCKeyboard publishes the coalesced device.
        override var canBecomeFirstResponder: Bool { cameraIsActive }

        @discardableResult
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { resetButtonState() }
            return resigned
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            keyboardChanges = nil
            if window != nil {
                let center = NotificationCenter.default
                keyboardChanges = Publishers.Merge4(center.publisher(for: .GCKeyboardDidConnect),
                                                   center.publisher(for: .GCKeyboardDidDisconnect),
                                                   center.publisher(for: UIScene.didActivateNotification),
                                                   center.publisher(for: UIWindow.didBecomeKeyNotification))
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in self?.updateKeyboard() }
            }
            updateKeyboard()
        }

        private func updateKeyboard() {
            // The view can move into its window during a SwiftUI update.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.reportConnection?(self.keyboardInput != nil)
                if self.canBecomeFirstResponder && !self.isFirstResponder {
                    self.becomeFirstResponder()
                } else if !self.canBecomeFirstResponder && self.isFirstResponder {
                    self.resignFirstResponder()
                }
            }

            let keyboard = window == nil ? nil : GCKeyboard.coalesced
            let input = keyboard?.keyboardInput
            if input !== keyboardInput {
                keyboardInput?.keyChangedHandler = nil
                keyboardInput = input
                armKeyboard()
            }
            resetButtonState()

            keyboard?.handlerQueue = .main
            input?.keyChangedHandler = { [weak self] profile, _, keyCode, isPressed in
                // UIKit owns presses while focused. Never fire the same press through both APIs.
                guard let self, !self.isFirstResponder, self.cameraIsActive, self.keyboardInput === profile,
                      let button = self.layout.bindings[keyCode] else { return }
                self.retryFocus?.cancel()
                self.buttons.update(button, isPressed: isPressed) { [weak self] in self?.performIfActive($0) ?? false }
            }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let remaining = route(presses, pressed: true)
            if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let remaining = route(presses, pressed: false)
            if !remaining.isEmpty { super.pressesEnded(remaining, with: event) }
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let remaining = route(presses, pressed: false)
            if !remaining.isEmpty { super.pressesCancelled(remaining, with: event) }
        }

        private func route(_ presses: Set<UIPress>, pressed: Bool) -> Set<UIPress> {
            guard isFirstResponder, cameraIsActive else { return presses }
            var remaining = presses
            for press in presses {
                guard let key = press.key, let button = layout.button(for: key.keyCode) else { continue }
                remaining.remove(press)
                retryFocus?.cancel()
                buttons.update(button, isPressed: pressed) { [weak self] in self?.performIfActive($0) ?? false }
            }
            return remaining
        }

        private func resetButtonState() {
            let held = layout.bindings.compactMap { key, button in
                keyboardInput?.button(forKeyCode: key)?.isPressed == true ? button : nil
            }
            buttons.reset(holding: Set(held))
        }

        private func performIfActive(_ button: CameraButton) -> Bool {
            guard cameraIsActive else { return false }
            if !isFirstResponder {
                guard let keyboardInput, GCKeyboard.coalesced?.keyboardInput === keyboardInput else { return false }
            }
            return perform?(button) ?? false
        }
    }
}

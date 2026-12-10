import Combine
import GameController
import SwiftUI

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

    var bindings: [GCKeyCode: CameraButton] {
        switch self {
        case .factory: Self.factoryBindings
        case .custom: Self.customBindings
        }
    }
}

struct CameraKeyboardInput: UIViewRepresentable {
    let isEnabled: Bool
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
    }

    final class InputView: UIView {
        var isEnabled = false {
            didSet {
                guard isEnabled != oldValue else { return }
                if isEnabled {
                    resetButtonState()
                } else {
                    buttons.stopRepeating()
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

        override func didMoveToWindow() {
            super.didMoveToWindow()
            keyboardChanges = nil
            if window != nil {
                let center = NotificationCenter.default
                keyboardChanges = Publishers.Merge3(center.publisher(for: .GCKeyboardDidConnect),
                                                   center.publisher(for: .GCKeyboardDidDisconnect),
                                                   center.publisher(for: UIScene.didActivateNotification))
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
            }

            let keyboard = window == nil ? nil : GCKeyboard.coalesced
            let input = keyboard?.keyboardInput
            guard input !== keyboardInput else { return }
            keyboardInput?.keyChangedHandler = nil
            keyboardInput = input
            resetButtonState()

            keyboard?.handlerQueue = .main
            input?.keyChangedHandler = { [weak self] profile, _, keyCode, isPressed in
                guard let self, self.keyboardInput === profile,
                      let button = self.layout.bindings[keyCode] else { return }
                self.buttons.update(button, isPressed: isPressed) { [weak self] in self?.performIfActive($0) ?? false }
            }
        }

        private func resetButtonState() {
            let held = layout.bindings.compactMap { key, button in
                keyboardInput?.button(forKeyCode: key)?.isPressed == true ? button : nil
            }
            buttons.reset(holding: Set(held))
        }

        private func performIfActive(_ button: CameraButton) -> Bool {
            guard isEnabled, window?.isKeyWindow == true, window?.windowScene?.activationState == .foregroundActive,
                  let keyboardInput, GCKeyboard.coalesced?.keyboardInput === keyboardInput else { return false }
            return perform?(button) ?? false
        }
    }
}

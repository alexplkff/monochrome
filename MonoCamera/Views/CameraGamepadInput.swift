import Combine
import GameController
import SwiftUI

extension View {
    // Route input at the screen root so the initial focus does not depend on dismissing a sheet.
    @ViewBuilder
    func cameraGamepadEvents() -> some View {
        if #available(iOS 18.0, *) {
            handlesGameControllerEvents(matching: .gamepad)
        } else {
            self
        }
    }
}

struct CameraGamepadInput: UIViewRepresentable {
    let isEnabled: Bool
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
        view.perform = perform
        view.isEnabled = isEnabled
    }

    final class InputView: UIView {
        var isEnabled = false {
            didSet {
                guard isEnabled != oldValue else { return }
                for gamepad in gamepads.values {
                    if isEnabled {
                        gamepad.resetButtonState()
                    } else {
                        gamepad.stopRepeating()
                    }
                }
            }
        }
        var perform: ((CameraButton) -> Bool)?
        var reportConnection: ((Bool) -> Void)?

        private var gamepads: [ObjectIdentifier: CameraGamepad] = [:]
        private var controllerChanges: AnyCancellable?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            controllerChanges = nil
            if window != nil {
                let center = NotificationCenter.default
                controllerChanges = Publishers.Merge3(center.publisher(for: .GCControllerDidConnect),
                                                      center.publisher(for: .GCControllerDidDisconnect),
                                                      center.publisher(for: UIScene.didActivateNotification))
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in self?.updateGamepads() }
            }
            updateGamepads()
        }

        private func updateGamepads() {
            let controllers = window == nil ? [] : GCController.controllers()
            let attached = Set(controllers.map(ObjectIdentifier.init))
            for id in gamepads.keys where !attached.contains(id) {
                gamepads.removeValue(forKey: id)?.disconnect()
            }

            for controller in controllers {
                let id = ObjectIdentifier(controller)
                guard gamepads[id] == nil, let profile = controller.extendedGamepad else { continue }
                controller.handlerQueue = .main
                let gamepad = CameraGamepad(profile)
                gamepads[id] = gamepad
                gamepad.observe { [weak self, weak controller, weak gamepad] command in
                    guard let self, let gamepad, self.gamepads[id] === gamepad,
                          self.isEnabled, self.window?.isKeyWindow == true,
                          self.window?.windowScene?.activationState == .foregroundActive,
                          let controller, GCController.controllers().contains(where: { $0 === controller }) else {
                        return false
                    }
                    return self.perform?(command) ?? false
                }
            }

            // The view can move into its window during a SwiftUI update.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.reportConnection?(!self.gamepads.isEmpty)
            }
        }
    }
}

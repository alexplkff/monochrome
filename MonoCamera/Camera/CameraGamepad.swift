import GameController

struct CameraInputConnections {
    var keyboard = false
    var gamepad = false

    var hasExternalInput: Bool { keyboard || gamepad }

    // The system may know about a device before SwiftUI receives its connection update.
    @MainActor
    func allowsPhoneShutter(keyboardPresent: Bool = GCKeyboard.coalesced != nil,
                            controllers: [GCController] = GCController.controllers()) -> Bool {
        !hasExternalInput && !keyboardPresent && !controllers.contains { $0.extendedGamepad != nil }
    }
}

@MainActor
final class CameraGamepad {
    private struct Thumbstick {
        let input: GCControllerDirectionPad
        let horizontal: (negative: CameraButton, positive: CameraButton)
        var vertical: (negative: CameraButton, positive: CameraButton)?
        private(set) var command: CameraButton?

        mutating func update(x: Float, y: Float) {
            let horizontalCommand = x < 0 ? horizontal.negative : horizontal.positive
            let verticalCommand = y < 0 ? vertical?.negative : vertical?.positive

            // Keep the current direction until it crosses the release threshold.
            if let command {
                if command == horizontalCommand, abs(x) >= 0.35 { return }
                if command == verticalCommand, abs(y) >= 0.35 { return }
            }

            if let verticalCommand, abs(y) > abs(x) {
                command = abs(y) >= 0.55 ? verticalCommand : nil
            } else {
                command = abs(x) >= 0.55 ? horizontalCommand : nil
            }
        }

        mutating func refresh() {
            update(x: input.xAxis.value, y: input.yAxis.value)
        }
    }

    private let controls: [CameraButton: GCControllerButtonInput]
    private let buttons = CameraButtonInput()
    private var leftStick: Thumbstick
    private var rightStick: Thumbstick
    private var pressedControls: Set<CameraButton> = []
    private var perform: ((CameraButton) -> Bool)?

    private var activeCommands: Set<CameraButton> {
        pressedControls.union([leftStick.command, rightStick.command].compactMap { $0 })
    }

    init(_ gamepad: GCExtendedGamepad) {
        controls = [
            // Game Controller names this position B. Lite 2 has A printed on the right face button.
            .shutter: gamepad.buttonB,
            .exposureUp: gamepad.dpad.up,
            .exposureDown: gamepad.dpad.down,
            .zoomOut: gamepad.dpad.left,
            .zoomIn: gamepad.dpad.right,
            .slitSlower: gamepad.leftShoulder,
            .slitFaster: gamepad.rightShoulder
        ]
        leftStick = Thumbstick(input: gamepad.leftThumbstick, horizontal: (.zoomOut, .zoomIn),
                               vertical: (.exposureDown, .exposureUp))
        rightStick = Thumbstick(input: gamepad.rightThumbstick, horizontal: (.slitSlower, .slitFaster))
    }

    func observe(perform: @escaping (CameraButton) -> Bool) {
        self.perform = perform
        resetButtonState()
        for (command, control) in controls {
            control.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                self.updateActiveCommands {
                    if pressed {
                        self.pressedControls.insert(command)
                    } else {
                        self.pressedControls.remove(command)
                    }
                }
            }
        }
        // The two axes can report separately. Read the current position to choose one direction.
        leftStick.input.valueChangedHandler = { [weak self] _, _, _ in
            guard let self else { return }
            self.updateActiveCommands { self.leftStick.refresh() }
        }
        rightStick.input.valueChangedHandler = { [weak self] _, _, _ in
            guard let self else { return }
            self.updateActiveCommands { self.rightStick.refresh() }
        }
    }

    private func updateActiveCommands(_ update: () -> Void) {
        guard let perform else { return }
        let previous = activeCommands
        update()
        let next = activeCommands
        // Releasing a stick doesn't stop an action still held by a button, and vice versa.
        for command in previous.subtracting(next) { buttons.update(command, isPressed: false, perform: perform) }
        for command in next.subtracting(previous) { buttons.update(command, isPressed: true, perform: perform) }
    }

    func resetButtonState() {
        pressedControls = Set(controls.compactMap { command, control in control.isPressed ? command : nil })
        leftStick.refresh()
        rightStick.refresh()
        buttons.reset(holding: activeCommands)
    }

    func stopRepeating() {
        buttons.stopRepeating()
    }

    func disconnect() {
        perform = nil
        for control in controls.values { control.pressedChangedHandler = nil }
        leftStick.input.valueChangedHandler = nil
        rightStick.input.valueChangedHandler = nil
        buttons.reset()
    }
}

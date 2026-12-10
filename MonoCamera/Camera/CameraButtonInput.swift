enum CameraButton: Hashable {
    case shutter, exposureUp, exposureDown, zoomIn, zoomOut, slitFaster, slitSlower

    var repeatsWhileHeld: Bool {
        switch self {
        case .exposureUp, .exposureDown, .slitFaster, .slitSlower: true
        case .shutter, .zoomIn, .zoomOut: false
        }
    }
}

@MainActor
final class CameraButtonInput {
    private var pressed: Set<CameraButton> = []
    private var repeatTasks: [CameraButton: Task<Void, Never>] = [:]

    func update(_ button: CameraButton, isPressed: Bool, perform: @escaping (CameraButton) -> Bool) {
        guard isPressed else {
            pressed.remove(button)
            repeatTasks.removeValue(forKey: button)?.cancel()
            return
        }
        guard pressed.insert(button).inserted, perform(button), button.repeatsWhileHeld else { return }

        repeatTasks[button] = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            while !Task.isCancelled, perform(button) {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    func stopRepeating() {
        repeatTasks.values.forEach { $0.cancel() }
        repeatTasks.removeAll()
    }

    func reset(holding buttons: Set<CameraButton> = []) {
        stopRepeating()
        pressed = buttons
    }
}

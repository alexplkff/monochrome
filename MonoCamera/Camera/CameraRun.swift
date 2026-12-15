import Foundation

// A permission prompt, a session start and later interruption events all belong to one run.
struct CameraRun {
    private(set) var id: UUID?
    private var starting = false

    mutating func begin() -> UUID? {
        guard !starting else { return nil }
        let next = UUID()
        id = next
        starting = true
        return next
    }

    mutating func finishStart(_ request: UUID) -> Bool {
        guard id == request, starting else { return false }
        starting = false
        return true
    }

    mutating func stop() {
        id = nil
        starting = false
    }
}

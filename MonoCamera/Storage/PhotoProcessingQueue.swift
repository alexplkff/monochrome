import Foundation

struct PhotoProcessingJob: Sendable {
    let original: Data
    let rawDNG: Data?
    let parameters: FilterParameters
    let grainSeed: UInt32
    let exposure: ExposureJob?

    init(original: Data, parameters: FilterParameters, rawDNG: Data? = nil,
         grainSeed: UInt32 = UInt32.random(in: 0...0x00FF_FFFF),
         exposure: ExposureJob? = nil) {
        self.original = original
        self.rawDNG = rawDNG
        self.parameters = parameters
        self.grainSeed = grainSeed
        self.exposure = exposure
    }
    var bufferedBytes: Int { original.count + (rawDNG?.count ?? 0) + (exposure?.bufferedBytes ?? 0) }
}

enum PhotoProcessingOutcome: Sendable {
    case saved
    case failed(CameraError)
}

// Only encoded photo data waits in this queue. One worker decodes, renders and saves
// one photo at a time, so a burst never creates several full-size bitmap pipelines.
@MainActor
final class PhotoProcessingQueue {
    struct State {
        let isCapturing: Bool
        let pendingCount: Int
        let bufferedBytes: Int
        let hasCapacity: Bool
        var canCapture: Bool { !isCapturing && hasCapacity }
    }

    private let maxPendingPhotos: Int
    private let byteAdmissionLimit: Int
    private let processor: @Sendable (PhotoProcessingJob) async -> PhotoProcessingOutcome
    private var captureReservation: UUID?
    private var entries: [PhotoProcessingJob] = []
    private var workerRunning = false
    private var memoryPressure = false
    var onStateChange: ((State) -> Void)?
    var onFailure: ((CameraError) -> Void)?
    var onCompletion: ((PhotoProcessingJob, PhotoProcessingOutcome) -> Void)?

    init(maxPendingPhotos: Int = 3, byteAdmissionLimit: Int = 64 * 1024 * 1024,
         processor: @escaping @Sendable (PhotoProcessingJob) async -> PhotoProcessingOutcome) {
        precondition(maxPendingPhotos > 0 && byteAdmissionLimit > 0)
        self.maxPendingPhotos = maxPendingPhotos
        self.byteAdmissionLimit = byteAdmissionLimit
        self.processor = processor
    }

    var state: State {
        let count = entries.count + (captureReservation == nil ? 0 : 1)
        let bytes = entries.reduce(0) { $0 + $1.bufferedBytes }
        return State(isCapturing: captureReservation != nil, pendingCount: count,
                     bufferedBytes: bytes,
                     hasCapacity: !memoryPressure && count < maxPendingPhotos && bytes < byteAdmissionLimit)
    }

    // Reserve before asking AVFoundation for a photo, never discard a photo after capture.
    func beginCapture() -> UUID? {
        guard state.canCapture else { return nil }
        let id = UUID()
        captureReservation = id
        publishState()
        return id
    }

    func cancelCapture(_ id: UUID) {
        guard captureReservation == id else { return }
        captureReservation = nil
        clearPressureIfDrained()
        publishState()
    }

    func finishCapture(_ id: UUID, original: Data, parameters: FilterParameters, rawDNG: Data? = nil) {
        finishCapture(id, job: PhotoProcessingJob(original: original, parameters: parameters, rawDNG: rawDNG))
    }

    func finishCapture(_ id: UUID, job: PhotoProcessingJob) {
        guard captureReservation == id else { return }
        entries.append(job)
        captureReservation = nil
        publishState()
        startNextIfNeeded()
    }

    func handleMemoryWarning() {
        // Finish accepted work, but admit no new captures until the queue drains.
        memoryPressure = !entries.isEmpty || captureReservation != nil
        publishState()
    }

    private func startNextIfNeeded() {
        guard !workerRunning, let entry = entries.first else { return }
        workerRunning = true
        let processor = processor
        let worker = Task.detached(priority: .userInitiated) {
            await processor(entry)
        }
        Task { [self] in
            let outcome = await worker.value
            entries.removeFirst()
            workerRunning = false
            clearPressureIfDrained()
            publishState()
            if case .failed(let error) = outcome, entry.exposure == nil { onFailure?(error) }
            onCompletion?(entry, outcome)
            startNextIfNeeded()
        }
    }

    private func clearPressureIfDrained() {
        if entries.isEmpty && captureReservation == nil { memoryPressure = false }
    }

    private func publishState() { onStateChange?(state) }
}

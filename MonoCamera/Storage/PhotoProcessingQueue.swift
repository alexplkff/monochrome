import Foundation

struct PhotoProcessingJob: Sendable {
    let original: Data
    let rawDNG: Data?
    let parameters: FilterParameters
    let grainSeed: UInt32
    let exposure: ExposureJob?
    let scan: SlitScanJob?

    init(original: Data, parameters: FilterParameters, rawDNG: Data? = nil,
         grainSeed: UInt32 = UInt32.random(in: 0...0x00FF_FFFF),
         exposure: ExposureJob? = nil) {
        self.original = original
        self.rawDNG = rawDNG
        self.parameters = parameters
        self.grainSeed = grainSeed
        self.exposure = exposure
        self.scan = nil
    }

    // The pixel buffer is mapped from the pass's own durable file.
    init(scan: SlitScanJob) {
        self.original = Data()
        self.rawDNG = nil
        self.parameters = scan.draft.parameters
        self.grainSeed = scan.draft.grainSeed
        self.exposure = nil
        self.scan = scan
    }

    var bufferedBytes: Int { original.count + (rawDNG?.count ?? 0) + (exposure?.bufferedBytes ?? 0) }
}

enum PhotoProcessingOutcome: Sendable {
    case saved
    case failed(CameraError)
}

// Reservations stay in shutter order even when AVFoundation finishes callbacks out of order.
// One worker renders and saves at a time, including file-backed scans.
@MainActor
final class PhotoProcessingQueue {
    struct State {
        let isCapturing: Bool
        let shutterReserved: Bool
        let pendingCount: Int
        let savingCount: Int
        let bufferedBytes: Int
        let hasCapacity: Bool
        var canCapture: Bool { !shutterReserved && hasCapacity }
    }

    private let maxPendingPhotos: Int
    private let byteAdmissionLimit: Int
    private let processor: @Sendable (PhotoProcessingJob) async -> PhotoProcessingOutcome
    private struct Entry {
        let id = UUID()
        var job: PhotoProcessingJob?
    }

    private var shutterReservation: UUID?
    private var entries: [Entry] = []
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
        let jobs = entries.compactMap(\.job)
        let bytes = jobs.reduce(0) { $0 + $1.bufferedBytes }
        return State(isCapturing: jobs.count < entries.count, shutterReserved: shutterReservation != nil,
                     pendingCount: entries.count, savingCount: jobs.count, bufferedBytes: bytes,
                     hasCapacity: !memoryPressure && entries.count < maxPendingPhotos && bytes < byteAdmissionLimit)
    }

    // Reserve before asking AVFoundation for a photo, never discard a photo after capture.
    func beginCapture() -> UUID? {
        guard state.canCapture else { return nil }
        let entry = Entry()
        entries.append(entry)
        shutterReservation = entry.id
        publishState()
        return entry.id
    }

    // The exposure is over. Keep its slot until the terminal callback delivers data or an error.
    func releaseShutter(_ id: UUID) {
        guard shutterReservation == id else { return }
        shutterReservation = nil
        publishState()
    }

    func cancelCapture(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.job == nil }) else { return }
        entries.remove(at: index)
        if shutterReservation == id { shutterReservation = nil }
        clearPressureIfDrained()
        publishState()
        startNextIfNeeded()
    }

    func finishCapture(_ id: UUID, original: Data, parameters: FilterParameters, rawDNG: Data? = nil) {
        finishCapture(id, job: PhotoProcessingJob(original: original, parameters: parameters, rawDNG: rawDNG))
    }

    func finishCapture(_ id: UUID, job: PhotoProcessingJob) {
        guard let index = entries.firstIndex(where: { $0.id == id && $0.job == nil }) else { return }
        entries[index].job = job
        if shutterReservation == id { shutterReservation = nil }
        publishState()
        startNextIfNeeded()
    }

    func handleMemoryWarning() {
        // Finish accepted work, but admit no new captures until the queue drains.
        memoryPressure = !entries.isEmpty
        publishState()
    }

    private func startNextIfNeeded() {
        guard !workerRunning, let entry = entries.first?.job else { return }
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
            if case .failed(let error) = outcome, entry.exposure == nil, entry.scan == nil { onFailure?(error) }
            onCompletion?(entry, outcome)
            startNextIfNeeded()
        }
    }

    private func clearPressureIfDrained() {
        if entries.isEmpty { memoryPressure = false }
    }

    private func publishState() { onStateChange?(state) }
}

import CoreGraphics
import Foundation
import UniformTypeIdentifiers

struct SlitScanDraft: Codable, Sendable {
    let id: UUID
    let image: SlitScanImage
    let parameters: FilterParameters
    let grainSeed: UInt32
    let wasInterrupted: Bool

    func preview(using engine: FilterEngine) -> CGImage? {
        let source = image.image(maxDimension: 420)
        let toned = engine.previewTone(to: source, parameters: parameters)
        return engine.context.createCGImage(toned, from: source.extent)
    }
}

actor SlitScanStore {
    enum SaveState: String, Codable, Sendable {
        case pending, saving, failed, saved
    }

    private struct Receipt: Codable {
        let id: UUID
        let state: SaveState
    }

    private let directory: URL
    private var draftURL: URL { directory.appendingPathComponent("draft.plist") }
    private var receiptURL: URL { directory.appendingPathComponent("receipt.plist") }

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                              in: .userDomainMask)[0]
            .appendingPathComponent("SlitScan", isDirectory: true)
    }

    func load() throws -> (SlitScanDraft, SaveState)? {
        guard FileManager.default.fileExists(atPath: draftURL.path) else { return nil }
        let decoder = PropertyListDecoder()
        let draft = try decoder.decode(SlitScanDraft.self, from: Data(contentsOf: draftURL))
        guard draft.image.height > 0, draft.image.height <= 8192,
              !draft.image.columns.isEmpty,
              draft.image.columns.count.isMultiple(of: draft.image.height * 4) else {
            throw CameraError.invalidPhoto
        }
        let receipt = (try? Data(contentsOf: receiptURL)).flatMap { try? decoder.decode(Receipt.self, from: $0) }
        let state = receipt?.id == draft.id ? receipt?.state ?? .pending : .pending
        if state == .saved {
            try? discard()
            return nil
        }
        return (draft, state)
    }

    func persist(_ draft: SlitScanDraft) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try PropertyListEncoder().encode(draft).write(to: draftURL, options: .atomic)
    }

    func save(_ draft: SlitScanDraft, using engine: FilterEngine) async throws {
        guard await PhotoLibraryService.requestAddPermission() else {
            try setState(.failed, for: draft.id)
            throw CameraError.libraryPermissionDenied
        }
        let jpeg: Data
        do {
            jpeg = try autoreleasepool {
                try engine.jpeg(from: draft.image.image(), parameters: draft.parameters, grainSeed: draft.grainSeed)
            }
        } catch {
            try setState(.failed, for: draft.id)
            throw error
        }
        // A relaunch during an unfinished PhotoKit transaction must never replay it automatically.
        try setState(.saving, for: draft.id)
        guard await PhotoLibraryService.save(jpeg, type: .jpeg) else {
            try setState(.failed, for: draft.id)
            throw CameraError.saveFailed
        }
        do {
            try setState(.saved, for: draft.id)
            try? discard()
        } catch {
            // A full disk can prevent updating the receipt while still allowing file removal.
            try discard()
        }
    }

    func discard() throws {
        if FileManager.default.fileExists(atPath: draftURL.path) {
            try FileManager.default.removeItem(at: draftURL)
        }
        try? FileManager.default.removeItem(at: receiptURL)
    }

    private func setState(_ state: SaveState, for id: UUID) throws {
        try PropertyListEncoder().encode(Receipt(id: id, state: state)).write(to: receiptURL, options: .atomic)
    }
}

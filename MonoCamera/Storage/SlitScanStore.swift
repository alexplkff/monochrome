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

struct SlitScanJob: Sendable {
    let draft: SlitScanDraft
    let store: SlitScanStore
}

actor SlitScanStore {
    enum SaveState: String, Codable, Sendable {
        case pending, saving, failed, saved
    }

    private struct Receipt: Codable {
        let id: UUID
        let state: SaveState
    }

    private struct Manifest: Codable {
        let id: UUID
        let height: Int
        let byteCount: Int
        let colorProfile: Data?
        let orientation: RollingShutterOrientation?
        let layout: SlitScanLayout?
        let parameters: FilterParameters
        let grainSeed: UInt32
        let wasInterrupted: Bool
    }

    private let directory: URL
    private let isPassDirectory: Bool
    private func pixelsURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".bgra")
    }

    private var draftURL: URL { directory.appendingPathComponent("draft.plist") }
    private var receiptURL: URL { directory.appendingPathComponent("receipt.plist") }

    private init(passDirectory: URL) {
        directory = passDirectory
        isPassDirectory = true
    }

    init(directory: URL? = nil) {
        isPassDirectory = false
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                              in: .userDomainMask)[0]
            .appendingPathComponent("SlitScan", isDirectory: true)
    }

    // Each pass owns its pixels, manifest and PhotoKit receipt. The root remains
    // readable for installations that still have a single, pre-queue draft.
    nonisolated func store(for id: UUID) -> SlitScanStore {
        SlitScanStore(passDirectory: directory.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    func recoveryStores() throws -> [SlitScanStore] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: directory,
                                                               includingPropertiesForKeys: [.creationDateKey])
        let folders = files.filter { UUID(uuidString: $0.lastPathComponent) != nil }
            .sorted { lhs, rhs in
                let a = try? lhs.resourceValues(forKeys: [.creationDateKey]).creationDate
                let b = try? rhs.resourceValues(forKeys: [.creationDateKey]).creationDate
                return (a ?? .distantPast) < (b ?? .distantPast)
            }
        return [self] + folders.map { SlitScanStore(passDirectory: $0) }
    }

    func load() throws -> (SlitScanDraft, SaveState)? {
        guard FileManager.default.fileExists(atPath: draftURL.path) else {
            removeUnusedPixels(keeping: nil)
            return nil
        }
        let decoder = PropertyListDecoder()
        let data = try Data(contentsOf: draftURL, options: .mappedIfSafe)
        let draft: SlitScanDraft
        if let manifest = try? decoder.decode(Manifest.self, from: data) {
            let pixels = try Data(contentsOf: pixelsURL(manifest.id), options: .alwaysMapped)
            guard pixels.count == manifest.byteCount else { throw CameraError.invalidPhoto }
            let image = SlitScanImage(height: manifest.height, columns: pixels, colorProfile: manifest.colorProfile,
                                      rollingOrientation: manifest.orientation, layout: manifest.layout)
            draft = SlitScanDraft(id: manifest.id, image: image, parameters: manifest.parameters,
                                  grainSeed: manifest.grainSeed, wasInterrupted: manifest.wasInterrupted)
        } else {
            // Earlier releases embedded all the pixels in the property list.
            draft = try decoder.decode(SlitScanDraft.self, from: data)
        }
        guard draft.image.height > 0, draft.image.height <= 8192,
              !draft.image.columns.isEmpty,
              draft.image.columns.count.isMultiple(of: draft.image.height * 4) else {
            throw CameraError.invalidPhoto
        }
        if let layout = draft.image.layout {
            guard draft.image.rollingOrientation == nil, layout.isValid(for: draft.image.storedCount) else {
                throw CameraError.invalidPhoto
            }
        }
        let receipt = (try? Data(contentsOf: receiptURL)).flatMap { try? decoder.decode(Receipt.self, from: $0) }
        let state = receipt?.id == draft.id ? receipt?.state ?? .pending : .pending
        if state == .saved {
            try? discard()
            return nil
        }
        return (draft, state)
    }

    func stage(_ draft: SlitScanDraft) throws -> SlitScanJob {
        try persist(draft)
        // Keep only the mapped file while waiting for a previous render.
        guard let (mapped, _) = try load() else { throw CameraError.slitDraftSaveFailed }
        return SlitScanJob(draft: mapped, store: self)
    }

    func persist(_ draft: SlitScanDraft) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let image = draft.image
        let manifest = Manifest(id: draft.id, height: image.height, byteCount: image.columns.count,
                                colorProfile: image.colorProfile, orientation: image.rollingOrientation, layout: image.layout,
                                parameters: draft.parameters, grainSeed: draft.grainSeed,
                                wasInterrupted: draft.wasInterrupted)
        let metadata = try PropertyListEncoder().encode(manifest)
        let url = pixelsURL(draft.id)
        // Publish the new metadata only after its immutable pixel file is complete.
        if let current = try? Data(contentsOf: draftURL, options: .mappedIfSafe),
           let saved = try? PropertyListDecoder().decode(Manifest.self, from: current), saved.id == draft.id,
           (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == image.columns.count { return }
        // Linking is atomic and leaves the original available if publishing the
        // manifest fails. Other volumes and in-memory captures use an atomic write.
        if let file = image.backingFile,
           (try? file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == image.columns.count {
            do {
                try FileManager.default.linkItem(at: file.url, to: url)
            } catch {
                try image.columns.write(to: url, options: .atomic)
            }
        } else {
            try image.columns.write(to: url, options: .atomic)
        }
        do {
            try metadata.write(to: draftURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        removeUnusedPixels(keeping: url)
    }

    func save(_ draft: SlitScanDraft, using engine: FilterEngine) async throws {
        guard await PhotoLibraryService.requestAddPermission() else {
            try setState(.failed, for: draft.id)
            throw CameraError.libraryPermissionDenied
        }
        let jpeg = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: jpeg) }
        do {
            try autoreleasepool {
                try engine.writeScanJPEG(draft.image, parameters: draft.parameters, grainSeed: draft.grainSeed, to: jpeg)
            }
        } catch {
            // The durable draft is still pending even if a full disk prevents writing a receipt.
            try? setState(.failed, for: draft.id)
            if (error as? CocoaError)?.code == .fileWriteOutOfSpace ||
                (error as? POSIXError)?.code == .ENOSPC {
                throw CameraError.slitExportOutOfSpace
            }
            throw error
        }
        // A relaunch during an unfinished PhotoKit transaction must never replay it automatically.
        try setState(.saving, for: draft.id)
        guard await PhotoLibraryService.saveJPEG(at: jpeg) else {
            try setState(.failed, for: draft.id)
            throw CameraError.saveFailed
        }
        do {
            try setState(.saved, for: draft.id)
            try? discard()
        } catch {
            // A full disk can prevent updating the receipt while still allowing file removal.
            do { try discard() }
            catch { throw CameraError.slitSaveUnconfirmed }
        }
    }

    func discard() throws {
        if FileManager.default.fileExists(atPath: draftURL.path) {
            try FileManager.default.removeItem(at: draftURL)
        }
        try? FileManager.default.removeItem(at: receiptURL)
        removeUnusedPixels(keeping: nil)
        if isPassDirectory,
           (try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) == true {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func removeUnusedPixels(keeping current: URL?) {
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files ?? [] where file.pathExtension == "bgra"
            && file.lastPathComponent != current?.lastPathComponent
            && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func setState(_ state: SaveState, for id: UUID) throws {
        try PropertyListEncoder().encode(Receipt(id: id, state: state)).write(to: receiptURL, options: .atomic)
    }
}

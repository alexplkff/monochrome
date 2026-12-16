import Photos
import Foundation
import UniformTypeIdentifiers

enum PhotoLibraryService {
    private static let dngType: UTType = {
        if #available(iOS 18, macOS 15, *) { return .dng }
        return UTType(importedAs: "com.adobe.raw-image", conformingTo: .image)
    }()

    static func process(_ job: PhotoProcessingJob, engine: FilterEngine,
                        exposureStore: DoubleExposureStore? = nil) async -> PhotoProcessingOutcome {
        if let scan = job.scan {
            do {
                try await scan.store.save(scan.draft, using: engine)
                return .saved
            } catch {
                return .failed(error as? CameraError ?? .saveFailed)
            }
        }
        if let exposure = job.exposure, let exposureStore {
            guard await requestAddPermission() else {
                try? await exposureStore.markFailed(exposure.id, originalOnly: exposure.originalOnly,
                                                    message: CameraError.libraryPermissionDenied.localizedDescription)
                return .failed(.libraryPermissionDenied)
            }
            return await ExposureProcessor.process(exposure, store: exposureStore, render: { first, second, params, settings, seed in
                try engine.jpeg(from: second, parameters: params, grainSeed: seed,
                                firstExposure: first, exposureSettings: settings)
            }, save: { data in
                await save(data, type: data.starts(with: [0xFF, 0xD8]) ? .jpeg : .heic)
            })
        }
        guard await requestAddPermission() else { return .failed(.libraryPermissionDenied) }
        return await saveSingle(job, engine: engine) { data, type in await save(data, type: type) }
    }

    static func saveSingle(_ job: PhotoProcessingJob, engine: FilterEngine,
                           save: @Sendable (Data, UTType) async -> Bool) async -> PhotoProcessingOutcome {
        // Release full-size Core Image / ImageIO temporaries before awaiting PhotoKit.
        let rendered = autoreleasepool {
            try? engine.jpeg(from: job.original, parameters: job.parameters, grainSeed: job.grainSeed)
        }
        if job.parameters.usesColorLUT {
            guard let rendered else { return .failed(.photoProcessingFailed) }
            return await save(rendered, .jpeg) ? .saved : .failed(.saveFailed)
        }
        // Separate changes retain the successful asset if its partner fails.
        let savedOriginal: Bool
        if let rawDNG = job.rawDNG {
            savedOriginal = await save(rawDNG, dngType)
        } else {
            let originalType: UTType = job.original.starts(with: [0xFF, 0xD8]) ? .jpeg : .heic
            savedOriginal = await save(job.original, originalType)
        }
        let savedResult: Bool
        if let rendered { savedResult = await save(rendered, .jpeg) }
        else { savedResult = false }
        if (job.parameters.lut?.amount ?? 0) > 0, !savedResult {
            return .failed(rendered == nil ? .photoProcessingFailed : .saveFailed)
        }
        return savedOriginal || savedResult ? .saved : .failed(.saveFailed)
    }

    static func requestAddPermission() async -> Bool {
        let status = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        return status == .authorized || status == .limited
    }

    static func saveJPEG(at url: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: options)
            } completionHandler: { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    static func save(_ data: Data, type: UTType) async -> Bool {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = type.identifier
                if type == dngType { options.originalFilename = "\(UUID().uuidString).dng" }
                request.addResource(with: .photo, data: data, options: options)
            } completionHandler: { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

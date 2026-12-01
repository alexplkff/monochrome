import SwiftUI

// Только состояние и действия, используемые интерфейсом. Представления не создают сервисы камеры.
@MainActor
protocol CameraScreenModel: ObservableObject {
    var presets: [FilterPreset] { get }
    var selectedNumber: Int { get }
    var draft: FilterParameters { get }
    var editorVisible: Bool { get set }
    var errorMessage: String { get }
    var showsError: Bool { get set }
    var isCapturing: Bool { get }
    var pendingPhotoCount: Int { get }
    var isSaveQueueFull: Bool { get }
    var cameraReady: Bool { get }
    var flashSupported: Bool { get }
    var flashEnabled: Bool { get }
    var capturePriority: CapturePriority { get set }
    var exposureBias: Float { get }
    var exposureRange: ClosedRange<Float> { get }
    var availableLenses: [CameraLens] { get }
    var selectedLens: CameraLens { get }
    var isSwitchingLens: Bool { get }
    var histogram: [[Float]] { get }
    var grainPreviewEnabled: Bool { get }
    var exposureEnabled: Bool { get }
    var exposureSettings: DoubleExposureSettings { get }
    var hasExposureFirst: Bool { get }
    var exposureFailures: [ExposureRecord] { get }
    var isPreparingExposure: Bool { get }
    var exposureControlsVisible: Bool { get set }
    var canShutter: Bool { get }
    var samplePhotoAction: (() -> Void)? { get }

    func toggleEditor()
    func select(_ number: Int)
    func createPreset()
    func rename(_ old: Int, to new: Int)
    func delete(_ number: Int)
    func updateWeight(_ channel: Int, value: Float)
    func updateContrast(_ value: Float)
    func updateGrainBrand(_ brand: GrainBrand)
    func updateGrainISO(_ value: Float)
    func updateGrainStrength(_ value: Float)
    func setGrainPreview(_ enabled: Bool)
    func updateLevels(_ channel: LevelChannel, handle: Int, value: Float)
    func updateExposure(_ value: Float)
    func selectLens(_ lens: CameraLens)
    func reset()
    func save()
    func cancel()
    func toggleFlash()
    func shutter()
    func setExposureEnabled(_ enabled: Bool)
    func updateExposureSettings(_ update: (inout DoubleExposureSettings) -> Void)
    func importExposureFirst(_ data: Data) async
    func reportImportError(_ error: Error)
    func cancelExposurePair()
    func retryExposure(_ id: UUID)
    func discardExposureFailure(_ id: UUID)
}

extension CameraViewModel: CameraScreenModel {
    var samplePhotoAction: (() -> Void)? { nil }
}

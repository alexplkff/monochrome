import SwiftUI

@MainActor
@Observable
final class CameraHistogram {
    var bins: [[Float]]

    init(bins: [[Float]] = Array(repeating: Array(repeating: 0, count: 64), count: 4)) {
        self.bins = bins
    }
}

// Только состояние и действия, используемые интерфейсом. Представления не создают сервисы камеры.
@MainActor
protocol CameraScreenModel: AnyObject, Observable {
    var presets: [FilterPreset] { get }
    var selectedNumber: Int { get }
    var draft: FilterParameters { get }
    var availableLUTs: [CubeLUTReference] { get }
    var shootingSettings: ProfileShootingSettings { get set }
    var editorVisible: Bool { get set }
    var errorMessage: String { get }
    var showsError: Bool { get set }
    var isCapturing: Bool { get }
    var pendingPhotoCount: Int { get }
    var isSaveQueueFull: Bool { get }
    var cameraReady: Bool { get }
    var flashSupported: Bool { get }
    var rawEnabled: Bool { get }
    var rawStatusMessage: String? { get }
    var autoMacroEnabled: Bool { get }
    var autoMacroSupported: Bool { get }
    var showsAutoMacro: Bool { get }
    var isWaitingForShutter: Bool { get }
    var exposureBias: Float { get }
    var exposureRange: ClosedRange<Float> { get }
    var canAdjustExposure: Bool { get }
    var isDrawExposureManual: Bool { get }
    var availableLenses: [CameraLensOption] { get }
    var selectedLens: CameraLensSelection { get }
    var isSwitchingLens: Bool { get }
    var captureMode: CameraCaptureMode { get }
    var canChangeCaptureMode: Bool { get }
    var slitPhase: SlitScanPhase { get }
    var slitPreview: CGImage? { get }
    var slitFrameSize: CGSize? { get }
    var scanDisplay: SlitScanDisplay { get }
    var rollingShutterDuration: TimeInterval { get }
    var rollingShutterSpeed: Double { get }
    var slitScanSpeed: SlitScanSpeed { get }
    var slitFrameRate: SlitScanFrameRate { get }
    var supportedSlitFrameRates: [SlitScanFrameRate] { get }
    var slitTorchSupported: Bool { get }
    var slitTorchAvailable: Bool { get }
    var slitTorchActive: Bool { get }
    var slitReviewMessage: String? { get }
    var slitReviewButtonTitle: String { get }
    var histogram: CameraHistogram { get }
    var exposureEnabled: Bool { get }
    var exposureSettings: DoubleExposureSettings { get }
    var hasExposureFirst: Bool { get }
    var exposureFailures: [ExposureRecord] { get }
    var isPreparingExposure: Bool { get }
    var exposureControlsVisible: Bool { get set }
    var drawEnabled: Bool { get }
    var drawSummary: String? { get }
    var canRollDraw: Bool { get }
    var canResumeDraw: Bool { get }
    var isApplyingDraw: Bool { get }
    var canShutter: Bool { get }
    var samplePhotoAction: (() -> Void)? { get }

    func toggleEditor()
    func select(_ number: Int)
    func createPreset()
    func rename(_ old: Int, to new: Int)
    func setProfileName(_ name: String, for number: Int)
    func delete(_ number: Int)
    func updateWeight(_ channel: Int, value: Float)
    func updateContrast(_ value: Float)
    func selectLUT(_ reference: CubeLUTReference?)
    func removeLUTs(_ ids: Set<CubeLUTReference.ID>) throws
    func updateLUTStrength(_ value: Float)
    func setLUTColorEnabled(_ enabled: Bool) throws
    func importLUT(_ url: URL, selectForProfile: Bool) async throws
    func exportLUT() async throws -> Data
    func updateGrainBrand(_ brand: GrainBrand)
    func updateGrainISO(_ value: Float)
    func updateGrainStrength(_ value: Float)
    func setGrainPreview(_ enabled: Bool)
    func updateLevels(_ channel: LevelChannel, handle: Int, value: Float)
    func updateExposure(_ value: Float)
    func selectLens(_ lens: CameraLensSelection)
    func reset()
    func save()
    func cancel()
    func toggleFlash()
    func shutter()
    func setRawEnabled(_ enabled: Bool)
    func setAutoMacroEnabled(_ enabled: Bool)
    func skipMacroForNextPhoto()
    func setDrawEnabled(_ enabled: Bool)
    func rollDraw()
    func setCaptureMode(_ mode: CameraCaptureMode)
    func setSlitScanSpeed(_ speed: SlitScanSpeed)
    func setSlitFrameRate(_ rate: SlitScanFrameRate)
    func setRollingShutterDuration(_ duration: TimeInterval)
    func setRollingShutterSpeed(_ speed: Double)
    func retrySlitSave()
    func setHistogramVisible(_ visible: Bool)
    func discardSlitDraft()
    func updateExposureSettings(_ update: (inout DoubleExposureSettings) -> Void)
    func importExposureFirst(_ data: Data) async
    func reportImportError(_ error: Error)
    func cancelExposurePair()
    func retryExposure(_ id: UUID)
    func discardExposureFailure(_ id: UUID)
}

extension CameraScreenModel {
    var usingDrawSettings: Bool { drawSummary != nil || isApplyingDraw }
    var lensSelectionAvailable: Bool {
        !usingDrawSettings && cameraReady && !isCapturing && !isSwitchingLens
    }

    var usesSlitCapture: Bool { captureMode.usesSlitCapture }

    var displayDraft: FilterParameters {
        var parameters = draft
        if usesSlitCapture { parameters.lut?.preservesColor = false }
        return parameters
    }

    var selectedProfileLabel: String {
        presets.first(where: { $0.number == selectedNumber })?.label ?? "AA"
    }
}

extension CameraViewModel: CameraScreenModel {
    var samplePhotoAction: (() -> Void)? { nil }
}

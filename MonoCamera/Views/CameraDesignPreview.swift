#if DEBUG
import Foundation
import SwiftUI

enum CameraPreviewScene: String {
    case camera, profile, profileLive, profileLUT, grain, doubleExposure, draw

    static var launchScene: Self? {
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.first(where: { $0.hasPrefix("--camera-preview=") }),
           let scene = Self(rawValue: String(flag.dropFirst("--camera-preview=".count))) {
            return scene
        }
        return ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" ? .camera : nil
    }
}

// Тестовые данные принадлежат только этому экземпляру. Нажатия не обращаются к камере или хранилищу.
@MainActor
final class CameraDesignModel: CameraScreenModel {
    @Published private(set) var presets = [FilterPreset(number: 0, parameters: .initialAA),
                                            FilterPreset(number: 1, parameters: .initialAA)]
    @Published private(set) var selectedNumber = 0
    @Published private var toneDraft = ProfileToneDraft(active: .initialAA)
    private(set) var draft: FilterParameters {
        get { toneDraft.active }
        set { toneDraft.active = newValue }
    }
    @Published private(set) var availableLUTs: [CubeLUTReference] = []
    @Published var shootingSettings = ProfileShootingSettings.initial
    @Published var editorVisible = false
    @Published var errorMessage = ""
    @Published var showsError = false
    @Published private var autoExposureBias: Float = 0
    @Published private(set) var selectedLens: CameraLensSelection = .wide
    @Published private(set) var captureMode: CameraCaptureMode = .photo
    var exposureEnabled: Bool { captureMode == .doubleExposure }
    let canChangeCaptureMode = true
    let slitPhase: SlitScanPhase = .idle
    let slitPreview: CGImage? = nil
    let slitFrameSize: CGSize? = nil
    let slitElapsed: TimeInterval = 0
    let rollingShutterProgress: Double = 0
    @Published private(set) var rollingShutterDuration = RollingShutterTiming.initial
    @Published private(set) var rollingShutterSpeed = RollingShutterSpeed.normal
    @Published private(set) var slitFrameRate: SlitScanFrameRate = .automatic
    let supportedSlitFrameRates = SlitScanFrameRate.allCases
    let slitTorchSupported = true
    let slitTorchAvailable = true
    let slitTorchActive = false
    let slitReviewMessage: String? = nil
    let slitReviewButtonTitle = "Сохранить"
    @Published private(set) var exposureSettings = DoubleExposureSettings()
    @Published private(set) var hasExposureFirst = false
    @Published var exposureControlsVisible = false
    @Published private(set) var focusPoint: CGPoint?
    @Published private(set) var focusLocked = false
    @Published private(set) var drawEnabled = false
    @Published private(set) var rawEnabled = false
    @Published private(set) var autoMacroEnabled = false
    @Published private var skipsNextMacroPhoto = false
    let autoMacroSupported = true
    var showsAutoMacro: Bool {
        autoMacroEnabled && !skipsNextMacroPhoto && selectedLens == .wide && drawRound == nil
    }
    @Published private var drawRound: CameraDrawRound?
    private var unfinishedDraw: CameraDrawRound?
    private let drawExposureLimits = DrawExposureLimits(minSeconds: 1 / 8000, maxSeconds: 1,
                                                        minISO: 50, maxISO: 1600)
    var drawSummary: String? { drawRound?.adjustedDraw(using: drawExposureLimits).summary }
    var rawStatusMessage: String? {
        let usesDoubleExposure = exposureEnabled && drawRound == nil
        let parameters = drawRound?.draw.parameters ?? draft
        return rawEnabled && (usesDoubleExposure || parameters.usesColorLUT) ? "RAW приостановлен" : nil
    }
    var canResumeDraw: Bool { drawRound == nil && unfinishedDraw != nil }
    var canRollDraw: Bool { drawEnabled }
    var isDrawExposureManual: Bool { drawRound?.draw.exposure != nil }
    let isApplyingDraw = false

    let isCapturing = false
    let isWaitingForShutter = false
    let pendingPhotoCount = 0
    let isSaveQueueFull = false
    let cameraReady = true
    let flashSupported = true
    var exposureBias: Float { isDrawExposureManual ? drawRound?.exposureBias ?? 0 : autoExposureBias }
    var exposureRange: ClosedRange<Float> {
        let preferred = CameraController.preferredExposureRange
        guard let exposure = drawRound?.draw.exposure else { return preferred }
        return drawExposureLimits.biasRange(for: exposure, within: preferred)
    }
    var canAdjustExposure: Bool { exposureRange.lowerBound < exposureRange.upperBound }
    let availableLenses: [CameraLensOption] = [
        CameraLensOption(lens: .ultraWide, zoomFactor: 0.5),
        .wide,
        CameraLensOption(lens: .wide, zoomFactor: 2, deviceZoomFactor: 2),
        CameraLensOption(lens: .telephoto, zoomFactor: 4),
        CameraLensOption(lens: .telephoto, zoomFactor: 8, deviceZoomFactor: 2)
    ]
    let isSwitchingLens = false
    let exposureFailures: [ExposureRecord] = []
    let isPreparingExposure = false
    let canShutter = true
    let histogram = CameraHistogram(bins: (0..<4).map { channel in
        (0..<64).map { bin in
            let x = (Float(bin) - 20 - Float(channel) * 3) / 12
            let y = (Float(bin) - 46) / 8
            return 0.78 * exp(-x * x) + 0.36 * exp(-y * y)
        }
    })
    var samplePhotoAction: (() -> Void)? { { self.hasExposureFirst = true } }

    init(scene: CameraPreviewScene = .camera) {
        if scene == .doubleExposure {
            captureMode = .doubleExposure
            hasExposureFirst = true
        }
        draft.grain.strength = 50
        if scene == .profileLUT {
            let reference = CubeLUTReference(id: "sample", name: "Горный свет", dimension: 33)
            availableLUTs = [reference]
            toneDraft.select(reference)
        }
        presets[0].parameters = draft
        presets[0].alternateTones = toneDraft.alternatives
        if scene == .draw {
            setDrawEnabled(true)
            rollDraw()
        }
    }

    func toggleEditor() { editorVisible ? cancel() : openEditor() }

    private func openEditor() {
        reset()
        editorVisible = true
    }

    func select(_ number: Int) {
        guard let preset = presets.first(where: { $0.number == number }) else { return }
        selectedNumber = number
        toneDraft = preset.toneDraft
        shootingSettings = preset.shootingSettings
        editorVisible = false
    }

    func createPreset() {
        guard let number = (1...8).first(where: { candidate in !presets.contains { $0.number == candidate } }) else { return }
        presets.append(FilterPreset(number: number, parameters: .initialAA))
        select(number)
    }

    func rename(_ old: Int, to new: Int) {
        guard let index = presets.firstIndex(where: { $0.number == old }) else { return }
        presets[index].number = new
        presets.sort { $0.number < $1.number }
        if selectedNumber == old { select(new) }
    }

    func setProfileName(_ name: String, for number: Int) {
        guard let index = presets.firstIndex(where: { $0.number == number }) else { return }
        presets[index].setName(name)
    }

    func delete(_ number: Int) {
        presets.removeAll { $0.number == number }
        if selectedNumber == number { select(0) }
    }

    func updateWeight(_ channel: Int, value: Float) { draft.setWeight(channel, to: value) }
    func updateContrast(_ value: Float) { draft.contrast = value }
    func selectLUT(_ reference: CubeLUTReference?) { toneDraft.select(reference) }
    func removeLUT(_ reference: CubeLUTReference) {
        availableLUTs.removeAll { $0.id == reference.id }
        for index in presets.indices { presets[index].removeLUT(reference) }
        toneDraft.removeLUT(reference)
    }
    func updateLUTStrength(_ value: Float) { draft.lut?.strength = value }
    func setLUTColorEnabled(_ enabled: Bool) { draft.lut?.preservesColor = enabled }
    func importLUT(_ url: URL, selectForProfile: Bool) async throws {
        let reference = CubeLUTReference(id: url.absoluteString, name: url.deletingPathExtension().lastPathComponent,
                                         dimension: 2)
        if !availableLUTs.contains(where: { $0.id == reference.id }) { availableLUTs.append(reference) }
        if selectForProfile { selectLUT(reference) }
    }
    func exportLUT() async throws -> Data { throw CubeLUTError.exportFailed }
    func updateGrainBrand(_ brand: GrainBrand) { draft.grain.brand = brand }
    func updateGrainISO(_ value: Float) { draft.grain.iso = value }
    func updateGrainStrength(_ value: Float) { draft.grain.strength = value }
    func setGrainPreview(_ enabled: Bool) { shootingSettings.grainPreviewEnabled = enabled }

    func updateLevels(_ channel: LevelChannel, handle: Int, value: Float) {
        var levels = draft.levels(for: channel)
        levels.set(handle, to: value)
        draft.setLevels(levels, for: channel)
    }

    func updateExposure(_ value: Float) {
        if isDrawExposureManual {
            let range = exposureRange
            drawRound?.setExposureBias(value, within: range)
            if drawRound?.hasCaptured == false { unfinishedDraw = drawRound }
        } else {
            autoExposureBias = value
        }
    }
    func selectLens(_ lens: CameraLensSelection) { selectedLens = lens }
    func reset() {
        let preset = presets.first(where: { $0.number == selectedNumber })
        toneDraft = preset?.toneDraft ?? ProfileToneDraft(active: .initialAA)
        shootingSettings = preset?.shootingSettings ?? .initial
    }

    func save() {
        if let index = presets.firstIndex(where: { $0.number == selectedNumber }) {
            presets[index].parameters = draft
            presets[index].alternateTones = toneDraft.alternatives
            presets[index].shootingSettings = shootingSettings
        }
        editorVisible = false
    }

    func cancel() {
        reset()
        editorVisible = false
    }

    func toggleFlash() {
        guard !editorVisible else { return }
        shootingSettings.flashEnabled.toggle()
        save()
    }
    func setRawEnabled(_ enabled: Bool) { rawEnabled = enabled }
    func setAutoMacroEnabled(_ enabled: Bool) {
        autoMacroEnabled = enabled
        skipsNextMacroPhoto = false
    }

    func skipMacroForNextPhoto() { skipsNextMacroPhoto = true }

    func setDrawEnabled(_ enabled: Bool) {
        drawEnabled = enabled
        if !enabled { drawRound = nil }
    }

    func rollDraw() {
        guard canRollDraw else { return }
        if canResumeDraw {
            drawRound = unfinishedDraw
            return
        }
        let previousBias = drawRound?.exposureBias ?? 0
        let draw = CameraDraw.random(base: draft, limits: drawExposureLimits, supportsGrain: true)
        drawRound = CameraDrawRound(draw: draw, lens: selectedLens.lens,
                                    deviceZoomFactor: selectedLens.deviceZoomFactor)
        let range = exposureRange
        drawRound?.setExposureBias(previousBias, within: range)
        unfinishedDraw = drawRound
    }

    func shutter() {
        skipsNextMacroPhoto = false
        if drawRound != nil {
            drawRound?.recordCapture()
            unfinishedDraw = nil
        } else if exposureEnabled {
            hasExposureFirst.toggle()
        }
    }
    func setCaptureMode(_ mode: CameraCaptureMode) { captureMode = mode }
    func setSlitFrameRate(_ rate: SlitScanFrameRate) { slitFrameRate = rate }
    func setRollingShutterDuration(_ duration: TimeInterval) { rollingShutterDuration = duration }
    func setRollingShutterSpeed(_ speed: Double) { rollingShutterSpeed = speed }
    func retrySlitSave() {}
    func discardSlitDraft() {}
    func updateExposureSettings(_ update: (inout DoubleExposureSettings) -> Void) { update(&exposureSettings) }
    func importExposureFirst(_ data: Data) async { hasExposureFirst = true }

    func reportImportError(_ error: Error) {
        errorMessage = error.localizedDescription
        showsError = true
    }

    func cancelExposurePair() { hasExposureFirst = false }
    func retryExposure(_ id: UUID) {}
    func discardExposureFailure(_ id: UUID) {}

    func focus(at point: CGPoint, lock: Bool) {
        focusPoint = point
        focusLocked = lock
    }
}

struct CameraDesignPreview: View {
    @StateObject private var model: CameraDesignModel
    @State private var levelChannel: LevelChannel = .master
    @State private var levelsDisplay: ProfileLevelsDisplay
    let scene: CameraPreviewScene

    init(_ scene: CameraPreviewScene = .camera) {
        self.scene = scene
        _model = StateObject(wrappedValue: CameraDesignModel(scene: scene))
        _levelsDisplay = State(initialValue: scene == .profileLive || scene == .profileLUT ? .live : .histogram)
    }

    var body: some View {
        Group {
            switch scene {
            case .camera, .draw:
                CameraScreen(model: model) {
                    GeometryReader { geometry in
                        CameraSampleFrame()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                        CameraFocusOverlay(size: geometry.size, point: model.focusPoint,
                                           isLocked: model.focusLocked, onTouch: model.focus)
                    }
                } liveFrame: {
                    CameraSampleFrame()
                }
            case .profile, .profileLive, .profileLUT:
                ProfileEditorView(model: model, levelChannel: $levelChannel, levelsDisplay: $levelsDisplay) {
                    CameraSampleFrame()
                }
            case .grain:
                FilmGrainControls(
                    settings: model.draft.grain,
                    previewEnabled: Binding(get: { model.shootingSettings.grainPreviewEnabled },
                                            set: model.setGrainPreview),
                    onBrand: model.updateGrainBrand, onISO: model.updateGrainISO,
                    onStrength: model.updateGrainStrength
                )
                .padding(CameraUIStyle.Editor.sideInset)
                .foregroundStyle(CameraUIStyle.Palette.foreground)
                .background(CameraUIStyle.Palette.panel)
            case .doubleExposure:
                DoubleExposureEditorView(model: model, exposurePhoto: .constant(nil), isLoadingPhoto: false)
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct CameraSampleFrame: View {
    var body: some View {
        Image("CameraSamplePhoto")
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }
}
#endif

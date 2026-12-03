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
    @Published private(set) var exposureBias: Float = 0
    @Published private(set) var selectedLens: CameraLens = .wide
    @Published private(set) var exposureEnabled = false
    @Published private(set) var exposureSettings = DoubleExposureSettings()
    @Published private(set) var hasExposureFirst = false
    @Published var exposureControlsVisible = false
    @Published private(set) var focusPoint: CGPoint?
    @Published private(set) var focusLocked = false
    @Published private(set) var drawEnabled = false
    @Published private(set) var drawSummary: String?
    @Published private(set) var drawAwaitingShot = false
    private var unfinishedDrawSummary: String?
    var canResumeDraw: Bool { drawSummary == nil && unfinishedDrawSummary != nil }
    var canRollDraw: Bool { drawEnabled && !drawAwaitingShot }
    let isApplyingDraw = false

    let isCapturing = false
    let isWaitingForShutter = false
    let pendingPhotoCount = 0
    let isSaveQueueFull = false
    let cameraReady = true
    let flashSupported = true
    let exposureRange = CameraController.preferredExposureRange
    let availableLenses: [CameraLensOption] = [
        CameraLensOption(lens: .ultraWide, zoomFactor: 0.5),
        .wide,
        CameraLensOption(lens: .telephoto, zoomFactor: 4)
    ]
    let isSwitchingLens = false
    let exposureFailures: [ExposureRecord] = []
    let isPreparingExposure = false
    let canShutter = true
    let histogram: [[Float]] = (0..<4).map { channel in
        (0..<64).map { bin in
            let x = (Float(bin) - 20 - Float(channel) * 3) / 12
            let y = (Float(bin) - 46) / 8
            return 0.78 * exp(-x * x) + 0.36 * exp(-y * y)
        }
    }
    var samplePhotoAction: (() -> Void)? { { self.hasExposureFirst = true } }

    init(scene: CameraPreviewScene = .camera) {
        if scene == .doubleExposure {
            exposureEnabled = true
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

    func updateExposure(_ value: Float) { exposureBias = value }
    func selectLens(_ lens: CameraLens) { selectedLens = lens }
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
    func setDrawEnabled(_ enabled: Bool) {
        drawEnabled = enabled
        if !enabled {
            drawSummary = nil
            drawAwaitingShot = false
        }
    }

    func rollDraw() {
        guard canRollDraw else { return }
        let limits = DrawExposureLimits(minSeconds: 1 / 8000, maxSeconds: 1, minISO: 50, maxISO: 1600)
        drawSummary = unfinishedDrawSummary ?? CameraDraw.random(base: draft, limits: limits, supportsGrain: true).summary
        unfinishedDrawSummary = drawSummary
        drawAwaitingShot = true
    }

    func shutter() {
        if drawSummary != nil {
            drawAwaitingShot = false
            unfinishedDrawSummary = nil
        } else if exposureEnabled {
            hasExposureFirst.toggle()
        }
    }
    func setExposureEnabled(_ enabled: Bool) { exposureEnabled = enabled }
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

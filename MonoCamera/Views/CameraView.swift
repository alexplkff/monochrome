import SwiftUI
import UIKit
import PhotosUI
import CoreImage

// Sheets can overlap while moving from settings to the editor or LUT library.
// Keep the editor's own live view independent of the viewfinder underneath it.
@MainActor
@Observable
private final class ViewfinderCoverage {
    var expanded: Set<CameraPanel> = []
}

enum CameraPanel { case settings, profile, exposure, library }

private struct CameraPanelModifier: ViewModifier {
    let panel: CameraPanel
    @Environment(ViewfinderCoverage.self) private var coverage: ViewfinderCoverage?
    @State private var detent: PresentationDetent = .medium

    func body(content: Content) -> some View {
        Group {
            if panel == .library {
                content
            } else {
                content.presentationDetents([.medium, .large], selection: $detent)
                    .presentationDragIndicator(.visible)
            }
        }
        .onChange(of: panel == .library || detent == .large, initial: true) { _, expanded in
            if expanded { coverage?.expanded.insert(panel) }
            else { coverage?.expanded.remove(panel) }
        }
        .onDisappear { coverage?.expanded.remove(panel) }
    }
}

extension View {
    func cameraPanel(_ panel: CameraPanel) -> some View {
        modifier(CameraPanelModifier(panel: panel))
    }
}

// Экран и его компоненты получают состояние и действия от модели.
struct CameraScreen<Model: CameraScreenModel, Viewfinder: View, LiveFrame: View>: View {
    @Bindable var model: Model
    var onCameraControlAvailabilityChange: ((Bool) -> Void)? = nil
    @ViewBuilder let viewfinder: () -> Viewfinder
    @ViewBuilder let liveFrame: () -> LiveFrame
    @AppStorage("camera.microKeyboardLayout") private var keyboardLayout = MicroKeyboardLayout.factory
    @State private var levelChannel: LevelChannel = .master
    @State private var levelsDisplay: ProfileLevelsDisplay = .histogram
    @State private var exposurePhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false
    @State private var coverage = ViewfinderCoverage()
    @State private var controlsHeight: CGFloat = 0
    @State private var inputs = CameraInputConnections()

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                CameraUIStyle.Palette.background.ignoresSafeArea()
                let reservesControlsSpace = model.usesSlitCapture || model.slitReviewMessage != nil || model.slitPhase.locksCamera
                let idealHeight = geometry.size.width * CameraUIStyle.Camera.viewfinderHeightRatio
                let height = reservesControlsSpace ? min(idealHeight, max(0, geometry.size.height - controlsHeight))
                    : idealHeight
                cameraViewfinder
                    .environment(\.cameraPreviewPaused, !coverage.expanded.isEmpty)
                    .frame(width: geometry.size.width, height: height)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    controls.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { controlsHeight = $0 }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .cameraGamepadEvents()
        .preferredColorScheme(.dark)
        .alert("MonoCamera", isPresented: Binding(
            get: { model.showsError && !model.editorVisible }, set: { model.showsError = $0 }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
        }
        .sheet(isPresented: $model.editorVisible, onDismiss: { model.cancel() }) {
            ProfileEditorView(model: model, levelChannel: $levelChannel, levelsDisplay: $levelsDisplay,
                              inputs: $inputs, liveFrame: liveFrame)
                .cameraPanel(.profile)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $model.exposureControlsVisible) {
            DoubleExposureEditorView(model: model, exposurePhoto: $exposurePhoto, isLoadingPhoto: isLoadingPhoto)
                .cameraPanel(.exposure)
                .preferredColorScheme(.dark)
        }
        .environment(coverage)
        .task(id: exposurePhoto) {
            guard let item = exposurePhoto else { return }
            isLoadingPhoto = true
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw CameraError.invalidPhoto }
                await model.importExposureFirst(data)
            } catch { model.reportImportError(error) }
            isLoadingPhoto = false
            exposurePhoto = nil
        }
    }

    private var controls: some View {
        CameraControlsView(model: model, isLoadingPhoto: isLoadingPhoto,
                           inputs: $inputs, keyboardLayout: $keyboardLayout,
                           onCameraControlAvailabilityChange: onCameraControlAvailabilityChange)
    }

    private var cameraViewfinder: some View {
        viewfinder()
            .overlay {
                let isRolling = model.captureMode == .rollingShutter
                if model.captureMode == .slitScan || (isRolling && model.slitPhase == .recording) {
                    ScanGuide(model: model, isRolling: isRolling)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if model.shootingSettings.clippingPreviewEnabled { ClippingLegend() }
            }
            .overlay(alignment: .bottomLeading) {
                if model.showsAutoMacro {
                    Button(action: model.skipMacroForNextPhoto) {
                        Image(systemName: "camera.macro")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(CameraUIStyle.Palette.foreground)
                            .frame(width: CameraUIStyle.Camera.quickControlSize,
                                   height: CameraUIStyle.Camera.quickControlSize)
                            .background(CameraUIStyle.Palette.focusBackground, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isCapturing || model.isSwitchingLens)
                    .accessibilityLabel("Автомакро включено")
                    .accessibilityHint("Отключить автомакро для следующего кадра")
                    .padding(12)
                }
            }
    }
}

private struct ScanGuide<Model: CameraScreenModel>: View {
    let model: Model
    let isRolling: Bool

    var body: some View {
        GeometryReader { geometry in
            let frameSize = model.slitFrameSize ?? CGSize(width: 3, height: 4)
            if let rect = FocusPointMapper.imageRect(previewSize: geometry.size, frameSize: frameSize) {
                Path { path in
                    if isRolling {
                        let y = rect.minY + rect.height * model.scanDisplay.progress
                        path.move(to: CGPoint(x: rect.minX, y: y))
                        path.addLine(to: CGPoint(x: rect.maxX, y: y))
                    } else {
                        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                    }
                }
                .stroke(.white, lineWidth: 1)
                .shadow(color: .black, radius: 1)
            }
        }
    }
}

private struct ClippingLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            item("Пересветы", color: ViewfinderClipping.highlightColor, rises: true)
            item("Тени", color: ViewfinderClipping.shadowColor, rises: false)
        }
        .font(CameraUIStyle.Typography.caption)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(CameraUIStyle.Palette.focusBackground, in: Capsule())
        .padding(.top, 6)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Красная штриховка — пересветы, синяя — тени")
    }

    private func item(_ label: String, color: CIColor, rises: Bool) -> some View {
        let foreground = Color(uiColor: UIColor(ciColor: color))
        return HStack(spacing: 5) {
            Canvas { context, size in
                let stripes = Path { path in
                    for x in stride(from: -size.height, to: size.width + size.height, by: 4) {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x + (rises ? -size.height : size.height), y: size.height))
                    }
                }
                context.stroke(stripes, with: .color(foreground), lineWidth: 1.5)
            }
            .frame(width: 12, height: 9)
            .background(foreground.opacity(0.25))
            .clipShape(.rect(cornerRadius: 2))
            Text(label)
        }
    }
}

// В обычном запуске только эта точка создаёт модель камеры и её оборудование.
struct CameraView: View {
    // Preserve lazy, once-per-screen camera setup when SwiftUI recreates CameraView.
    @MainActor private final class CameraOwner: ObservableObject {
        let model = CameraViewModel()
    }
    @StateObject private var owner = CameraOwner()
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some View {
        let model = owner.model
        CameraScreen(model: model, onCameraControlAvailabilityChange: model.setCameraControlAvailability) {
            if let renderer = model.renderer {
                GeometryReader { geometry in
                    CameraPreviewView(renderer: renderer)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                    CameraFocusOverlay(size: geometry.size, point: model.focusIndicatorPoint(in: geometry.size),
                                       isLocked: model.focusLocked) { location, lock in
                        model.focus(at: location, previewSize: geometry.size, lock: lock)
                    }
                }
            } else {
                Text("Metal недоступен")
                    .foregroundStyle(CameraUIStyle.Palette.foreground)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        } liveFrame: {
            if let renderer = model.renderer, model.cameraReady {
                CameraPreviewView(renderer: renderer)
                    .overlay(alignment: .top) {
                        if model.shootingSettings.clippingPreviewEnabled { ClippingLegend() }
                    }
            } else {
                Text(model.renderer == nil ? "Metal недоступен" : "Камера недоступна")
                    .foregroundStyle(CameraUIStyle.Palette.secondary)
                    .font(CameraUIStyle.Typography.body)
            }
        }
        .onAppear {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            model.updatePhotoOrientation()
            model.start()
        }
        .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.updatePhotoOrientation()
                model.start()
            } else {
                model.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            model.updatePhotoOrientation()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.handleMemoryWarning()
        }
        
    }
    
}

#if DEBUG
#Preview("Камера") {
    CameraDesignPreview()
}
#endif

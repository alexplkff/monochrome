import SwiftUI
import UIKit
import PhotosUI

// Экран и его компоненты получают состояние и действия от модели.
struct CameraScreen<Model: CameraScreenModel, Viewfinder: View, LiveFrame: View>: View {
    @ObservedObject var model: Model
    var onCameraControlAvailabilityChange: ((Bool) -> Void)? = nil
    @ViewBuilder let viewfinder: () -> Viewfinder
    @ViewBuilder let liveFrame: () -> LiveFrame
    @State private var levelChannel: LevelChannel = .master
    @State private var levelsDisplay: ProfileLevelsDisplay = .histogram
    @State private var exposurePhoto: PhotosPickerItem?
    @State private var isLoadingPhoto = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                CameraUIStyle.Palette.background.ignoresSafeArea()
                viewfinder()
                    .frame(width: geometry.size.width, height: geometry.size.width * CameraUIStyle.Camera.viewfinderHeightRatio)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    CameraControlsView(model: model, exposurePhoto: $exposurePhoto, isLoadingPhoto: isLoadingPhoto,
                                       onCameraControlAvailabilityChange: onCameraControlAvailabilityChange)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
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
                              liveFrame: liveFrame)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $model.exposureControlsVisible) {
            DoubleExposureEditorView(model: model, exposurePhoto: $exposurePhoto, isLoadingPhoto: isLoadingPhoto)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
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
}

// В обычном запуске только эта точка создаёт модель камеры и её оборудование.
struct CameraView: View {
    @StateObject private var model = CameraViewModel()
    @Environment(\.scenePhase) private var scenePhase
    
    var body: some View {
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

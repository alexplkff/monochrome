import SwiftUI

@main
struct MonoCameraApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if let scene = CameraPreviewScene.launchScene {
                CameraDesignPreview(scene)
            } else {
                CameraView()
            }
            #else
            CameraView()
            #endif
        }
    }
}

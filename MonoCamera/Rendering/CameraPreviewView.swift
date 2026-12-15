import MetalKit
import SwiftUI

extension EnvironmentValues {
    @Entry var cameraPreviewPaused = false
}

struct CameraPreviewView: UIViewRepresentable {
    let renderer: MetalPreviewRenderer
    @Environment(\.cameraPreviewPaused) private var covered
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator { Coordinator(renderer: renderer) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.isPaused = covered || scenePhase != .active
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        let paused = covered || scenePhase != .active
        guard uiView.isPaused != paused else { return }
        if !paused { context.coordinator.invalidate() }
        uiView.isPaused = paused
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private let renderer: MetalPreviewRenderer
        // The viewfinder and the levels panel can both display the latest frame.
        private var drawnGeneration: UInt64?

        init(renderer: MetalPreviewRenderer) { self.renderer = renderer }

        func invalidate() { drawnGeneration = nil }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            invalidate()
        }

        func draw(in view: MTKView) {
            guard !view.isPaused, view.window != nil, !view.isHidden,
                  view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
            let generation = renderer.draw(after: drawnGeneration) {
                guard let drawable = view.currentDrawable else { return nil }
                return MetalPreviewRenderer.Target(drawable: drawable, scale: view.contentScaleFactor)
            }
            if let generation { drawnGeneration = generation }
        }
    }
}

import SwiftUI
import UIKit

struct CameraFocusOverlay: View {
    let size: CGSize
    let point: CGPoint?
    let isLocked: Bool
    let onTouch: (CGPoint, Bool) -> Void

    var body: some View {
        FocusTouchView { location, lock in
            onTouch(location, lock)
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            ZStack(alignment: .top) {
                if let point = point {
                    RoundedRectangle(cornerRadius: CameraUIStyle.Focus.cornerRadius)
                        .stroke(CameraUIStyle.Palette.focus, lineWidth: CameraUIStyle.Focus.strokeWidth)
                        .frame(width: CameraUIStyle.Focus.frameSize, height: CameraUIStyle.Focus.frameSize)
                        .position(point)
                }
                if isLocked {
                    Text("AE/AF LOCK")
                        .font(CameraUIStyle.Typography.focus)
                        .foregroundStyle(CameraUIStyle.Palette.focus)
                        .padding(.horizontal, CameraUIStyle.Focus.labelHorizontalInset)
                        .padding(.vertical, CameraUIStyle.Focus.labelVerticalInset)
                        .background(CameraUIStyle.Palette.focusBackground, in: CameraUIStyle.Camera.pillShape)
                        .padding(.top, CameraUIStyle.Focus.labelTopInset)
                }
            }
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }
    }
}

private struct FocusTouchView: UIViewRepresentable {
    var onTouch: (CGPoint, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTouch: onTouch) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.55
        hold.allowableMovement = 20
        tap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onTouch = onTouch
    }

    final class Coordinator: NSObject {
        var onTouch: (CGPoint, Bool) -> Void

        init(onTouch: @escaping (CGPoint, Bool) -> Void) { self.onTouch = onTouch }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            onTouch(recognizer.location(in: view), false)
        }

        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let view = recognizer.view else { return }
            onTouch(recognizer.location(in: view), true)
        }
    }
}

#if DEBUG
#Preview("Фокус и экспозиция") {
    CameraFocusOverlay(size: CGSize(width: 280, height: 220), point: CGPoint(x: 140, y: 110),
                       isLocked: true) { _, _ in }
        .background(CameraUIStyle.Palette.background)
}
#endif

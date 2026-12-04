import SwiftUI

@MainActor
func editorSlider(_ title: String, value: Float, range: ClosedRange<Float>,
                          change: @escaping (Float) -> Void) -> some View {
    HStack(spacing: CameraUIStyle.Editor.sliderSpacing) {
        Text(title).frame(width: CameraUIStyle.Editor.sliderLabelWidth, alignment: .leading)
        Slider(value: Binding(get: { value }, set: change), in: range)
            .tint(CameraUIStyle.Palette.foreground)
        Text(title == "CONTRAST" ? String(Int(value)) : String(format: "%.2f", value))
            .frame(width: CameraUIStyle.Editor.sliderValueWidth, alignment: .trailing)
       
    }
    
    .font(CameraUIStyle.Typography.editorControl)
}

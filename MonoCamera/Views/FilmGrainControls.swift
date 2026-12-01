import SwiftUI

struct FilmGrainControls: View {
    let settings: GrainSettings
    @Binding var previewEnabled: Bool
    let onBrand: (GrainBrand) -> Void
    let onISO: (Float) -> Void
    let onStrength: (Float) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CameraUIStyle.Editor.profileSpacing) {
            Text("ПЛЁНОЧНОЕ ЗЕРНО")
                .font(CameraUIStyle.Typography.section)
            Picker("Марка зерна", selection: Binding(get: { settings.brand },
                                                      set: onBrand)) {
                ForEach(GrainBrand.allCases) { brand in
                    Text(brand.label).tag(brand)
                }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("ISO зерна")
                Spacer()
                Text(String(Int(settings.safeISO.rounded())))
                    .monospacedDigit()
            }
            .font(CameraUIStyle.Typography.grainValue)
            Slider(value: Binding(get: { log2(settings.safeISO / 50) },
                                  set: { onISO(50 * pow(2, $0)) }), in: 0...6)
                .tint(CameraUIStyle.Palette.foreground)
                .accessibilityLabel("ISO зерна")
                .accessibilityValue(String(Int(settings.safeISO.rounded())))
            HStack {
                ForEach([50, 100, 200, 400, 800, 1600, 3200], id: \.self) { value in
                    Text(String(value))
                        .frame(maxWidth: .infinity)
                }
            }
            .font(CameraUIStyle.Typography.grainTick)
            .foregroundStyle(CameraUIStyle.Palette.muted)
            HStack {
                Text("Сила")
                Spacer()
                Text("\(Int(settings.safeStrength.rounded()))%")
                    .monospacedDigit()
            }
            .font(CameraUIStyle.Typography.grainValue)
            Slider(value: Binding(get: { settings.safeStrength },
                                  set: onStrength), in: 0...100)
                .tint(CameraUIStyle.Palette.foreground)
                .accessibilityLabel("Сила зерна")
            Toggle("Предпросмотр зерна", isOn: $previewEnabled)
                .font(CameraUIStyle.Typography.body)
                .tint(CameraUIStyle.Palette.foreground)
                .toggleStyle(MonochromeToggleStyle())
            Text("При силе выше 0% зерно сохраняется на фото, даже если предпросмотр выключен.")
                .font(CameraUIStyle.Typography.caption)
                .foregroundStyle(CameraUIStyle.Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if DEBUG
#Preview("Плёночное зерно") {
    CameraDesignPreview(.grain)
}
#endif

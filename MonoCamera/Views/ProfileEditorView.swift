import SwiftUI

struct ProfileEditorView<Model: CameraScreenModel, LiveFrame: View>: View {
    @ObservedObject var model: Model
    @Binding var levelChannel: LevelChannel
    @Binding var levelsDisplay: ProfileLevelsDisplay
    @ViewBuilder let liveFrame: () -> LiveFrame

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ПРОФИЛЬ \(model.selectedProfileLabel)")
                    .font(CameraUIStyle.Typography.section)
                Spacer()
                Button { model.shutter() } label: {
                    Image(systemName: model.isWaitingForShutter ? "clock" : "camera")
                }
                .disabled(!model.canShutter)
                .accessibilityLabel("Снять фото с текущими настройками")
                .background {
                    VolumeButtonShutter(isEnabled: model.canShutter && !model.showsError, shutter: model.shutter)
                }
                .padding(.trailing, CameraUIStyle.Editor.headerButtonSpacing)
                Button("Cancel") { model.cancel() }
                Button("Save") { model.save() }
                    .fontWeight(CameraUIStyle.Typography.saveWeight)
                    .padding(.leading, CameraUIStyle.Editor.headerButtonSpacing)
            }
            .padding(.horizontal, CameraUIStyle.Editor.sideInset)
            .padding(.top, CameraUIStyle.Editor.profileTopInset)
            .padding(.bottom, CameraUIStyle.Editor.profileHeaderBottomInset)
            ScrollView {
                VStack(spacing: CameraUIStyle.Editor.profileSpacing) {
                    HStack {
                        Text("Приоритет съёмки")
                            .accessibilityHidden(true)
                        Spacer()
                        Picker("Приоритет съёмки", selection: $model.shootingSettings.capturePriority) {
                            Text("Качество").tag(CapturePriority.quality)
                            Text("Баланс").tag(CapturePriority.balanced)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(CameraUIStyle.Palette.foreground)
                    }
                    .font(CameraUIStyle.Typography.body)
                    Toggle("Вспышка", isOn: $model.shootingSettings.flashEnabled)
                        .toggleStyle(MonochromeToggleStyle())
                        .font(CameraUIStyle.Typography.body)
                    shutterDelayControls
                    FilmGrainControls(
                        settings: model.draft.grain,
                        previewEnabled: Binding(get: { model.shootingSettings.grainPreviewEnabled },
                                                set: model.setGrainPreview),
                        onBrand: model.updateGrainBrand,
                        onISO: model.updateGrainISO,
                        onStrength: model.updateGrainStrength
                    )
                    Divider().padding(.vertical, CameraUIStyle.Editor.sectionInset)
                    ProfileLevelsView(parameters: model.draft, histogram: model.histogram, levelChannel: $levelChannel,
                                      display: $levelsDisplay, onUpdate: model.updateLevels, liveFrame: liveFrame)
                    Divider().padding(.vertical, CameraUIStyle.Editor.sectionInset)
                    editorSlider("RED", value: model.draft.redWeight, range: 0...1) { model.updateWeight(0, value: $0) }
                    editorSlider("GREEN", value: model.draft.greenWeight, range: 0...1) { model.updateWeight(1, value: $0) }
                    editorSlider("BLUE", value: model.draft.blueWeight, range: 0...1) { model.updateWeight(2, value: $0) }
                    editorSlider("CONTRAST", value: model.draft.contrast, range: -100...100) { model.updateContrast($0) }
                    Button("Reset") { model.reset() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, CameraUIStyle.Editor.sectionInset)
                }
                .padding(.horizontal, CameraUIStyle.Editor.sideInset)
                .padding(.bottom, CameraUIStyle.Editor.contentBottomInset)
            }
        }
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .background(CameraUIStyle.Palette.panel)
    }

    private var shutterDelayControls: some View {
        let delayRange = ProfileShootingSettings.shutterDelayRange
        let milliseconds = model.shootingSettings.safeShutterDelayMilliseconds
        let durationLabel = "\(milliseconds) мс"
        return VStack(spacing: CameraUIStyle.Editor.sliderSpacing) {
            Toggle("Задержка спуска", isOn: $model.shootingSettings.shutterDelayEnabled)
                .toggleStyle(MonochromeToggleStyle())
            if model.shootingSettings.shutterDelayEnabled {
                HStack(spacing: CameraUIStyle.Editor.sliderSpacing) {
                    Slider(value: Binding(get: { Double(model.shootingSettings.safeShutterDelayMilliseconds) },
                                          set: { model.shootingSettings.shutterDelayMilliseconds = Int($0.rounded()) }),
                           in: Double(delayRange.lowerBound)...Double(delayRange.upperBound),
                           step: 10) {
                        Text("Длительность задержки спуска")
                    }
                    .tint(CameraUIStyle.Palette.foreground)
                    .accessibilityValue(durationLabel)
                    Text(durationLabel)
                        .monospacedDigit()
                        .frame(width: CameraUIStyle.Editor.shutterDelayValueWidth, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
        }
        .font(CameraUIStyle.Typography.body)
    }
}

#if DEBUG
#Preview("Редактор профиля") {
    CameraDesignPreview(.profile)
}

#Preview("Редактор профиля · Live View") {
    CameraDesignPreview(.profileLive)
}
#endif

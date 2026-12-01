import SwiftUI

struct ProfileEditorView<Model: CameraScreenModel, LiveFrame: View>: View {
    @ObservedObject var model: Model
    @Binding var levelChannel: LevelChannel
    @Binding var levelsDisplay: ProfileLevelsDisplay
    @ViewBuilder let liveFrame: () -> LiveFrame

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ПРОФИЛЬ \(model.selectedNumber == 0 ? "AA" : String(model.selectedNumber))")
                    .font(CameraUIStyle.Typography.section)
                Spacer()
                Button { model.shutter() } label: {
                    Image(systemName: "camera")
                }
                .disabled(!model.canShutter)
                .accessibilityLabel("Снять фото с текущими настройками")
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
                        Picker("Приоритет съёмки", selection: $model.capturePriority) {
                            Text("Качество").tag(CapturePriority.quality)
                            Text("Баланс").tag(CapturePriority.balanced)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(CameraUIStyle.Palette.foreground)
                    }
                    .font(CameraUIStyle.Typography.body)
                    FilmGrainControls(
                        settings: model.draft.grain,
                        previewEnabled: Binding(get: { model.grainPreviewEnabled }, set: model.setGrainPreview),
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
}

#if DEBUG
#Preview("Редактор профиля") {
    CameraDesignPreview(.profile)
}

#Preview("Редактор профиля · Live View") {
    CameraDesignPreview(.profileLive)
}
#endif

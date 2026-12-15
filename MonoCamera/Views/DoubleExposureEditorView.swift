import SwiftUI
import PhotosUI

struct DoubleExposureEditorView<Model: CameraScreenModel>: View {
    let model: Model
    @Binding var exposurePhoto: PhotosPickerItem?
    let isLoadingPhoto: Bool

    var body: some View {
        VStack(spacing: CameraUIStyle.Editor.doubleExposureSpacing) {
            HStack {
                Text("ДВОЙНАЯ ЭКСПОЗИЦИЯ")
                    .font(CameraUIStyle.Typography.section)
                Spacer()
                Button("Готово") { model.exposureControlsVisible = false }
            }
            .padding(.top, CameraUIStyle.Editor.doubleExposureTopInset)
            ScrollView {
                VStack(alignment: .leading, spacing: CameraUIStyle.Editor.doubleExposureSpacing) {
                    Text(model.hasExposureFirst ? "Первый кадр готов. Следующий спуск сохранит композицию."
                         : "Снимите первый кадр или выберите его из Фото. Затем снимите второй.")
                        .font(CameraUIStyle.Typography.body).foregroundStyle(CameraUIStyle.Palette.secondary)
                    Picker("Смешивание", selection: Binding(get: { model.exposureSettings.mode }, set: { value in
                        model.updateExposureSettings { $0.mode = value }
                    })) {
                        ForEach(ExposureBlendMode.allCases) { mode in Text(mode.label).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    editorSlider("Сила наложения, %", value: model.exposureSettings.safeStrength, range: 0...100) { value in
                        model.updateExposureSettings { $0.strength = value }
                    }
                    editorSlider("Яркость первого", value: model.exposureSettings.firstBrightness, range: -3...3) { value in
                        model.updateExposureSettings { $0.firstBrightness = value }
                    }
                    editorSlider("Яркость второго", value: model.exposureSettings.secondBrightness, range: -3...3) { value in
                        model.updateExposureSettings { $0.secondBrightness = value }
                    }
                    if model.hasExposureFirst {
                        Button("Отменить пару", role: .destructive) { model.cancelExposurePair() }
                            .disabled(model.isCapturing || model.isPreparingExposure)
                    } else if model.exposureEnabled {
                        Group {
                            if let chooseSample = model.samplePhotoAction {
                                Button("Первый кадр из Фото", action: chooseSample)
                            } else {
                                PhotosPicker("Первый кадр из Фото", selection: $exposurePhoto, matching: .images)
                            }
                        }
                            .disabled(model.isCapturing || model.isPreparingExposure || isLoadingPhoto)
                    }
                    if !model.exposureFailures.isEmpty {
                        Divider()
                        Text("НЕСОХРАНЁННЫЕ")
                            .font(CameraUIStyle.Typography.section)
                        ForEach(model.exposureFailures) { record in
                            VStack(alignment: .leading, spacing: CameraUIStyle.Editor.retrySpacing) {
                                Text(record.lastError ?? "Не удалось записать композицию.")
                                    .font(CameraUIStyle.Typography.warning).foregroundStyle(CameraUIStyle.Palette.warning)
                                Button(record.secondBytes > 0 ? "Повторить сохранение композиции" : "Повторить запись оригинала") {
                                    model.retryExposure(record.id)
                                }
                                .disabled(model.isCapturing || model.isPreparingExposure || model.isSaveQueueFull)
                                if record.canDiscard {
                                    Button(record.stage == .abandoned ? "Удалить черновик оригинала" : "Отменить композицию",
                                           role: .destructive) { model.discardExposureFailure(record.id) }
                                        .disabled(model.isPreparingExposure)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, CameraUIStyle.Editor.contentBottomInset)
            }
        }
        .padding(.horizontal, CameraUIStyle.Editor.sideInset)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .background(CameraUIStyle.Palette.panel)
    }
}

#if DEBUG
#Preview("Двойная экспозиция") {
    CameraDesignPreview(.doubleExposure)
}
#endif

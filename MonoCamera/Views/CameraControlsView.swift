import SwiftUI
import PhotosUI

struct CameraControlsView<Model: CameraScreenModel>: View {
    @ObservedObject var model: Model
    @Binding var exposurePhoto: PhotosPickerItem?
    let isLoadingPhoto: Bool

    var body: some View {
        VStack(spacing: 0) {
            captureModeControl
            HStack {
                profileMenu
                Spacer()
                if !model.exposureFailures.isEmpty {
                    Button("Повторить: \(model.exposureFailures.count)") { model.exposureControlsVisible = true }
                        .font(CameraUIStyle.Typography.caption)
                        .foregroundStyle(CameraUIStyle.Palette.warning)
                }
                if model.pendingPhotoCount > 0 {
                    Text(model.isSaveQueueFull ? "Очередь заполнена" : "Сохранение: \(model.pendingPhotoCount)")
                        .font(CameraUIStyle.Typography.queue)
                        .foregroundStyle(CameraUIStyle.Palette.secondary)
                }
            }
            .padding(.horizontal, CameraUIStyle.Camera.sideInset)
            .frame(height: CameraUIStyle.Camera.profileRowHeight)
            exposureControl
            HStack {
                Button { model.toggleEditor() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(CameraUIStyle.Typography.editorIcon)
                        .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
                }
                Spacer()
                Button { model.shutter() } label: {
                    Circle().fill(CameraUIStyle.Palette.foreground)
                        .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
                        .overlay(Circle().stroke(CameraUIStyle.Palette.foreground, lineWidth: CameraUIStyle.Camera.shutterRingWidth)
                            .frame(width: CameraUIStyle.Camera.shutterRingSize, height: CameraUIStyle.Camera.shutterRingSize))
                }
                .disabled(!model.canShutter || isLoadingPhoto)
                .opacity(model.canShutter && !isLoadingPhoto ? 1 : CameraUIStyle.Camera.disabledShutterOpacity)
                .accessibilityLabel("Снять фото")
                Spacer()
                cameraMenu
            }
            .foregroundStyle(CameraUIStyle.Palette.foreground)
            .padding(.horizontal, CameraUIStyle.Camera.shutterRowInset)
            .frame(height: CameraUIStyle.Camera.shutterRowHeight)
        }
    }

    private var captureModeControl: some View {
        HStack(spacing: CameraUIStyle.Camera.modeSpacing) {
            Menu {
                Button("Обычная съёмка", systemImage: "camera") { model.setExposureEnabled(false) }
                Button("Двойная экспозиция", systemImage: "square.on.square") { model.setExposureEnabled(true) }
            } label: {
                HStack(spacing: CameraUIStyle.Camera.modeLabelSpacing) {
                    Image(systemName: model.exposureEnabled ? "square.on.square" : "camera")
                    Text(model.exposureEnabled ? "Двойная" : "Фото")
                    Image(systemName: "chevron.down").font(CameraUIStyle.Typography.modeChevron)
                }
            }
            .disabled(model.isCapturing || model.isPreparingExposure || isLoadingPhoto)
            Spacer(minLength: 0)
            if model.exposureEnabled {
                Text(model.hasExposureFirst ? "Кадр 2/2" : "Кадр 1/2")
                    .foregroundStyle(CameraUIStyle.Palette.frameCounter)
                if !model.hasExposureFirst {
                    Group {
                        if let chooseSample = model.samplePhotoAction {
                            Button(action: chooseSample) { photoIcon }
                        } else {
                            PhotosPicker(selection: $exposurePhoto, matching: .images) { photoIcon }
                        }
                    }
                    .accessibilityLabel("Первый кадр из Фото")
                    .disabled(model.isCapturing || model.isPreparingExposure || isLoadingPhoto)
                }
                Button { model.exposureControlsVisible = true } label: {
                    Image(systemName: "circle.lefthalf.filled").frame(width: CameraUIStyle.Camera.modeRowHeight, height: CameraUIStyle.Camera.modeRowHeight)
                }
                .accessibilityLabel("Настроить двойную экспозицию")
            }
            if isLoadingPhoto || model.isPreparingExposure { ProgressView().tint(CameraUIStyle.Palette.foreground) }
            flashControl
        }
        .font(CameraUIStyle.Typography.captureMode)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .frame(height: CameraUIStyle.Camera.modeRowHeight)
    }

    private var flashControl: some View {
        let enabled = model.flashSupported && model.flashEnabled
        return Button { model.toggleFlash() } label: {
            Image(systemName: enabled ? "bolt.fill" : "bolt.slash")
                .foregroundStyle(enabled ? CameraUIStyle.Palette.flash : CameraUIStyle.Palette.foreground)
                .frame(width: CameraUIStyle.Camera.modeRowHeight, height: CameraUIStyle.Camera.modeRowHeight)
                .contentShape(Rectangle())
        }
        .disabled(!model.flashSupported || !model.cameraReady || model.isCapturing || model.isSwitchingLens)
        .accessibilityLabel("Вспышка")
        .accessibilityValue(model.flashSupported ? (enabled ? "Включена" : "Выключена") : "Недоступна")
    }

    private var photoIcon: some View {
        Image(systemName: "photo")
            .frame(width: CameraUIStyle.Camera.modeRowHeight, height: CameraUIStyle.Camera.modeRowHeight)
    }

    private var profileMenu: some View {
        Menu {
            ForEach(model.presets) { preset in
                Button { model.select(preset.number) } label: {
                    if model.selectedNumber == preset.number {
                        Label(preset.label, systemImage: "checkmark")
                    } else {
                        Text(preset.label)
                    }
                }
            }
            Divider()
            if model.presets.count < 9 {
                Button("Создать профиль", systemImage: "plus") { model.createPreset() }
                Menu("Изменить номер") {
                    ForEach(model.presets.filter { $0.number != 0 }) { preset in
                        Menu(preset.label) {
                            ForEach((1...8).filter { candidate in
                                !model.presets.contains(where: { $0.number == candidate })
                            }, id: \.self) { number in
                                Button(String(number)) { model.rename(preset.number, to: number) }
                            }
                        }
                    }
                }
            }
            if model.presets.contains(where: { $0.number != 0 }) {
                Menu("Удалить профиль") {
                    ForEach(model.presets.filter { $0.number != 0 }) { preset in
                        Button(role: .destructive) { model.delete(preset.number) } label: {
                            Text(preset.label)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: CameraUIStyle.Camera.profileLabelSpacing) {
                Text(model.presets.first(where: { $0.number == model.selectedNumber })?.label ?? "AA")
                Image(systemName: "chevron.down").font(CameraUIStyle.Typography.profileChevron)
            }
            .font(CameraUIStyle.Typography.profile)
            .foregroundStyle(CameraUIStyle.Palette.foreground)
            .padding(.horizontal, CameraUIStyle.Camera.profileHorizontalPadding)
            .padding(.vertical, CameraUIStyle.Camera.profileVerticalPadding)
            .background(CameraUIStyle.Palette.controlBackground, in: CameraUIStyle.Camera.pillShape)
        }
        .accessibilityLabel("Выбрать профиль")
    }

    private var exposureControl: some View {
        HStack(spacing: CameraUIStyle.Camera.exposureSpacing) {
            Text("EV")
            Slider(value: Binding(get: { model.exposureBias }, set: { model.updateExposure($0) }),
                   in: model.exposureRange)
                .tint(CameraUIStyle.Palette.foreground)
                .disabled(!model.cameraReady || model.isSwitchingLens)
            Text(String(format: "%+.1f", model.exposureBias))
                .frame(width: CameraUIStyle.Camera.exposureValueWidth, alignment: .trailing)
        }
        .font(CameraUIStyle.Typography.exposure)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.exposureInnerInset)
        .frame(height: CameraUIStyle.Camera.exposureHeight)
        .background(CameraUIStyle.Palette.controlBackground, in: CameraUIStyle.Camera.pillShape)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .padding(.bottom, CameraUIStyle.Camera.exposureBottomInset)
    }

    private var cameraMenu: some View {
        Menu {
            ForEach(model.availableLenses) { lens in
                Button { model.selectLens(lens) } label: {
                    if model.selectedLens == lens {
                        Label("\(lens.label) \(lens.name)", systemImage: "checkmark")
                    } else {
                        Text("\(lens.label) \(lens.name)")
                    }
                }
            }
        } label: {
            HStack(spacing: CameraUIStyle.Camera.lensLabelSpacing) {
                Text(model.selectedLens.label)
                Image(systemName: "chevron.down").font(CameraUIStyle.Typography.lensChevron)
            }
            .font(CameraUIStyle.Typography.lens)
            .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
        }
        .disabled(!model.cameraReady || model.isCapturing || model.isSwitchingLens)
        .accessibilityLabel("Выбрать камеру")
    }
}

#if DEBUG
#Preview("Панель камеры") {
    CameraControlsView(model: CameraDesignModel(scene: .doubleExposure),
                       exposurePhoto: .constant(nil), isLoadingPhoto: false)
        .background(CameraUIStyle.Palette.background)
        .preferredColorScheme(.dark)
}
#endif

import SwiftUI
import PhotosUI

struct CameraControlsView<Model: CameraScreenModel>: View {
    @ObservedObject var model: Model
    @Binding var exposurePhoto: PhotosPickerItem?
    let isLoadingPhoto: Bool
    @State private var profileToRename: FilterPreset?
    @State private var showsPrivacyPolicy = false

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
                if model.isWaitingForShutter {
                    Text("Задержка спуска")
                        .font(CameraUIStyle.Typography.queue)
                        .foregroundStyle(CameraUIStyle.Palette.secondary)
                } else if model.pendingPhotoCount > 0 {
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
        .sheet(item: $profileToRename) { preset in
            ProfileNameEditor(name: preset.name ?? "") { name in
                model.setProfileName(name, for: preset.number)
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showsPrivacyPolicy) {
            PrivacyPolicyView()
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
        let enabled = model.flashSupported && model.shootingSettings.flashEnabled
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
        let userProfiles = model.presets.filter { $0.number != 0 }
        return Menu {
            ForEach(model.presets) { preset in
                Button { model.select(preset.number) } label: {
                    if model.selectedNumber == preset.number {
                        Label(profileMenuLabel(for: preset), systemImage: "checkmark")
                    } else {
                        Text(profileMenuLabel(for: preset))
                    }
                }
            }
            Divider()
            if model.presets.count < 9 {
                Button("Создать профиль", systemImage: "plus") { model.createPreset() }
                Menu("Изменить номер") {
                    ForEach(userProfiles) { preset in
                        Menu(profileMenuLabel(for: preset)) {
                            ForEach((1...8).filter { candidate in
                                !model.presets.contains(where: { $0.number == candidate })
                            }, id: \.self) { number in
                                Button(String(number)) { model.rename(preset.number, to: number) }
                            }
                        }
                    }
                }
            }
            if !userProfiles.isEmpty {
                Menu("Переименовать профиль") {
                    ForEach(userProfiles) { preset in
                        Button(profileMenuLabel(for: preset)) { profileToRename = preset }
                    }
                }
                Menu("Удалить профиль") {
                    ForEach(userProfiles) { preset in
                        Button(role: .destructive) { model.delete(preset.number) } label: {
                            Text(profileMenuLabel(for: preset))
                        }
                    }
                }
            }
            Divider()
            Button("Политика конфиденциальности", systemImage: "hand.raised") {
                showsPrivacyPolicy = true
            }
        } label: {
            HStack(spacing: CameraUIStyle.Camera.profileLabelSpacing) {
                Text(model.selectedProfileLabel)
                Image(systemName: "chevron.down").font(CameraUIStyle.Typography.profileChevron)
            }
            .font(CameraUIStyle.Typography.profile)
            .foregroundStyle(CameraUIStyle.Palette.foreground)
            .padding(.horizontal, CameraUIStyle.Camera.profileHorizontalPadding)
            .padding(.vertical, CameraUIStyle.Camera.profileVerticalPadding)
            .background(CameraUIStyle.Palette.controlBackground, in: CameraUIStyle.Camera.pillShape)
        }
        .accessibilityLabel("Выбрать профиль")
        .accessibilityValue(model.selectedProfileLabel)
    }

    private func profileMenuLabel(for preset: FilterPreset) -> String {
        guard preset.name != nil, model.presets.contains(where: {
            $0.number != preset.number && $0.label == preset.label
        }) else { return preset.label }
        return "\(preset.label) · \(preset.number)"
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
        let selected = model.availableLenses.first { $0.lens == model.selectedLens } ?? .wide
        return Menu {
            ForEach(model.availableLenses) { option in
                Button { model.selectLens(option.lens) } label: {
                    if selected.id == option.id {
                        Label(option.menuLabel, systemImage: "checkmark")
                    } else {
                        Text(option.menuLabel)
                    }
                }
            }
        } label: {
            HStack(spacing: CameraUIStyle.Camera.lensLabelSpacing) {
                Text(selected.buttonLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(CameraUIStyle.Camera.lensLabelMinimumScale)
                Image(systemName: "chevron.down").font(CameraUIStyle.Typography.lensChevron)
            }
            .font(CameraUIStyle.Typography.lens)
            .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
        }
        .disabled(!model.cameraReady || model.isCapturing || model.isSwitchingLens)
        .accessibilityLabel("Выбрать камеру")
        .accessibilityValue(selected.menuLabel)
    }
}

private struct ProfileNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    let onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Название профиля", text: $name)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    Text("До \(FilterPreset.maxNameLength) букв. Пустое поле вернёт номер профиля.")
                }
            }
            .navigationTitle("Название профиля")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить", action: save)
                        .disabled(FilterPreset.normalizedName(name) == nil)
                }
            }
        }
    }

    private func save() {
        guard let normalized = FilterPreset.normalizedName(name) else { return }
        onSave(normalized)
        dismiss()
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

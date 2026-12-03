import AVKit
import SwiftUI
import PhotosUI

struct CameraControlsView<Model: CameraScreenModel>: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: Model
    @Binding var exposurePhoto: PhotosPickerItem?
    let isLoadingPhoto: Bool
    var onCameraControlAvailabilityChange: ((Bool) -> Void)? = nil
    @State private var profileToRename: FilterPreset?
    @State private var showsPrivacyPolicy = false
    @State private var showsPhotoPicker = false
    @State private var showsLUTLibrary = false

    private var usingDrawSettings: Bool { model.drawSummary != nil || model.isApplyingDraw }
    private var isMainCameraVisible: Bool {
        !isLoadingPhoto && !showsPhotoPicker && !model.editorVisible && !model.exposureControlsVisible
            && !model.showsError && !showsPrivacyPolicy && !showsLUTLibrary && profileToRename == nil
    }
    private var cameraControlAvailable: Bool {
        scenePhase == .active && isMainCameraVisible && !usingDrawSettings
            && model.cameraReady && !model.isSwitchingLens
            && model.exposureRange.lowerBound < model.exposureRange.upperBound
    }

    var body: some View {
        VStack(spacing: 0) {
            captureModeControl
            HStack {
                if !usingDrawSettings { profileMenu }
                if model.drawEnabled { drawButton }
                Spacer()
                if !usingDrawSettings && !model.exposureFailures.isEmpty {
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
            if usingDrawSettings {
                drawSettings
            } else {
                exposureControl
            }
            HStack {
                Button { model.toggleEditor() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(CameraUIStyle.Typography.editorIcon)
                        .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
                }
                .disabled(usingDrawSettings)
                .opacity(usingDrawSettings ? CameraUIStyle.Camera.disabledShutterOpacity : 1)
                .accessibilityLabel("Редактор профиля")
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
                .background {
                    VolumeButtonShutter(isEnabled: model.canShutter && isMainCameraVisible,
                                        shutter: model.shutter)
                }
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
        .sheet(isPresented: $showsLUTLibrary) {
            LUTLibraryView(model: model)
        }
        .onChange(of: cameraControlAvailable, initial: true) { _, available in
            onCameraControlAvailabilityChange?(available)
        }
        .onDisappear { onCameraControlAvailabilityChange?(false) }
    }

    private var captureModeControl: some View {
        HStack(spacing: CameraUIStyle.Camera.modeSpacing) {
            Menu {
                if !usingDrawSettings {
                    Button("Обычная съёмка", systemImage: "camera") { model.setExposureEnabled(false) }
                    Button("Двойная экспозиция", systemImage: "square.on.square") { model.setExposureEnabled(true) }
                }
                Section("Настройки камеры") {
                    Button("Библиотека LUT", systemImage: "square.stack") { showsLUTLibrary = true }
                    Toggle("Жребий", isOn: Binding(get: { model.drawEnabled }, set: model.setDrawEnabled))
                        .disabled(model.isApplyingDraw || model.isCapturing)
                }
            } label: {
                HStack(spacing: CameraUIStyle.Camera.modeLabelSpacing) {
                    if usingDrawSettings {
                        Image(systemName: "dice")
                        Text("Жребий")
                    } else {
                        Image(systemName: model.exposureEnabled ? "square.on.square" : "camera")
                        Text(model.exposureEnabled ? "Двойная" : "Фото")
                    }
                    Image(systemName: "chevron.down").font(CameraUIStyle.Typography.modeChevron)
                }
            }
            .disabled(model.isCapturing || model.isPreparingExposure || isLoadingPhoto)
            .accessibilityIdentifier("captureModeMenu")
            Spacer(minLength: 0)
            if model.exposureEnabled && !usingDrawSettings {
                Text(model.hasExposureFirst ? "Кадр 2/2" : "Кадр 1/2")
                    .foregroundStyle(CameraUIStyle.Palette.frameCounter)
                if !model.hasExposureFirst {
                    Group {
                        if let chooseSample = model.samplePhotoAction {
                            Button(action: chooseSample) { photoIcon }
                        } else {
                            Button { showsPhotoPicker = true } label: { photoIcon }
                                .photosPicker(isPresented: $showsPhotoPicker, selection: $exposurePhoto, matching: .images)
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
            if !usingDrawSettings { flashControl }
        }
        .font(CameraUIStyle.Typography.captureMode)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .frame(height: CameraUIStyle.Camera.modeRowHeight)
    }

    private var drawButton: some View {
        let actionTitle = model.canResumeDraw ? "Продолжить жребий" : "Бросить жребий"
        return Button(action: model.rollDraw) {
            Label(model.drawAwaitingShot ? "Сначала снимите кадр" : actionTitle,
                  systemImage: model.drawAwaitingShot ? "lock" : "dice")
                .font(CameraUIStyle.Typography.captureMode)
                .padding(.horizontal, CameraUIStyle.Camera.profileHorizontalPadding)
                .frame(minHeight: CameraUIStyle.Camera.profileRowHeight)
                .contentShape(Rectangle())
        }
        .foregroundStyle(model.canRollDraw ? CameraUIStyle.Palette.foreground : CameraUIStyle.Palette.secondary)
        .disabled(!model.canRollDraw || isLoadingPhoto)
    }

    private var drawSettings: some View {
        Group {
            if model.isApplyingDraw {
                HStack {
                    ProgressView().tint(CameraUIStyle.Palette.foreground)
                    Text("Применяем настройки…")
                }
            } else if let summary = model.drawSummary {
                Text(summary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Настройки жребия: \(summary)")
            }
        }
        .font(CameraUIStyle.Typography.exposure)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .frame(maxWidth: .infinity, minHeight: CameraUIStyle.Camera.exposureHeight, alignment: .leading)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .padding(.bottom, CameraUIStyle.Camera.exposureBottomInset)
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
        .disabled(usingDrawSettings || !model.cameraReady || model.isCapturing || model.isSwitchingLens)
        .opacity(usingDrawSettings ? CameraUIStyle.Camera.disabledShutterOpacity : 1)
        .accessibilityLabel("Выбрать камеру")
        .accessibilityValue(selected.menuLabel)
    }
}

// Attach to the visible shutter so camera controls and hardware buttons share the capture path.
struct VolumeButtonShutter: View {
    @Environment(\.scenePhase) private var scenePhase
    let isEnabled: Bool
    let shutter: () -> Void

    var body: some View {
        if #available(iOS 17.2, *), isEnabled, scenePhase == .active {
            CaptureButtonInteraction(shutter: shutter)
                .accessibilityHidden(true)
        }
    }
}

@available(iOS 17.2, *)
private struct CaptureButtonInteraction: UIViewRepresentable {
    let shutter: () -> Void

    final class CaptureView: UIView {
        var shutter: (() -> Void)?
    }

    func makeUIView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.addInteraction(AVCaptureEventInteraction { [weak view] event in
            guard event.phase == .ended else { return }
            view?.shutter?()
        })
        return view
    }

    func updateUIView(_ view: CaptureView, context: Context) {
        view.shutter = shutter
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

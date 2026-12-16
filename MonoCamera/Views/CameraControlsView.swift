import AVKit
import SwiftUI

struct CameraControlsView<Model: CameraScreenModel>: View {
    private enum SettingsDestination {
        case editor, doubleExposure, lutLibrary, rename(FilterPreset)
    }

    @Environment(\.scenePhase) private var scenePhase
    let model: Model
    let isLoadingPhoto: Bool
    @Binding var inputs: CameraInputConnections
    @Binding var keyboardLayout: MicroKeyboardLayout
    var onCameraControlAvailabilityChange: ((Bool) -> Void)? = nil
    @State private var showsSettings = false
    @State private var settingsDestination: SettingsDestination?
    @State private var profileToRename: FilterPreset?
    @State private var showsLUTLibrary = false
    @State private var isEditingExposure = false

    private var showsSlitControls: Bool { model.usesSlitCapture || model.slitReviewMessage != nil || model.slitPhase.locksCamera }
    private var shutterAvailable: Bool {
        model.canShutter && !isLoadingPhoto && !isEditingExposure
    }
    private var isMainCameraVisible: Bool {
        !isLoadingPhoto && !showsSettings && settingsDestination == nil && !model.editorVisible && !model.exposureControlsVisible
            && !model.showsError && !showsLUTLibrary && profileToRename == nil
    }
    private var externalCameraInputAvailable: Bool {
        scenePhase == .active && isMainCameraVisible && model.slitReviewMessage == nil
    }
    private var cameraControlAvailable: Bool {
        scenePhase == .active && isMainCameraVisible && !model.usingDrawSettings
            && model.cameraReady && !model.isSwitchingLens && !model.slitPhase.locksCamera
            && model.exposureRange.lowerBound < model.exposureRange.upperBound
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = model.rawStatusMessage {
                Text(message)
                    .font(CameraUIStyle.Typography.caption)
                    .foregroundStyle(CameraUIStyle.Palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CameraUIStyle.Camera.sideInset)
            }
            if showsSlitControls {
                SlitControls(model: model, isEditingExposure: $isEditingExposure)
            } else {
                CaptureStatus(model: model, isLoadingPhoto: isLoadingPhoto, isEditingExposure: isEditingExposure)
                if model.usingDrawSettings { drawSettings }
                ExposureControl(model: model, isEditingExposure: $isEditingExposure)
            }
            ShutterRow(model: model, inputs: inputs, showsSettings: $showsSettings,
                       isMainCameraVisible: isMainCameraVisible, blocked: isLoadingPhoto || isEditingExposure)
        }
        .background {
            CameraKeyboardInput(isEnabled: externalCameraInputAvailable, cameraReady: model.cameraReady,
                                layout: keyboardLayout,
                                isConnected: $inputs.keyboard, perform: performCameraButton)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            CameraGamepadInput(isEnabled: externalCameraInputAvailable, isConnected: $inputs.gamepad,
                               perform: performCameraButton)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsSettings, onDismiss: presentSettingsDestination) {
            settingsPanel
                .cameraPanel(.settings)
        }
        .sheet(item: $profileToRename) { preset in
            ProfileNameEditor(name: preset.name ?? "") { name in
                model.setProfileName(name, for: preset.number)
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $showsLUTLibrary) {
            LUTLibraryView(model: model).cameraPanel(.library)
        }
        .onChange(of: cameraControlAvailable, initial: true) { _, available in
            onCameraControlAvailabilityChange?(available)
        }
        .onDisappear { onCameraControlAvailabilityChange?(false) }
    }

    private func performCameraButton(_ button: CameraButton) -> Bool {
        guard externalCameraInputAvailable else { return false }
        switch button {
        case .shutter:
            guard shutterAvailable else { return false }
            model.shutter()
        case .exposureUp, .exposureDown:
            guard model.canAdjustExposure, !isEditingExposure else { return false }
            let adjustment: Float = button == .exposureUp ? 0.1 : -0.1
            let range = model.exposureRange
            let bias = min(range.upperBound, max(range.lowerBound, model.exposureBias + adjustment))
            guard bias != model.exposureBias else { return false }
            model.updateExposure(bias)
        case .zoomIn, .zoomOut:
            let lenses = model.availableLenses
            guard model.lensSelectionAvailable, let current = lenses.firstIndex(where: { $0.id == model.selectedLens }) else {
                return false
            }
            let next = current + (button == .zoomIn ? 1 : -1)
            guard lenses.indices.contains(next) else { return false }
            model.selectLens(lenses[next].id)
        case .slitFaster, .slitSlower:
            guard model.slitPhase.allowsSpeedAdjustment else { return false }
            if model.captureMode == .slitScan {
                let speed = model.slitScanSpeed.stepped(faster: button == .slitFaster)
                guard speed != model.slitScanSpeed else { return false }
                model.setSlitScanSpeed(speed)
                return true
            }
            guard model.captureMode == .rollingShutter else { return false }
            let step = RollingShutterSpeed.adjustmentStep
            let speed = RollingShutterSpeed.clamped(model.rollingShutterSpeed + (button == .slitFaster ? step : -step))
            guard speed != model.rollingShutterSpeed else { return false }
            model.setRollingShutterSpeed(speed)
        }
        return true
    }

    private var settingsPanel: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        modeSettings
                    } label: {
                        LabeledContent {
                            Text(model.usingDrawSettings ? "Жребий" : model.captureMode.title)
                        } label: {
                            Label("Режим съёмки", systemImage: "camera")
                        }
                    }
                    .accessibilityIdentifier("captureModeMenu")
                    NavigationLink {
                        profileSettings
                    } label: {
                        LabeledContent {
                            Text(model.selectedProfileLabel)
                        } label: {
                            Label("Профиль", systemImage: "square.stack")
                        }
                    }
                    .disabled(model.usingDrawSettings)
                    Button("Редактор профиля", systemImage: "slider.horizontal.3") { openFromSettings(.editor) }
                        .disabled(model.usingDrawSettings)
                }
                Section {
                    NavigationLink {
                        shootingPreferences
                    } label: {
                        Label("Настройки съёмки", systemImage: "slider.horizontal.2.square")
                    }
                    Button("Библиотека LUT", systemImage: "books.vertical") { openFromSettings(.lutLibrary) }
                }
                Section {
                    NavigationLink {
                        aboutApp
                    } label: {
                        Label("О приложении", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsSettings = false } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть настройки")
                }
            }
        }
        .tint(CameraUIStyle.Palette.foreground)
        .preferredColorScheme(.dark)
    }

    private var modeSettings: some View {
        List {
            Picker("Режим съёмки", selection: Binding(get: { model.captureMode }, set: model.setCaptureMode)) {
                ForEach(CameraCaptureMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                        .disabled(model.usingDrawSettings && mode != model.captureMode && !mode.usesSlitCapture)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(!model.canChangeCaptureMode || isLoadingPhoto)
            if model.exposureEnabled && !model.usingDrawSettings {
                Section {
                    Button("Настройки наложения", systemImage: "circle.lefthalf.filled") {
                        openFromSettings(.doubleExposure)
                    }
                    .disabled(model.isCapturing || model.isPreparingExposure || isLoadingPhoto)
                }
            } else if model.captureMode == .slitScan {
                Section {
                    Picker("Частота кадров", selection: Binding(get: { model.slitFrameRate }, set: model.setSlitFrameRate)) {
                        ForEach(model.supportedSlitFrameRates) { rate in
                            Text(rate.title).tag(rate)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .disabled(!model.cameraReady || model.isCapturing || model.isSwitchingLens)
                    SlitSpeedPicker(model: model)
                        .pickerStyle(.menu)
                } footer: {
                    let density = Double(model.slitFrameRate.pixelsPerSecond) * model.slitScanSpeed.rawValue
                    Text("Развёртка даёт \(density.formatted()) пикс./с по горизонтали. Чем выше скорость, тем шире движущиеся объекты.")
                }
            } else if model.captureMode == .rollingShutter {
                Section {
                    NavigationLink {
                        rollingShutterSettings
                    } label: {
                        LabeledContent("Время развёртки", value: rollingShutterDurationLabel)
                    }
                    .disabled(model.isCapturing)
                }
            }
        }
        .navigationTitle("Режим съёмки")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var rollingShutterDurationLabel: String {
        model.rollingShutterDuration.formatted(.number.precision(.fractionLength(0...1))) + " с"
    }

    private var rollingShutterSettings: some View {
        let duration = Binding(get: { model.rollingShutterDuration }, set: model.setRollingShutterDuration)
        return Form {
            Stepper(value: duration, in: RollingShutterTiming.range, step: 0.5) {
                LabeledContent("Длительность при 1×", value: rollingShutterDurationLabel)
            }
            Slider(value: duration, in: RollingShutterTiming.range, step: 0.5) {
                Text("Время развёртки")
            }
            .accessibilityValue(rollingShutterDurationLabel)
        }
        .navigationTitle("Время развёртки")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var shootingPreferences: some View {
        List {
            Section {
                Toggle("RAW", isOn: Binding(get: { model.rawEnabled }, set: model.setRawEnabled))
                    .disabled(model.usesSlitCapture)
                Toggle("Жребий", isOn: Binding(get: { model.drawEnabled }, set: model.setDrawEnabled))
                    .disabled(model.usesSlitCapture || model.isApplyingDraw || model.isCapturing || isEditingExposure)
                Toggle("Автомакро", isOn: Binding(get: { model.autoMacroEnabled }, set: model.setAutoMacroEnabled))
                    .disabled((!model.autoMacroSupported && !model.autoMacroEnabled)
                              || model.isCapturing || model.isSwitchingLens)
            }
            .toggleStyle(MonochromeToggleStyle())
            Section {
                MicroKeyboardSettingsRow(isConnected: $inputs.keyboard, layout: $keyboardLayout)
                CameraConnectionRow(title: "Геймпад", systemImage: "gamecontroller", isConnected: $inputs.gamepad,
                                    connectedTitle: "Подключён", disconnectedTitle: "Не подключён")
            } footer: {
                if inputs.hasExternalInput {
                    Text("Пока подключена клавиатура или геймпад, спуск кнопками громкости и полным нажатием Camera Control отключён.")
                }
            }
        }
        .navigationTitle("Настройки съёмки")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var aboutApp: some View {
        Group {
            if let profile = ProvisioningProfile.installed {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    aboutAppList(countdown: profile.countdown(at: .now))
                }
            } else {
                aboutAppList(countdown: nil)
            }
        }
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func aboutAppList(countdown: String?) -> some View {
        List {
            if let countdown {
                Section("Профиль подписи") {
                    Text(countdown)
                }
            }
            Section {
                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    Label("Политика конфиденциальности", systemImage: "hand.raised")
                }
            }
        }
    }

    private func openFromSettings(_ destination: SettingsDestination) {
        settingsDestination = destination
        showsSettings = false
    }

    private func presentSettingsDestination() {
        switch settingsDestination {
        case .editor: model.toggleEditor()
        case .doubleExposure: model.exposureControlsVisible = true
        case .lutLibrary: showsLUTLibrary = true
        case .rename(let preset): profileToRename = preset
        case nil: break
        }
        settingsDestination = nil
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .padding(.bottom, CameraUIStyle.Camera.exposureBottomInset)
    }

    private var profileSettings: some View {
        List {
            Section {
                ForEach(model.presets) { preset in
                    Button { model.select(preset.number) } label: {
                        HStack {
                            Text(profileMenuLabel(for: preset))
                            Spacer()
                            if model.selectedNumber == preset.number { Image(systemName: "checkmark") }
                        }
                    }
                    .accessibilityAddTraits(model.selectedNumber == preset.number ? .isSelected : [])
                }
            }
            Section {
                NavigationLink("Управление профилями") { profileManagement }
            }
        }
        .navigationTitle("Профиль")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var profileManagement: some View {
        let userProfiles = model.presets.filter { $0.number != 0 }
        return List {
            if model.presets.count < 9 {
                Button("Создать профиль", systemImage: "plus") { model.createPreset() }
                if !userProfiles.isEmpty {
                    let availableNumbers = (1...8).filter { number in !model.presets.contains { $0.number == number } }
                    Menu("Изменить номер") {
                        ForEach(userProfiles) { preset in
                            Menu(profileMenuLabel(for: preset)) {
                                ForEach(availableNumbers, id: \.self) { number in
                                    Button(String(number)) { model.rename(preset.number, to: number) }
                                }
                            }
                        }
                    }
                }
            }
            if !userProfiles.isEmpty {
                Menu("Переименовать профиль") {
                    ForEach(userProfiles) { preset in
                        Button(profileMenuLabel(for: preset)) { openFromSettings(.rename(preset)) }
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
        }
        .navigationTitle("Управление профилями")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func profileMenuLabel(for preset: FilterPreset) -> String {
        guard preset.name != nil, model.presets.contains(where: {
            $0.number != preset.number && $0.label == preset.label
        }) else { return preset.label }
        return "\(preset.label) · \(preset.number)"
    }
}

private struct ShutterRow<Model: CameraScreenModel>: View {
    let model: Model
    let inputs: CameraInputConnections
    @Binding var showsSettings: Bool
    let isMainCameraVisible: Bool
    let blocked: Bool

    var body: some View {
        let shutterAvailable = model.canShutter && !blocked
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                if let profile = ProvisioningProfile.installed {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        settingsButton(warning: profile.warning(at: .now))
                    }
                } else {
                    settingsButton(warning: nil)
                }
                flashControl
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.shutter() } label: {
                ZStack {
                    Circle().strokeBorder(CameraUIStyle.Palette.foreground, lineWidth: CameraUIStyle.Camera.shutterRingWidth)
                    if model.usesSlitCapture && model.slitPhase.acceptsShutter {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(CameraUIStyle.Palette.foreground)
                            .frame(width: 27, height: 27)
                    } else {
                        Circle().fill(CameraUIStyle.Palette.foreground)
                            .frame(width: CameraUIStyle.Camera.buttonSize, height: CameraUIStyle.Camera.buttonSize)
                    }
                }
                .frame(width: CameraUIStyle.Camera.shutterRingSize, height: CameraUIStyle.Camera.shutterRingSize)
            }
            .disabled(!shutterAvailable)
            .opacity(shutterAvailable ? 1 : CameraUIStyle.Camera.disabledShutterOpacity)
            .accessibilityLabel(shutterLabel)
            .background {
                VolumeButtonShutter(isEnabled: shutterAvailable && isMainCameraVisible,
                                    inputs: inputs, shutter: model.shutter)
            }
            cameraMenu
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .frame(height: CameraUIStyle.Camera.shutterRowHeight)
    }

    private func settingsButton(warning: ProvisioningProfile.Warning?) -> some View {
        Button { showsSettings = true } label: {
            Image(systemName: "gearshape")
                .font(CameraUIStyle.Typography.settingsIcon)
                .frame(width: CameraUIStyle.Camera.quickControlSize, height: CameraUIStyle.Camera.quickControlSize)
                .overlay(alignment: .topTrailing) {
                    if let warning {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(warning == .soon ? Color.yellow : Color.red)
                            .padding(.top, 5)
                            .padding(.trailing, 4)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Настройки камеры")
        .accessibilityValue(warning == nil ? Text("") : Text("Проверьте срок действия профиля подписи"))
        .accessibilityIdentifier("cameraSettings")
        .disabled(model.slitPhase.locksCamera)
    }

    private var shutterLabel: String {
        guard model.usesSlitCapture else { return "Снять фото" }
        switch model.slitPhase {
        case .waiting: return "Отменить задержку"
        case .recording: return "Остановить и сохранить"
        default: return model.captureMode == .rollingShutter ? "Начать развёртку" : "Начать щелевую съёмку"
        }
    }

    private var flashControl: some View {
        let available = model.usesSlitCapture ? model.slitTorchAvailable : model.flashSupported && !model.usingDrawSettings
        let active = model.usesSlitCapture ? model.slitTorchActive : available && model.shootingSettings.flashEnabled
        let canToggle = model.usesSlitCapture ? model.slitPhase == .idle || model.slitPhase.acceptsShutter : !model.isCapturing
        let symbol = model.usesSlitCapture ? (active ? "flashlight.on.fill" : "flashlight.off.fill")
            : (active ? "bolt.fill" : "bolt.slash")
        return Button { model.toggleFlash() } label: {
            Image(systemName: symbol)
                .foregroundStyle(active ? CameraUIStyle.Palette.flash : CameraUIStyle.Palette.foreground)
                .frame(width: CameraUIStyle.Camera.quickControlSize, height: CameraUIStyle.Camera.quickControlSize)
                .contentShape(Rectangle())
        }
        .disabled(!available || !model.cameraReady || !canToggle || model.isSwitchingLens)
        .opacity(model.usingDrawSettings ? CameraUIStyle.Camera.disabledShutterOpacity : 1)
        .accessibilityLabel(model.usesSlitCapture ? "Фонарь" : "Вспышка")
        .accessibilityValue(available ? (active ? "Включено" : "Выключено") : "Недоступно")
    }

    private var cameraMenu: some View {
        let selected = model.availableLenses.first { $0.id == model.selectedLens } ?? .wide
        return Menu {
            ForEach(model.availableLenses) { option in
                Button { model.selectLens(option.id) } label: {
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
        .disabled(!model.lensSelectionAvailable)
        .opacity(model.usingDrawSettings ? CameraUIStyle.Camera.disabledShutterOpacity : 1)
        .accessibilityLabel("Выбрать камеру")
        .accessibilityValue(selected.menuLabel)
    }
}

private struct CaptureStatus<Model: CameraScreenModel>: View {
    let model: Model
    let isLoadingPhoto: Bool
    let isEditingExposure: Bool

    var body: some View {
        let showsFrameNumber = model.exposureEnabled && !model.usingDrawSettings
        let hasFailures = !model.usingDrawSettings && !model.exposureFailures.isEmpty
        if showsFrameNumber || hasFailures || model.drawEnabled || model.isWaitingForShutter
            || model.pendingPhotoCount > 0 || isLoadingPhoto || model.isPreparingExposure {
            HStack(spacing: CameraUIStyle.Camera.modeSpacing) {
                if showsFrameNumber {
                    Text(model.hasExposureFirst ? "Кадр 2/2" : "Кадр 1/2")
                        .foregroundStyle(CameraUIStyle.Palette.frameCounter)
                }
                if model.drawEnabled { drawButton }
                Spacer(minLength: 0)
                if isLoadingPhoto || model.isPreparingExposure { ProgressView().tint(CameraUIStyle.Palette.foreground) }
                if hasFailures {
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
            .font(CameraUIStyle.Typography.captureMode)
            .foregroundStyle(CameraUIStyle.Palette.foreground)
            .padding(.horizontal, CameraUIStyle.Camera.sideInset)
            .frame(minHeight: CameraUIStyle.Camera.modeRowHeight)
        }
    }

    private var drawButton: some View {
        let actionTitle = if model.drawSummary != nil {
            "Перекинуть жребий"
        } else if model.canResumeDraw {
            "Продолжить жребий"
        } else {
            "Бросить жребий"
        }
        let enabled = model.canRollDraw && !isLoadingPhoto && !isEditingExposure
        return Button(action: model.rollDraw) {
            Label(actionTitle, systemImage: "dice")
                .font(CameraUIStyle.Typography.captureMode)
                .frame(minHeight: CameraUIStyle.Camera.quickControlSize)
                .contentShape(Rectangle())
        }
        .foregroundStyle(enabled ? CameraUIStyle.Palette.foreground : CameraUIStyle.Palette.secondary)
        .disabled(!enabled)
    }
}

private struct SlitControls<Model: CameraScreenModel>: View {
    let model: Model
    @Binding var isEditingExposure: Bool

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if model.slitPhase.locksCamera || model.slitReviewMessage != nil {
                    ScanThumbnail(model: model)
                } else {
                    ExposureControl(model: model, isEditingExposure: $isEditingExposure)
                }
            }
            .frame(height: 76)
            .frame(maxWidth: .infinity)
            if let message = model.slitReviewMessage {
                Text(message).multilineTextAlignment(.center)
                HStack(spacing: 24) {
                    Button(model.slitReviewButtonTitle, action: model.retrySlitSave)
                        .disabled(model.pendingPhotoCount > 0)
                    Button("Удалить", role: .destructive, action: model.discardSlitDraft)
                }
                .font(CameraUIStyle.Typography.body)
                .buttonStyle(.bordered)
            } else {
                HStack {
                    switch model.slitPhase {
                    case .idle:
                        if model.pendingPhotoCount > 0 {
                            Text(model.isSaveQueueFull ? "Очередь заполнена" : "Сохранение: \(model.pendingPhotoCount)")
                        } else {
                            Text(model.captureMode.title)
                        }
                    case .waiting: Text("Задержка спуска")
                    case .recording:
                        ScanTimer(display: model.scanDisplay)
                    case .finishing, .saving: Text("Сохранение…")
                    }
                    if model.slitPhase.acceptsShutter && model.slitTorchSupported && !model.slitTorchAvailable {
                        Text("Фонарь недоступен").foregroundStyle(CameraUIStyle.Palette.warning)
                    } else if let rawStatus = model.rawStatusMessage {
                        Text(rawStatus).foregroundStyle(CameraUIStyle.Palette.secondary)
                    }
                }
                .frame(minHeight: CameraUIStyle.Camera.modeRowHeight)
                if model.captureMode == .rollingShutter {
                    RollingSpeedSlider(model: model)
                } else if model.captureMode == .slitScan {
                    SlitSpeedPicker(model: model)
                        .pickerStyle(.segmented)
                        .frame(minHeight: CameraUIStyle.Camera.quickControlSize)
                }
            }
        }
        .font(CameraUIStyle.Typography.captureMode)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
    }
}

private struct ScanThumbnail<Model: CameraScreenModel>: View {
    let model: Model

    var body: some View {
        if let preview = model.slitPreview {
            Image(decorative: preview, scale: 1)
                .resizable()
                .scaledToFit()
                .accessibilityLabel("Накапливаемый снимок")
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

private struct ScanTimer: View {
    let display: SlitScanDisplay

    var body: some View {
        let seconds = display.elapsedSeconds
        Label(String(format: "%02d:%02d", seconds / 60, seconds % 60), systemImage: "record.circle")
            .monospacedDigit()
    }
}

private struct SlitSpeedPicker<Model: CameraScreenModel>: View {
    let model: Model

    var body: some View {
        Picker("Скорость развёртки", selection: Binding(get: { model.slitScanSpeed }, set: model.setSlitScanSpeed)) {
            ForEach(SlitScanSpeed.allCases) { speed in
                Text(speed.title).tag(speed)
            }
        }
        .disabled(!model.slitPhase.allowsSpeedAdjustment)
    }
}

private struct RollingSpeedSlider<Model: CameraScreenModel>: View {
    let model: Model

    var body: some View {
        let formatted = model.rollingShutterSpeed.formatted(.number.precision(.fractionLength(0...2))) + "×"
        let speed = Binding(get: { model.rollingShutterSpeed }, set: model.setRollingShutterSpeed)
        return HStack(spacing: CameraUIStyle.Camera.modeSpacing) {
            Text("Скорость щели")
                .accessibilityHidden(true)
            Slider(value: speed, in: RollingShutterSpeed.range, step: RollingShutterSpeed.adjustmentStep)
                .tint(CameraUIStyle.Palette.foreground)
                .accessibilityLabel("Скорость щели")
                .accessibilityValue(formatted)
                .disabled(!model.slitPhase.allowsSpeedAdjustment)
            Text(formatted)
                .monospacedDigit()
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(minHeight: CameraUIStyle.Camera.quickControlSize)
    }
}

private struct ExposureControl<Model: CameraScreenModel>: View {
    let model: Model
    @Binding var isEditingExposure: Bool
    @State private var editingExposureBias: Float?

    var body: some View {
        let range = model.exposureRange
        let sliderRange = range.lowerBound < range.upperBound ? range : CameraController.preferredExposureRange
        let value = editingExposureBias ?? model.exposureBias
        let bias = Binding(get: { editingExposureBias ?? model.exposureBias }, set: {
            if editingExposureBias != nil {
                editingExposureBias = $0
            } else {
                model.updateExposure($0)
            }
        })
        return HStack(spacing: CameraUIStyle.Camera.exposureSpacing) {
            Text("EV")
                .frame(width: CameraUIStyle.Camera.exposureValueWidth, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: bias, in: sliderRange, onEditingChanged: editExposure)
                .tint(CameraUIStyle.Palette.foreground)
                .disabled(!model.canAdjustExposure)
                .accessibilityLabel("EV")
            Text(String(format: "%+.1f", value))
                .frame(width: CameraUIStyle.Camera.exposureValueWidth, alignment: .trailing)
        }
        .font(CameraUIStyle.Typography.exposure)
        .foregroundStyle(CameraUIStyle.Palette.foreground)
        .padding(.horizontal, CameraUIStyle.Camera.exposureInnerInset)
        .frame(height: CameraUIStyle.Camera.exposureHeight)
        .background(CameraUIStyle.Palette.panel, in: CameraUIStyle.Camera.pillShape)
        .padding(.horizontal, CameraUIStyle.Camera.sideInset)
        .padding(.bottom, CameraUIStyle.Camera.exposureBottomInset)
        .onChange(of: model.canAdjustExposure) { _, available in
            if !available { cancelEditing() }
        }
        .onDisappear { cancelEditing() }
    }

    private func cancelEditing() {
        if editingExposureBias != nil {
            editingExposureBias = nil
            isEditingExposure = false
        }
    }

    private func editExposure(_ editing: Bool) {
        guard model.isDrawExposureManual else { return }
        if editing {
            // Apply the custom shutter speed and ISO together once the gesture ends.
            editingExposureBias = model.exposureBias
            isEditingExposure = true
        } else if let value = editingExposureBias {
            cancelEditing()
            model.updateExposure(value)
        }
    }
}

private struct MicroKeyboardSettingsRow: View {
    @Binding var isConnected: Bool
    @Binding var layout: MicroKeyboardLayout
    @State private var showsLayouts = false

    private var status: String { isConnected ? "Подключена" : "Не подключена" }

    var body: some View {
        Button { showsLayouts = true } label: {
            CameraConnectionRow(title: "Внешняя клавиатура", systemImage: "keyboard", isConnected: $isConnected,
                                connectedTitle: "Подключена", disconnectedTitle: "Не подключена")
        }
        .accessibilityLabel("Внешняя клавиатура")
        .accessibilityValue(status)
        .accessibilityHint("Выбрать раскладку кнопок Micro")
        .accessibilityIdentifier("microKeyboardStatus")
        .confirmationDialog("Раскладка 8BitDo Micro", isPresented: $showsLayouts, titleVisibility: .visible) {
            ForEach(MicroKeyboardLayout.allCases, id: \.self) { option in
                Button(option == layout ? "\(option.title) ✓" : option.title) { layout = option }
            }
        } message: {
            if !isConnected {
                Text("Подключите Micro в режиме K в настройках Bluetooth iPhone.")
            }
        }
    }
}

private struct CameraConnectionRow: View {
    let title: String
    let systemImage: String
    @Binding var isConnected: Bool
    let connectedTitle: String
    let disconnectedTitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .frame(width: 24)
            Text(title)
            Spacer(minLength: 8)
            Image(systemName: isConnected ? "checkmark.circle.fill" : "minus.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isConnected ? .green : CameraUIStyle.Palette.muted)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isConnected ? connectedTitle : disconnectedTitle)
    }
}

// Attach to the visible shutter so camera controls and hardware buttons share the capture path.
struct VolumeButtonShutter: View {
    @Environment(\.scenePhase) private var scenePhase
    let isEnabled: Bool
    let inputs: CameraInputConnections
    let shutter: () -> Void

    var body: some View {
        // Even briefly attaching the capture interaction can silence a newly connected remote.
        if #available(iOS 17.2, *), isEnabled, scenePhase == .active, inputs.allowsPhoneShutter() {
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
    CameraControlsView(model: CameraDesignModel(scene: .doubleExposure), isLoadingPhoto: false,
                       inputs: .constant(CameraInputConnections()), keyboardLayout: .constant(.factory))
        .background(CameraUIStyle.Palette.background)
        .preferredColorScheme(.dark)
}
#endif

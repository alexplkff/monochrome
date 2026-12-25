import SwiftUI
import UniformTypeIdentifiers

struct ProfileEditorView<Model: CameraScreenModel, LiveFrame: View>: View {
    @Bindable var model: Model
    @Binding var levelChannel: LevelChannel
    @Binding var levelsDisplay: ProfileLevelsDisplay
    @Binding var inputs: CameraInputConnections
    @ViewBuilder let liveFrame: () -> LiveFrame
    @State private var showsLUTLibrary = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("ПРОФИЛЬ \(model.selectedProfileLabel)")
                    .font(CameraUIStyle.Typography.section)
                Spacer()
                ProfileShutter(model: model, inputs: inputs, showsLUTLibrary: showsLUTLibrary)
                    .padding(.trailing, CameraUIStyle.Editor.headerButtonSpacing)
                Button("Cancel") { model.cancel() }
                Button("Save") { model.save() }
                    .fontWeight(CameraUIStyle.Typography.saveWeight)
                    .padding(.leading, CameraUIStyle.Editor.headerButtonSpacing)
            }
            .padding(.horizontal, CameraUIStyle.Editor.sideInset)
            .padding(.top, CameraUIStyle.Editor.profileTopInset)
            .padding(.bottom, CameraUIStyle.Editor.profileHeaderBottomInset)
            if let message = model.rawStatusMessage {
                Text(message)
                    .font(CameraUIStyle.Typography.caption)
                    .foregroundStyle(CameraUIStyle.Palette.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, CameraUIStyle.Editor.sideInset)
            }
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
                    .disabled(model.usesSlitCapture)
                    Toggle("Вспышка", isOn: $model.shootingSettings.flashEnabled)
                        .toggleStyle(MonochromeToggleStyle())
                        .font(CameraUIStyle.Typography.body)
                        .disabled(model.usesSlitCapture)
                    shutterDelayControls
                    Toggle("Подсветка светов и теней", isOn: $model.shootingSettings.clippingPreviewEnabled)
                        .toggleStyle(MonochromeToggleStyle())
                        .font(CameraUIStyle.Typography.body)
                    if !model.displayDraft.usesColorLUT {
                        FilmGrainControls(
                            settings: model.draft.grain,
                            previewEnabled: Binding(get: { model.shootingSettings.grainPreviewEnabled },
                                                    set: model.setGrainPreview),
                            onBrand: model.updateGrainBrand,
                            onISO: model.updateGrainISO,
                            onStrength: model.updateGrainStrength
                        )
                    }
                    Divider().padding(.vertical, CameraUIStyle.Editor.sectionInset)
                    lutControls
                    ProfileLevelsView(parameters: model.displayDraft, histogram: model.histogram, levelChannel: $levelChannel,
                                      display: $levelsDisplay, onUpdate: model.updateLevels, liveFrame: liveFrame)
                        .environment(\.cameraPreviewPaused, showsLUTLibrary)
                    if !model.displayDraft.usesColorLUT {
                        Divider().padding(.vertical, CameraUIStyle.Editor.sectionInset)
                        editorSlider("RED", value: model.draft.redWeight, range: 0...1) { model.updateWeight(0, value: $0) }
                        editorSlider("GREEN", value: model.draft.greenWeight, range: 0...1) { model.updateWeight(1, value: $0) }
                        editorSlider("BLUE", value: model.draft.blueWeight, range: 0...1) { model.updateWeight(2, value: $0) }
                        editorSlider("CONTRAST", value: model.draft.contrast, range: -100...100) { model.updateContrast($0) }
                    }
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
        .onChange(of: !showsLUTLibrary && levelsDisplay == .histogram && !model.displayDraft.usesColorLUT,
                  initial: true) { _, visible in
            model.setHistogramVisible(visible)
        }
        .onDisappear { model.setHistogramVisible(false) }
        .sheet(isPresented: $showsLUTLibrary) {
            LUTLibraryView(model: model, selectsForProfile: true).cameraPanel(.library)
        }
        .alert("MonoCamera", isPresented: Binding(
            get: { model.showsError && !showsLUTLibrary }, set: { model.showsError = $0 }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
        }
    }

    private var lutControls: some View {
        VStack(spacing: CameraUIStyle.Editor.sliderSpacing) {
            HStack {
                Text("LUT")
                Spacer()
                Button {
                    showsLUTLibrary = true
                } label: {
                    Label(model.draft.lut?.reference.name ?? "Вручную", systemImage: "chevron.right")
                        .lineLimit(1)
                }
                .tint(CameraUIStyle.Palette.foreground)
                .accessibilityHint("Открывает список таблиц LUT")
            }
            if let lut = model.draft.lut {
                HStack {
                    Text("Сила LUT")
                    Slider(value: Binding(get: { model.draft.lut?.amount ?? 1 },
                                          set: { model.updateLUTStrength($0 * 100) }), in: 0...1, step: 0.01) {
                        Text("Сила LUT")
                    }
                    .tint(CameraUIStyle.Palette.foreground)
                    Text("\(Int((lut.amount * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: CameraUIStyle.Editor.sliderValueWidth, alignment: .trailing)
                }
            }
        }
        .font(CameraUIStyle.Typography.body)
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

private struct ProfileShutter<Model: CameraScreenModel>: View {
    let model: Model
    let inputs: CameraInputConnections
    let showsLUTLibrary: Bool

    var body: some View {
        Button { model.shutter() } label: {
            Image(systemName: model.isWaitingForShutter ? "clock" : "camera")
        }
        .disabled(!model.canShutter)
        .accessibilityLabel("Снять фото с текущими настройками")
        .background {
            VolumeButtonShutter(isEnabled: model.canShutter && !model.showsError && !showsLUTLibrary,
                                inputs: inputs, shutter: model.shutter)
        }
    }
}

struct LUTLibraryView<Model: CameraScreenModel>: View {
    let model: Model
    var selectsForProfile = false
    @Environment(\.dismiss) private var dismiss
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportedLUT: LUTDocument?
    @State private var task: Task<Void, Never>?
    @State private var pendingRemoval: CubeLUTReference?
    @State private var errorMessage: String?

    var body: some View {
        let references = model.availableLUTs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let nameCounts = Dictionary(grouping: references, by: \.name)
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        do { try model.setLUTColorEnabled(!model.draft.usesColorLUT) }
                        catch { errorMessage = error.localizedDescription }
                    } label: {
                        Label("В цвете", systemImage: model.displayDraft.usesColorLUT ? "checkmark.circle.fill" : "circle")
                    }
                    .accessibilityValue(model.usesSlitCapture ? "Недоступно" :
                        model.displayDraft.usesColorLUT ? "Включено" : "Выключено")
                    .disabled(model.usesSlitCapture || model.draft.lut == nil || model.drawSummary != nil || model.isApplyingDraw)
                    Spacer()
                    Button("Импорт", systemImage: "folder") { showsImporter = true }
                }
                .padding(.horizontal, CameraUIStyle.Editor.sideInset)
                .padding(.vertical, CameraUIStyle.Editor.sliderSpacing)
                Divider()
                List {
                    if selectsForProfile {
                        selectionButton("Вручную", reference: nil)
                            .listRowBackground(CameraUIStyle.Palette.panel)
                    } else if references.isEmpty {
                        Text("Нет импортированных LUT")
                            .foregroundStyle(CameraUIStyle.Palette.secondary)
                            .listRowBackground(CameraUIStyle.Palette.panel)
                    }
                    ForEach(references) { reference in
                        let name = (nameCounts[reference.name]?.count ?? 0) > 1
                            ? "\(reference.name) · \(reference.id.prefix(6))" : reference.name
                        HStack {
                            if selectsForProfile {
                                selectionButton(name, reference: reference)
                            } else {
                                Text(name)
                                Spacer()
                            }
                            Button(role: .destructive) { pendingRemoval = reference } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                                    .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Удалить «\(name)»")
                        }
                        .listRowBackground(CameraUIStyle.Palette.panel)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .disabled(task != nil)
            .foregroundStyle(CameraUIStyle.Palette.foreground)
            .background(CameraUIStyle.Palette.panel)
            .navigationTitle("Библиотека LUT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selectsForProfile {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            runTask {
                                let data = try await model.exportLUT()
                                try Task.checkCancellation()
                                exportedLUT = LUTDocument(data: data)
                                showsExporter = true
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Экспорт тона")
                        .disabled(task != nil)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .tint(CameraUIStyle.Palette.foreground)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: LUTDocument.importableContentTypes) { result in
            runTask { try await model.importLUT(result.get(), selectForProfile: selectsForProfile) }
        }
        .fileExporter(isPresented: $showsExporter, document: exportedLUT, contentType: LUTDocument.contentType,
                      defaultFilename: "MonoCamera-\(model.selectedProfileLabel).cube") { result in
            exportedLUT = nil
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
        }
        .confirmationDialog("Удалить LUT из библиотеки?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { reference in
            Button("Удалить для всех профилей", role: .destructive) {
                do { try model.removeLUTs([reference.id]) }
                catch { errorMessage = error.localizedDescription }
            }
        } message: { reference in
            Text("«\(reference.name)» и её настройки будут удалены из всех профилей. Профили с этой активной LUT вернутся к ручным настройкам.")
        }
        .alert("MonoCamera", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        ), presenting: errorMessage) { _ in
            Button("OK", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .onDisappear { task?.cancel() }
    }

    private func selectionButton(_ name: String, reference: CubeLUTReference?) -> some View {
        Button {
            model.selectLUT(reference)
            dismiss()
        } label: {
            HStack {
                Text(name)
                Spacer()
                if model.draft.lut?.reference.id == reference?.id { Image(systemName: "checkmark") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func runTask(_ work: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        task = Task {
            defer { task = nil }
            do { try await work() }
            catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }
}

private struct LUTDocument: FileDocument {
    static let contentType = UTType(importedAs: "com.alexanderpolyakov.monocamera.cube-lut", conformingTo: .data)
    static var importableContentTypes: [UTType] {
        let registered = UTType.types(tag: "cube", tagClass: .filenameExtension, conformingTo: .data)
        return [contentType] + registered.filter { $0 != contentType }
    }
    static var readableContentTypes: [UTType] { [contentType] }

    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CubeLUTError.invalidFile }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

#if DEBUG
#Preview("Редактор профиля") {
    CameraDesignPreview(.profile)
}

#Preview("Редактор профиля · Live View") {
    CameraDesignPreview(.profileLive)
}

#Preview("Редактор профиля · LUT") {
    CameraDesignPreview(.profileLUT)
}
#endif

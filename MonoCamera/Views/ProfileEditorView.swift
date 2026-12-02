import SwiftUI
import UniformTypeIdentifiers

struct ProfileEditorView<Model: CameraScreenModel, LiveFrame: View>: View {
    @ObservedObject var model: Model
    @Binding var levelChannel: LevelChannel
    @Binding var levelsDisplay: ProfileLevelsDisplay
    @ViewBuilder let liveFrame: () -> LiveFrame
    @State private var showsLUTLibrary = false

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
                    lutControls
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
        .sheet(isPresented: $showsLUTLibrary) {
            ProfileLUTLibrary(model: model)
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

private struct ProfileLUTLibrary<Model: CameraScreenModel>: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @State private var showsImporter = false
    @State private var showsExporter = false
    @State private var exportedLUT: LUTDocument?
    @State private var task: Task<Void, Never>?

    var body: some View {
        let references = model.availableLUTs
        let nameCounts = Dictionary(grouping: references, by: \.name)
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Button("Импорт", systemImage: "folder") { showsImporter = true }
                    Spacer()
                    Button("Экспорт тона", systemImage: "square.and.arrow.up") {
                        runTask {
                            let data = try await model.exportLUT()
                            try Task.checkCancellation()
                            exportedLUT = LUTDocument(data: data)
                            showsExporter = true
                        }
                    }
                }
                .padding(.horizontal, CameraUIStyle.Editor.sideInset)
                .padding(.vertical, CameraUIStyle.Editor.sliderSpacing)
                Divider()
                List {
                    selectionButton("Вручную", reference: nil)
                        .listRowBackground(CameraUIStyle.Palette.panel)
                    ForEach(references) { reference in
                        let name = (nameCounts[reference.name]?.count ?? 0) > 1
                            ? "\(reference.name) · \(reference.id.prefix(6))" : reference.name
                        HStack {
                            selectionButton(name, reference: reference)
                            Button(role: .destructive) { model.removeLUT(reference) } label: {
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
            .navigationTitle("Таблицы LUT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .tint(CameraUIStyle.Palette.foreground)
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: LUTDocument.importableContentTypes) { result in
            runTask { try await model.importLUT(result.get()) }
        }
        .fileExporter(isPresented: $showsExporter, document: exportedLUT, contentType: LUTDocument.contentType,
                      defaultFilename: "MonoCamera-\(model.selectedProfileLabel).cube") { result in
            exportedLUT = nil
            if case .failure(let error) = result { model.reportImportError(error) }
        }
        .alert("MonoCamera", isPresented: $model.showsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage)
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
            catch { if !Task.isCancelled { model.reportImportError(error) } }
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

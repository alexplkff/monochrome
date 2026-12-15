import SwiftUI

enum ProfileLevelsDisplay: Hashable {
    case histogram
    case live
}

struct ProfileLevelsView<LiveFrame: View>: View {
    let parameters: FilterParameters
    let histogram: CameraHistogram
    @Binding var levelChannel: LevelChannel
    @Binding var display: ProfileLevelsDisplay
    let onUpdate: (LevelChannel, Int, Float) -> Void
    @ViewBuilder let liveFrame: () -> LiveFrame
    @State private var activeHandle: Int? = nil
    var body: some View {
        if parameters.usesColorLUT {
            previewFrame.frame(height: CameraUIStyle.Levels.displayHeight)
        } else {
            monochromeControls
        }
    }

    private var previewFrame: some View {
        liveFrame()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CameraUIStyle.Palette.background)
            .clipped()
            .accessibilityLabel(parameters.usesColorLUT ? "Живой цветной кадр" : "Живой чёрно-белый кадр")
    }

    private var monochromeControls: some View {
        VStack(spacing: CameraUIStyle.Editor.profileSpacing) {
            HStack {
                Text("УРОВНИ")
                    .font(CameraUIStyle.Typography.section)
                Spacer()
                Picker("Вид уровней", selection: $display) {
                    Text("Гистограмма").tag(ProfileLevelsDisplay.histogram)
                    Text("Live View").tag(ProfileLevelsDisplay.live)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: CameraUIStyle.Levels.displayPickerWidth)
            }
            channelPicker
            Group {
                switch display {
                case .histogram:
                    GeometryReader { geometry in
                        LevelsGraph(histogram: histogram, levelChannel: levelChannel,
                                    levels: parameters.levels(for: levelChannel))
                            .contentShape(Rectangle())
                            .gesture(graphGesture(width: geometry.size.width))
                    }
                case .live:
                    previewFrame
                }
            }
            .frame(height: CameraUIStyle.Levels.displayHeight)
            .onChange(of: display) { _, _ in activeHandle = nil }
            levelHandles
                .frame(height: CameraUIStyle.Levels.handlesHeight)
            HStack {
                Text("ЧЁРНЫЙ")
                Spacer()
                Text("СРЕДНИЙ")
                Spacer()
                Text("БЕЛЫЙ")
            }
            .font(CameraUIStyle.Typography.levelTick)
            .foregroundStyle(CameraUIStyle.Palette.muted)
        }
    }

    private var channelPicker: some View {
        HStack(spacing: CameraUIStyle.Levels.channelSpacing) {
            ForEach(LevelChannel.allCases) { channel in
                Button { levelChannel = channel } label: {
                    let color = CameraUIStyle.Palette.channel(channel)
                    let selected = levelChannel == channel
                    Circle()
                        .strokeBorder(color, lineWidth: selected ? CameraUIStyle.Levels.selectedChannelStroke : CameraUIStyle.Levels.channelStroke)
                        .background(Circle().fill(selected ? color.opacity(CameraUIStyle.Palette.channelFillOpacity) : .clear))
                        .frame(width: CameraUIStyle.Levels.channelSize, height: CameraUIStyle.Levels.channelSize)
                }
                .accessibilityLabel(channel.label)
            }
            Spacer()
        }
    }

    private func graphGesture(width: CGFloat) -> some Gesture {

        DragGesture(minimumDistance: 0)
            .onChanged { gesture in

                let levels = parameters.levels(for: levelChannel)

                let values = [
                    levels.black,
                    levels.middle,
                    levels.white
                ]

                let value = Float(
                    gesture.location.x / max(1, width)
                )

                let clampedValue = min(1, max(0, value))

                if activeHandle == nil {

                    activeHandle = values.indices.min {
                        abs(values[$0] - clampedValue) <
                        abs(values[$1] - clampedValue)
                    }

                }

                if let handle = activeHandle {
                    onUpdate(levelChannel, handle, clampedValue)
                }

            }
            .onEnded { _ in
                activeHandle = nil
            }
    }
    private var levelHandles: some View {
        GeometryReader { geometry in
            let levels = parameters.levels(for: levelChannel)
            let values = [levels.black, levels.middle, levels.white]
            let radius = CameraUIStyle.Levels.handleSize / 2
            let centerY = CameraUIStyle.Levels.handlesHeight / 2
            let rangeWidth = max(1, geometry.size.width - CameraUIStyle.Levels.handleSize)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(CameraUIStyle.Palette.graphGuide)
                    .frame(height: CameraUIStyle.Levels.trackHeight)
                    .position(x: geometry.size.width / 2, y: centerY)
                ForEach(0..<3, id: \.self) { handle in
                    Circle()
                        .fill(
                            activeHandle == handle
                                ? Color.yellow
                                : CameraUIStyle.Palette.foreground
                        )
                        .overlay(Circle().stroke(CameraUIStyle.Palette.background, lineWidth: CameraUIStyle.Levels.handleStroke))
                        .frame(width: CameraUIStyle.Levels.handleSize, height: CameraUIStyle.Levels.handleSize)
                        .position(x: radius + CGFloat(values[handle]) * rangeWidth, y: centerY)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("levelBar")).onChanged { gesture in
                            onUpdate(levelChannel, handle, Float((gesture.location.x - radius) / rangeWidth))
                        })
                        .accessibilityLabel(["Чёрная точка", "Средняя точка", "Белая точка"][handle])
                }
            }
            .coordinateSpace(name: "levelBar")
        }
    }
}

private struct LevelsGraph: View {
    let histogram: CameraHistogram
    let levelChannel: LevelChannel
    let levels: LevelAdjustment

    var body: some View {
        let bins = histogram.bins[levelChannel.rawValue]
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(CameraUIStyle.Palette.graphBackground))
            for index in 1..<CameraUIStyle.Levels.gridDivisions {
                let x = size.width * CGFloat(index) / CGFloat(CameraUIStyle.Levels.gridDivisions)
                let y = size.height * CGFloat(index) / CGFloat(CameraUIStyle.Levels.gridDivisions)
                context.stroke(Path { path in
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                }, with: .color(CameraUIStyle.Palette.graphGrid), lineWidth: CameraUIStyle.Levels.graphStroke)
            }
            var histogram = Path()
            histogram.move(to: CGPoint(x: 0, y: size.height))
            for (index, value) in bins.enumerated() {
                histogram.addLine(to: CGPoint(x: size.width * CGFloat(index) / CGFloat(max(1, bins.count - 1)),
                                              y: size.height * (1 - CGFloat(value))))
            }
            histogram.addLine(to: CGPoint(x: size.width, y: size.height))
            histogram.closeSubpath()
            context.fill(histogram, with: .color(CameraUIStyle.Palette.channel(levelChannel).opacity(CameraUIStyle.Palette.channelFillOpacity)))
            context.stroke(Path { path in
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: 0))
            }, with: .color(CameraUIStyle.Palette.graphGuide), lineWidth: CameraUIStyle.Levels.graphStroke)
            var curve = Path()
            for index in 0...128 {
                let input = Float(index) / 128
                let point = CGPoint(x: size.width * CGFloat(input),
                                    y: size.height * (1 - CGFloat(levels.map(input))))
                if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(curve, with: .color(CameraUIStyle.Palette.channel(levelChannel)), lineWidth: CameraUIStyle.Levels.curveStroke)
            context.stroke(Path(bounds), with: .color(CameraUIStyle.Palette.graphBorder), lineWidth: CameraUIStyle.Levels.graphStroke)
        }
        .accessibilityLabel("Гистограмма и кривая уровней: \(levelChannel.label)")
    }
}

#if DEBUG
#Preview("Гистограмма и уровни") {
    @Previewable @State var channel: LevelChannel = .master
    @Previewable @State var display: ProfileLevelsDisplay = .histogram
    @Previewable @State var parameters = FilterParameters.initialAA

    ProfileLevelsView(parameters: parameters, histogram: CameraDesignModel().histogram, levelChannel: $channel,
                      display: $display, onUpdate: { channel, handle, value in
        var levels = parameters.levels(for: channel)
        levels.set(handle, to: value)
        parameters.setLevels(levels, for: channel)
    }) {
        CameraSampleFrame()
    }
    .padding(CameraUIStyle.Editor.sideInset)
    .foregroundStyle(CameraUIStyle.Palette.foreground)
    .background(CameraUIStyle.Palette.panel)
    .preferredColorScheme(.dark)
}
#endif

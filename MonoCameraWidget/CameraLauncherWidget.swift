import SwiftUI
import WidgetKit

@main
struct CameraLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CameraLauncherWidget", provider: CameraLauncherProvider()) { _ in
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "camera.aperture")
                    .font(.system(size: 23, weight: .medium))
                    .accessibilityLabel("Открыть MonoCamera")
            }
            .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Камера")
        .description("Открывает MonoCamera с экрана блокировки.")
        .supportedFamilies([.accessoryCircular])
        .contentMarginsDisabled()
    }
}

private struct CameraLauncherEntry: TimelineEntry {
    let date: Date
}

private struct CameraLauncherProvider: TimelineProvider {
    func placeholder(in context: Context) -> CameraLauncherEntry {
        CameraLauncherEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (CameraLauncherEntry) -> Void) {
        completion(CameraLauncherEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CameraLauncherEntry>) -> Void) {
        completion(Timeline(entries: [CameraLauncherEntry(date: .now)], policy: .never))
    }
}

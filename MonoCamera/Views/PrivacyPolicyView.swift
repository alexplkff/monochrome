import SwiftUI

struct PrivacyPolicyView: View {
    @Environment(\.dismiss) private var dismiss

    private let sections = Bundle.main.url(forResource: "PRIVACY", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
        .components(separatedBy: "\n\n") ?? []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CameraUIStyle.Editor.profileSpacing) {
                    if sections.isEmpty {
                        Text("Не удалось открыть локальную копию политики.")
                    }
                    ForEach(sections.indices, id: \.self) { index in
                        let section = sections[index].trimmingCharacters(in: .whitespacesAndNewlines)
                        if section.hasPrefix("# ") {
                            Text(String(section.dropFirst(2)))
                                .font(.title2.bold())
                                .accessibilityAddTraits(.isHeader)
                        } else if section.hasPrefix("## ") {
                            Text(String(section.dropFirst(3)))
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                        } else if !section.isEmpty {
                            Text((try? AttributedString(markdown: section)) ?? AttributedString(section))
                        }
                    }
                    Link("Политика на GitHub", destination: URL(string: "https://github.com/alexplkff/monochrome/blob/main/PRIVACY.md")!)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(CameraUIStyle.Editor.sideInset)
            }
            .navigationTitle("Конфиденциальность")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}

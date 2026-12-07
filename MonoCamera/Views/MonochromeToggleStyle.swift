//
//  MonochromeToggleStyle.swift
//  MonoCamera
//
//  Created by Alexander Polyakov on 01.12.2026.
//

import SwiftUI

struct MonochromeToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {

        HStack {
            configuration.label

            Spacer()

            ZStack(alignment: configuration.isOn
                   ? .trailing : .leading) {

                Capsule()
                    .fill(configuration.isOn
                          ? Color.white
                          : Color(white: 0.35))

                Capsule()
                    .fill(configuration.isOn
                          ? Color(white: 0.12)
                          : Color.white)
                    .frame(width: 34, height: 24)
                    .padding(3)
            }
            .frame(width: 64, height: 30)
            .opacity(isEnabled ? 1 : 0.5)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard isEnabled else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                configuration.isOn.toggle()
            }
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
            .toggleStyle(.switch)
        }
    }
}

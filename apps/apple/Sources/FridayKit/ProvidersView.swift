import SwiftUI

struct ProvidersView: View {
    @Bindable var store: FridayStore
    @State private var selection = "friday"

    var body: some View {
        SettingsPage(title: "Providers", subtitle: "Friday 通过 API 处理对话，任务委派直接交给本机 Pi 执行。", contentWidth: 960) {
            #if os(macOS)
            HStack(alignment: .top, spacing: 0) {
                providerList.frame(width: 190)
                Divider()
                details.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 460, alignment: .top)
            .background(FridayTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.075)))
            #else
            Picker("Provider", selection: $selection) {
                Text("Friday").tag("friday")
                Text("Pi").tag("pi")
            }
            .pickerStyle(.segmented)
            details
            #endif
        }
        .onChange(of: store.connectionIdentity) { _, _ in selection = "friday" }
    }

    private var providerList: some View {
        VStack(alignment: .leading, spacing: 4) {
            providerRow(id: "friday", name: "Friday", icon: "sparkles", detail: "主会话 · API")
            providerRow(id: "pi", name: "Pi", icon: "terminal", detail: "任务执行 · 本地")
        }
        .padding(10)
    }

    private func providerRow(id: String, name: String, icon: String, detail: String) -> some View {
        Button { selection = id } label: {
            HStack(alignment: .top, spacing: 10) {
                FridaySymbolImage(systemName: icon).font(.system(size: 16)).frame(width: 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text(fridayString: name).font(.system(size: 13, weight: .medium))
                    Text(fridayString: detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProviderRowStyle(selected: selection == id))
        .accessibilityAddTraits(selection == id ? .isSelected : [])
    }

    @ViewBuilder private var details: some View {
        if selection == "friday" {
            ModelSettingsView(store: store).id(store.connectionIdentity)
        } else {
            PiSettingsView(store: store).id(store.connectionIdentity)
        }
    }
}

private struct ProviderRowStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(.primary.opacity(selected ? 0.055 : configuration.isPressed ? 0.03 : 0),
                        in: RoundedRectangle(cornerRadius: 9))
            .fridayInteractiveCursor()
    }
}

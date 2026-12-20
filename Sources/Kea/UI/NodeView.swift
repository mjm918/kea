import KeaCore
import SwiftUI

/// Draws the native parts a script plugin described. The plugin never draws anything itself.
struct NodeView: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.chrome) private var chrome
    @Environment(\.theme) private var theme

    private func call(_ key: String, _ args: [JSONValue] = []) {
        guard let handler = node.string(key) else { return }
        AppModel.shared.host.invoke(pluginID: pluginID, handler: handler, args: args)
    }

    private var children: some View {
        ForEach(Array(node.children.enumerated()), id: \.offset) { _, child in NodeView(node: child, pluginID: pluginID) }
    }

    var body: some View {
        switch node.type {
        case "vstack", "list":
            VStack(alignment: .leading, spacing: CGFloat(node.number("spacing") ?? (node.type == "list" ? 1 : 8))) { children }
                .frame(maxWidth: .infinity, alignment: .leading)
        case "hstack":
            HStack(spacing: CGFloat(node.number("spacing") ?? 8)) { children }
        case "section":
            VStack(alignment: .leading, spacing: 6) {
                if let title = node.string("title") { Text(title).font(theme.font(-2, weight: .semibold)).foregroundStyle(theme.ink2) }
                children
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case "text":
            Text(node.string("text") ?? "")
                .font(font(node.string("style")))
                .foregroundStyle(color(node.string("color")))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case "label":
            Label { Text(node.string("text") ?? "").font(theme.font()) } icon: { Image(systemName: node.string("symbol") ?? "circle") }
                .foregroundStyle(color(node.string("color")))
        case "symbol":
            Image(systemName: node.string("name") ?? "circle").foregroundStyle(color(node.string("color")))
        case "button":
            if node.string("style") == "main" {
                Button { call("onTap") } label: { buttonLabel }.buttonStyle(BarButtonStyle(main: true))
            } else {
                Button { call("onTap") } label: { buttonLabel }.buttonStyle(.bordered)
            }
        case "row":
            Button { call("onTap") } label: {
                HStack(spacing: 8) {
                    if let symbol = node.string("symbol") { Image(systemName: symbol).frame(width: 14).foregroundStyle(theme.ink2) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(node.string("title") ?? "").font(theme.font()).foregroundStyle(theme.ink).lineLimit(1)
                        if let subtitle = node.string("subtitle") {
                            Text(subtitle).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, node.string("subtitle") == nil ? 0 : 4)
            }
            .buttonStyle(RowButtonStyle())
        case "field":
            ScriptField(placeholder: node.string("placeholder") ?? "", initial: node.string("value") ?? "") { call("onSubmit", [.string($0)]) }
        case "toggle":
            Toggle(node.string("title") ?? "", isOn: Binding(get: { node.bool("value") ?? false }, set: { call("onChange", [.bool($0)]) }))
                .toggleStyle(.switch).controlSize(.small).font(theme.font())
        case "progress":
            ProgressView(value: min(max(node.number("value") ?? 0, 0), 1)).progressViewStyle(.linear)
        case "divider":
            Divider()
        case "spacer":
            Spacer(minLength: 0)
        default:
            EmptyView()
        }
    }

    private var buttonLabel: some View {
        HStack(spacing: 5) {
            if let symbol = node.string("symbol") { Image(systemName: symbol) }
            Text(node.string("title") ?? "")
        }
    }

    private func font(_ style: String?) -> Font {
        switch style {
        case "title": return theme.font(3, weight: .semibold, title: true)
        case "caption": return theme.font(-2)
        case "mono": return .system(size: theme.size - 1, design: .monospaced)
        default: return theme.font()
        }
    }

    private func color(_ name: String?) -> Color {
        switch name {
        case "secondary": return theme.ink2
        case "accent": return chrome.accent
        default: return theme.ink
        }
    }
}

private struct ScriptField: View {
    let placeholder: String
    let initial: String
    let submit: (String) -> Void
    @Environment(\.theme) private var theme
    @State private var text = ""

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(theme.font())
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(theme.raised, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            .onAppear { text = initial }
            .onSubmit { submit(text) }
    }
}

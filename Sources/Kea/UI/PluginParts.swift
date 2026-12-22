import AppKit
import Charts
import KeaCore
import SwiftUI
import UniformTypeIdentifiers

// The parts a plugin can ask for beyond stacks, text and buttons: things to type in and choose from,
// pictures, numbers, charts and tables. Every one is a native control in Kea's own look: soft filled
// boxes, no outlines, and the accent only where something is picked.

/// A soft box to type or choose in, with a ring in the accent colour while it has the typing focus.
private struct PartBox: ViewModifier {
    var focused = false
    var radius: CGFloat = 8
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(theme.ink.opacity(0.07), in: shape)
            .overlay { if focused { shape.strokeBorder(chrome.accent.opacity(0.85), lineWidth: 1.5) } }
    }
}

private struct PartTitled<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        if let title, !title.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(theme.font(-2, weight: .medium)).foregroundStyle(theme.ink2)
                content
            }
        } else {
            content
        }
    }
}

// MARK: - Typing

/// One line of text: `{ title, placeholder, value, symbol, onSubmit, onChange, clearOnSubmit }`.
struct PartField: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var seeded = false
    @FocusState private var focused: Bool

    var body: some View {
        PartTitled(title: node.string("title")) {
            HStack(spacing: 6) {
                if let symbol = node.string("symbol") { Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(theme.ink2) }
                TextField(node.string("placeholder") ?? "", text: $text)
                    .textFieldStyle(.plain)
                    .font(theme.font())
                    .foregroundStyle(theme.ink)
                    .focused($focused)
                    .onSubmit {
                        PluginCall.run(pluginID, node.string("onSubmit"), [.string(text)])
                        if node.bool("clearOnSubmit") == true { text = "" }
                    }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .modifier(PartBox(focused: focused))
        }
        .onAppear {
            guard !seeded else { return }
            seeded = true
            text = node.string("value") ?? ""
            if node.bool("focus") == true { focused = true }
        }
        // The plugin set another value: show it. What it sends back as typed is left alone.
        .onChange(of: node.string("value")) { _, new in if let new, new != text { text = new } }
        .onChange(of: text) { _, new in
            if node.string("onChange") != nil, new != node.string("value") { PluginCall.run(pluginID, node.string("onChange"), [.string(new)]) }
        }
    }
}

/// Many lines of text: `{ title, placeholder, value, onChange, minHeight }`.
struct PartTextArea: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var seeded = false
    @FocusState private var focused: Bool

    var body: some View {
        PartTitled(title: node.string("title")) {
            TextEditor(text: $text)
                .font(theme.font())
                .foregroundStyle(theme.ink)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(.horizontal, 5).padding(.vertical, 7)
                .frame(minHeight: CGFloat(node.number("minHeight") ?? 72))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty, let placeholder = node.string("placeholder") {
                        Text(placeholder).font(theme.font()).foregroundStyle(theme.ink2.opacity(0.7))
                            .padding(.horizontal, 10).padding(.vertical, 7).allowsHitTesting(false)
                    }
                }
                .modifier(PartBox(focused: focused, radius: 9))
        }
        .onAppear { if !seeded { seeded = true; text = node.string("value") ?? "" } }
        .onChange(of: node.string("value")) { _, new in if let new, new != text { text = new } }
        .onChange(of: text) { _, new in
            if new != node.string("value") { PluginCall.run(pluginID, node.string("onChange"), [.string(new)]) }
        }
    }
}

// MARK: - Choosing

struct PartOption: Identifiable, Equatable {
    var id: String
    var title: String
    var symbol: String?

    /// `["Low", "High"]` or `[{ id, title, symbol }]`.
    static func list(_ values: [JSONValue]) -> [PartOption] {
        var seen = Set<String>()
        return values.prefix(60).compactMap { value in
            let id = value.stringValue ?? value["id"]?.displayText ?? value["title"]?.displayText ?? ""
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return PartOption(id: id, title: value.stringValue ?? value["title"]?.displayText ?? id, symbol: value["symbol"]?.stringValue)
        }
    }
}

/// A tick box: `{ title, value, onChange }`.
struct PartCheckbox: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        let on = node.bool("value") ?? false
        Button { PluginCall.run(pluginID, node.string("onChange"), [.bool(!on)]) } label: {
            HStack(spacing: 7) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(on ? chrome.button : theme.ink2)
                    .contentTransition(.symbolEffect(.replace))
                // A small square of colour before the words: a label to pick, a calendar, a kind of thing.
                if let color = PartColor.named(node.string("color")) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(color).frame(width: 9, height: 9)
                }
                if let title = node.string("title") {
                    Text(title).font(theme.font()).foregroundStyle(on && node.bool("strike") == true ? theme.ink2 : theme.ink)
                        .strikethrough(on && node.bool("strike") == true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One of a list, in a pop-up: `{ title, value, options, onChange }`.
struct PartPicker: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let options = PartOption.list(node.array("options"))
        let value = node.props["value"]?.displayText ?? ""
        let picked = options.first { $0.id == value }
        PartTitled(title: node.string("title")) {
            Menu {
                ForEach(options) { option in
                    Button { PluginCall.run(pluginID, node.string("onChange"), [.string(option.id)]) } label: {
                        if option.id == value { Label(option.title, systemImage: "checkmark") }
                        else if let symbol = option.symbol { Label(option.title, systemImage: symbol) } else { Text(option.title) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if let symbol = picked?.symbol { Image(systemName: symbol).foregroundStyle(theme.ink2) }
                    Text(picked?.title ?? node.string("placeholder") ?? "Choose").font(theme.font()).foregroundStyle(picked == nil ? theme.ink2 : theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(theme.ink2)
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(theme.ink.opacity(hovering ? 0.11 : 0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hovering = $0 }
        }
    }
}

/// A few choices side by side. The picked one sits on a raised piece that slides to it.
struct PartSegmented: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @Namespace private var space

    var body: some View {
        let options = PartOption.list(node.array("options"))
        let value = node.props["value"]?.displayText ?? options.first?.id ?? ""
        PartTitled(title: node.string("title")) { pieces(options, value) }
    }

    private func pieces(_ options: [PartOption], _ value: String) -> some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let on = option.id == value
                Button {
                    PluginCall.run(pluginID, node.string("onChange"), [.string(option.id)])
                } label: {
                    HStack(spacing: 5) {
                        if let symbol = option.symbol { Image(systemName: symbol) }
                        Text(option.title).lineLimit(1)
                    }
                    // The same weight picked or not: only the piece behind it moves.
                    .font(theme.font(-1, weight: .medium))
                    .foregroundStyle(on ? theme.ink : theme.ink2)
                    .padding(.horizontal, 11)
                    .frame(height: 24)
                    .frame(maxWidth: node.bool("grow") == true ? .infinity : nil)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(theme.ink.opacity(0.14))
                                .shadow(color: .black.opacity(0.1), radius: 1, y: 0.5)
                                .matchedGeometryEffect(id: "pick", in: space)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(theme.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: value)
    }
}

/// A number on a line: `{ title, value, min, max, step, onChange, showValue: false to hide the number }`. The plugin hears when you let go.
struct PartSlider: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var value = 0.0
    @State private var dragging = false

    var body: some View {
        let low = node.number("min") ?? 0
        let high = max(node.number("max") ?? 1, low + 0.0001)
        PartTitled(title: node.string("title")) {
            HStack(spacing: 8) {
                Slider(value: $value, in: low...high) { editing in
                    dragging = editing
                    if !editing { PluginCall.run(pluginID, node.string("onChange"), [.number(stepped(value))]) }
                }
                .controlSize(.small)
                // The number is shown unless the plugin says not to: a line alone does not say how much.
                if node.bool("showValue") != false {
                    Text(stepped(value).formatted(.number.precision(.fractionLength(0...2))))
                        .font(theme.font(-1)).monospacedDigit().foregroundStyle(theme.ink2)
                        .frame(minWidth: 30, alignment: .trailing)
                }
            }
        }
        .onAppear { value = min(max(node.number("value") ?? low, low), high) }
        .onChange(of: node.number("value")) { _, new in if let new, !dragging { value = min(max(new, low), high) } }
    }

    private func stepped(_ raw: Double) -> Double {
        guard let step = node.number("step"), step > 0 else { return raw }
        return (raw / step).rounded() * step
    }
}

/// A number with − and +: `{ title, value, min, max, step, onChange }`.
struct PartStepper: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme

    var body: some View {
        let value = node.number("value") ?? 0
        let step = max(node.number("step") ?? 1, 0.0001)
        let low = node.number("min") ?? -.infinity, high = node.number("max") ?? .infinity
        HStack(spacing: 8) {
            if let title = node.string("title") {
                Text(title).font(theme.font()).foregroundStyle(theme.ink)
                Spacer(minLength: 8)
            }
            HStack(spacing: 0) {
                Button { change(max(low, value - step)) } label: { Image(systemName: "minus").frame(width: 26, height: 26).contentShape(Rectangle()) }
                    .disabled(value <= low)
                Text(value.formatted(.number.precision(.fractionLength(0...2))))
                    .font(theme.font(weight: .medium)).monospacedDigit().foregroundStyle(theme.ink)
                    .frame(minWidth: 30)
                    .contentTransition(.numericText(value: value))
                Button { change(min(high, value + step)) } label: { Image(systemName: "plus").frame(width: 26, height: 26).contentShape(Rectangle()) }
                    .disabled(value >= high)
            }
            .buttonStyle(.plain)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(theme.ink2)
            .modifier(PartBox())
            .animation(.snappy(duration: 0.18), value: value)
        }
    }

    private func change(_ next: Double) { PluginCall.run(pluginID, node.string("onChange"), [.number(next)]) }
}

/// A day, or a day and a time: `{ title, value: "2026-12-24", time, onChange }`.
struct PartDate: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func read(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        if let date = day.date(from: String(text.prefix(10))), text.count <= 10 { return date }
        return ISO8601DateFormatter().date(from: text) ?? (try? Date(text, strategy: .iso8601)) ?? day.date(from: String(text.prefix(10)))
    }

    var body: some View {
        let withTime = node.bool("time") ?? false
        let binding = Binding<Date>(
            get: { Self.read(node.string("value")) ?? Date() },
            set: { PluginCall.run(pluginID, node.string("onChange"), [.string(withTime ? ISO8601DateFormatter().string(from: $0) : Self.day.string(from: $0))]) })
        HStack(spacing: 8) {
            if let title = node.string("title") {
                Text(title).font(theme.font()).foregroundStyle(theme.ink)
                Spacer(minLength: 8)
            }
            DatePicker("", selection: binding, displayedComponents: withTime ? [.date, .hourAndMinute] : [.date])
                .datePickerStyle(.compact)
                .labelsHidden()
                .controlSize(.small)
        }
    }
}

// MARK: - Showing

/// A word on a small chip. A colour, when given, is one small square before the word, not the whole chip.
struct PartTag: View {
    let text: String
    var color: Color?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            if let color { RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 7, height: 7) }
            Text(text).font(theme.font(-3, weight: .medium)).foregroundStyle(theme.ink.opacity(0.78)).lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(theme.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// One number that matters: `{ title, value, caption, symbol }`.
struct PartStat: View {
    let node: ViewNode
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if let symbol = node.string("symbol") { Image(systemName: Symbol.filled(symbol)).font(.system(size: 11)) }
                Text(node.string("title") ?? "").font(theme.font(-2, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(theme.ink2)
            Text(node.props["value"]?.displayText ?? "")
                .font(.system(size: theme.size + 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                .contentTransition(.numericText())
            if let caption = node.string("caption") { Text(caption).font(theme.font(-2)).foregroundStyle(theme.ink2).lineLimit(2) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.snappy(duration: 0.25), value: node.props["value"])
    }
}

/// What to show when there is nothing yet: `{ symbol, title, subtitle, action, onTap }`.
struct PartEmpty: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            if let symbol = node.string("symbol") {
                Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(theme.ink.opacity(0.4)).padding(.bottom, 2)
            }
            if let title = node.string("title") { Text(title).font(theme.font(1, weight: .semibold)).foregroundStyle(theme.ink.opacity(0.8)) }
            if let subtitle = node.string("subtitle") {
                Text(subtitle).font(theme.font(-1)).foregroundStyle(theme.ink2).multilineTextAlignment(.center).frame(maxWidth: 320)
            }
            if let action = node.string("action") {
                Button(action) { PluginCall.run(pluginID, node.string("onTap")) }.buttonStyle(BarButtonStyle(main: true)).padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

/// A picture: `{ src, width, height, radius, fit }`. `src` is a `data:` address, or an https address on a site
/// the plugin listed in `hosts` (so a picture can never be a way to send something out on the quiet).
struct PartImage: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var image: NSImage?

    var body: some View {
        let radius = CGFloat(node.number("radius") ?? 8)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
                    .aspectRatio(contentMode: node.string("fit") == "contain" ? .fit : .fill)
            } else {
                Rectangle().fill(theme.ink.opacity(0.06))
            }
        }
        .frame(width: node.number("width").map { CGFloat($0) }, height: CGFloat(node.number("height") ?? 120))
        .frame(maxWidth: node.number("width") == nil ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: node.string("src")) { image = await PartImages.shared.image(node.string("src") ?? "", pluginID: pluginID) }
    }
}

@MainActor
final class PartImages {
    static let shared = PartImages()
    private let cache = NSCache<NSString, NSImage>()
    private static let limit = 4_000_000

    /// Never follows a redirect: the picture comes from the listed site or not at all.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    func image(_ source: String, pluginID: String) async -> NSImage? {
        guard !source.isEmpty else { return nil }
        let key = (pluginID + "|" + source) as NSString
        if let known = cache.object(forKey: key) { return known }
        var made: NSImage?
        if source.hasPrefix("data:image/"), let comma = source.firstIndex(of: ","), source[..<comma].hasSuffix(";base64") {
            let body = String(source[source.index(after: comma)...])
            if body.utf8.count <= Self.limit * 2, let data = Data(base64Encoded: body) { made = NSImage(data: data) }
        } else if let url = URL(string: source), url.scheme == "https", let host = url.host?.lowercased(),
                  let manifest = AppModel.shared.host.record(pluginID)?.manifest,
                  manifest.permissions.contains(PluginPermission.network.rawValue),
                  manifest.hosts.contains(where: { $0.lowercased() == host }) {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.timeoutIntervalForRequest = 15
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            if let (data, response) = try? await session.data(for: URLRequest(url: url), delegate: NoRedirects()),
               (response as? HTTPURLResponse)?.statusCode == 200, data.count <= Self.limit {
                made = NSImage(data: data)
            }
        }
        if let made { cache.setObject(made, forKey: key) }
        return made
    }
}

// MARK: - Charts

/// `{ kind: "bar"|"line"|"area"|"pie", data: [{ label, value, series }], height, title }`.
struct PartChart: View {
    let node: ViewNode
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    struct Point: Identifiable {
        var id: Int
        var label: String
        var value: Double
        var series: String
    }

    var body: some View {
        let points: [Point] = node.array("data").prefix(500).enumerated().compactMap { index, item in
            guard let value = item["value"]?.doubleValue else { return nil }
            return Point(id: index, label: item["label"]?.displayText ?? "\(index + 1)", value: value, series: item["series"]?.displayText ?? "")
        }
        let names = Array(NSOrderedSet(array: points.map(\.series))) as? [String] ?? []
        let many = names.count > 1
        let kind = node.string("kind") ?? "bar"
        VStack(alignment: .leading, spacing: 8) {
            if let title = node.string("title") { Text(title).font(theme.font(weight: .semibold)).foregroundStyle(theme.ink) }
            Chart(points) { point in
                switch kind {
                case "line":
                    LineMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(by: .value("Series", point.series))
                        .interpolationMethod(.catmullRom)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                case "area":
                    AreaMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(by: .value("Series", point.series))
                        .interpolationMethod(.catmullRom)
                        .opacity(0.55)
                case "pie":
                    SectorMark(angle: .value("Value", point.value), innerRadius: .ratio(0.58), angularInset: 1.5)
                        .foregroundStyle(by: .value("Label", point.label))
                        .cornerRadius(3)
                default:
                    BarMark(x: .value("Label", point.label), y: .value("Value", point.value))
                        .foregroundStyle(by: .value("Series", point.series))
                        .cornerRadius(3)
                        .position(by: .value("Series", point.series))
                }
            }
            // One set of numbers takes the accent. Several take Apple's own colours, in a fixed order.
            .chartForegroundStyleScale(range: kind == "pie" || many ? PartColor.series : [chrome.accent])
            .chartLegend(kind == "pie" || many ? .visible : .hidden)
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel().font(theme.font(-3)).foregroundStyle(theme.ink2)
                }
            }
            .chartYAxis {
                AxisMarks { _ in
                    AxisGridLine().foregroundStyle(theme.ink.opacity(0.08))
                    AxisValueLabel().font(theme.font(-3)).foregroundStyle(theme.ink2)
                }
            }
            .chartXAxis(kind == "pie" ? .hidden : .automatic)
            .chartYAxis(kind == "pie" ? .hidden : .automatic)
            .frame(height: CGFloat(node.number("chartHeight") ?? 180))
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: points.map(\.value))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Tables

/// `{ columns: [{ id, title, width, align }], rows: [{ id, <column id>: value }], selected, onRowTap, sortable }`.
struct PartTable: View {
    let node: ViewNode
    let pluginID: String
    @Environment(\.theme) private var theme
    @State private var sortBy: String?
    @State private var ascending = true
    @State private var hovered: String?

    struct Column: Identifiable {
        var id: String
        var title: String
        var width: CGFloat?
        var alignment: Alignment
    }

    struct Row: Identifiable {
        var id: String
        var cells: JSONValue
    }

    var body: some View {
        let columns: [Column] = node.array("columns").prefix(16).compactMap { value in
            let id = value.stringValue ?? value["id"]?.displayText ?? ""
            guard !id.isEmpty else { return nil }
            let align = value["align"]?.stringValue
            return Column(id: id, title: value.stringValue ?? value["title"]?.displayText ?? id, width: value["width"]?.doubleValue.map { CGFloat($0) },
                          alignment: align == "trailing" ? .trailing : align == "center" ? .center : .leading)
        }
        let rows = sorted(node.array("rows").prefix(2000).enumerated().map { Row(id: $1["id"]?.displayText ?? "#\($0)", cells: $1) })
        let canSort = node.bool("sortable") ?? true
        let selected = node.props["selected"]?.displayText
        let scrolls = node.props["height"] != nil
        VStack(spacing: 2) {
            HStack(spacing: 10) {
                ForEach(columns) { column in
                    Button {
                        guard canSort else { return }
                        if sortBy == column.id { if ascending { ascending = false } else { sortBy = nil; ascending = true } }
                        else { sortBy = column.id; ascending = true }
                    } label: {
                        HStack(spacing: 3) {
                            Text(column.title).lineLimit(1)
                            if sortBy == column.id { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold)) }
                        }
                        .frame(width: column.width, alignment: column.alignment)
                        .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: column.alignment)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(theme.font(-2, weight: .semibold))
            .foregroundStyle(theme.ink2)
            .padding(.horizontal, 10)
            .frame(height: 24)
            if scrolls { ScrollView { body(rows, columns, selected) } } else { body(rows, columns, selected) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func body(_ rows: [Row], _ columns: [Column], _ selected: String?) -> some View {
        LazyVStack(spacing: 1) {
            ForEach(rows) { row in
                let on = row.id == selected
                HStack(spacing: 10) {
                    ForEach(columns) { column in
                        cell(row.cells[column.id])
                            .frame(width: column.width, alignment: column.alignment)
                            .frame(maxWidth: column.width == nil ? .infinity : nil, alignment: column.alignment)
                    }
                }
                .font(theme.font(-1))
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(on ? theme.selected : (hovered == row.id ? theme.hover : .clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovered = $0 ? row.id : (hovered == row.id ? nil : hovered) }
                .onTapGesture { PluginCall.run(pluginID, node.string("onRowTap"), [.string(row.id)]) }
                .contextMenu {
                    let items = PartMenuItem.list(row.cells["menu"]?.arrayValue ?? [])
                    if !items.isEmpty { PartMenuItems(items: items, pluginID: pluginID) }
                }
            }
        }
    }

    @ViewBuilder private func cell(_ value: JSONValue?) -> some View {
        switch value {
        case .bool(let on): Image(systemName: on ? "checkmark" : "minus").font(.system(size: 10, weight: .semibold)).foregroundStyle(on ? theme.ink : theme.ink2)
        case .number(let n): Text(n.formatted(.number.precision(.fractionLength(0...2)))).monospacedDigit().lineLimit(1)
        default: Text(value?.displayText ?? "").lineLimit(1).truncationMode(.tail)
        }
    }

    private func sorted(_ rows: [Row]) -> [Row] {
        guard let sortBy else { return rows }
        let out = rows.sorted { a, b in
            let x = a.cells[sortBy], y = b.cells[sortBy]
            if let n = x?.doubleValue, let m = y?.doubleValue { return n < m }
            return (x?.displayText ?? "").localizedStandardCompare(y?.displayText ?? "") == .orderedAscending
        }
        return ascending ? out : out.reversed()
    }
}

// MARK: - Dragging one part onto another

/// What is in the air between two parts of the same plugin. It never leaves Kea.
@MainActor
enum PartDrag {
    static var current: (pluginID: String, data: JSONValue)?
    static let type = UTType(exportedAs: "app.kea.plugin-part")
}

struct PartDragSource: ViewModifier {
    let data: JSONValue?
    let pluginID: String

    func body(content: Content) -> some View {
        if let data {
            content.onDrag {
                MainActor.assumeIsolated { PartDrag.current = (pluginID, data) }
                let provider = NSItemProvider()
                // Only a mark that something of Kea's is being dragged: the data itself stays in the app.
                provider.registerDataRepresentation(forTypeIdentifier: PartDrag.type.identifier, visibility: .ownProcess) { done in
                    done(Data(), nil)
                    return nil
                }
                return provider
            }
        } else {
            content
        }
    }
}

struct PartDropTarget: ViewModifier {
    let handler: String?
    let pluginID: String
    @Environment(\.chrome) private var chrome
    @State private var targeted = false

    func body(content: Content) -> some View {
        if let handler {
            content
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(chrome.accent, lineWidth: 2).allowsHitTesting(false)
                    }
                }
                .onDrop(of: [PartDrag.type], isTargeted: $targeted) { _ in
                    // Only what a part of this same plugin let go of.
                    guard let held = PartDrag.current, held.pluginID == pluginID else { return false }
                    PartDrag.current = nil
                    PluginCall.run(pluginID, handler, [held.data])
                    return true
                }
                .animation(.easeOut(duration: 0.12), value: targeted)
        } else {
            content
        }
    }
}

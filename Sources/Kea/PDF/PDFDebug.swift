#if DEBUG
import AppKit
import PDFKit

/// Drives the PDF editor in a test build, through the same calls the pointer and the buttons make.
@MainActor
enum PDFDebug {
    static func run(_ value: String) async -> String {
        let app = AppModel.shared
        let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let verb = parts.first ?? "", rest = parts.count > 1 ? parts[1] : ""
        if verb == "open" {
            app.browser.newTab(url: URL(fileURLWithPath: rest))
            try? await Task.sleep(for: .milliseconds(2200))
            return state(app.browser.tab)
        }
        guard let tab = app.browser.tab else { return "No tab" }
        if verb == "edit" {
            tab.editPDF()
            try? await Task.sleep(for: .milliseconds(1800))
            return state(tab)
        }
        if verb == "state" { return state(tab) }
        guard let model = tab.pdf else { return "no editor (isPDF=\(tab.isPDF))" }
        let canvas = model.canvas
        func numbers(_ text: String) -> [CGFloat] { text.split(separator: ",").compactMap { Double($0).map { CGFloat($0) } } }
        func page(_ text: String) -> PDFPage? { Int(text).flatMap { model.document.page(at: $0) } }
        switch verb {
        case "unlock": model.unlock(rest)
        case "tool":
            guard let tool = PDFTool(rawValue: rest) else { return "no such tool" }
            model.pick(tool)
        case "drag", "click":
            // "page:x,y:x,y…" in page points. A click is a press and a release at one place; ":2" at the end makes it a double click.
            let bits = rest.split(separator: ":").map(String.init)
            guard let target = bits.first.flatMap(page) else { return "no page" }
            canvas.go(to: target)
            canvas.layoutSubtreeIfNeeded()
            var points = bits.dropFirst().map(numbers).filter { $0.count == 2 }.map { NSPoint(x: $0[0], y: $0[1]) }
            let clicks = verb == "click" && bits.last == "2" ? 2 : 1
            guard let first = points.first else { return "no points" }
            points.removeFirst()
            let took = canvas.press(at: canvas.convert(first, from: target), clicks: clicks)
            for point in points { canvas.drag(to: canvas.convert(point, from: target)) }
            canvas.release()
            return "took=\(took) " + state(tab)
        case "words":
            let bits = rest.split(separator: ":", maxSplits: 1).map(String.init)
            guard bits.count == 2, let target = page(bits[0]) else { return "no page" }
            guard let found = model.document.findString(bits[1], withOptions: [.caseInsensitive]).first(where: { $0.pages.contains(target) }) else { return "words not found" }
            canvas.setCurrentSelection(found, animate: false)
        case "replace": model.replaceSelectedWords()
        case "type": canvas.typeForTest(rest)
        case "note": canvas.noteForTest(rest)
        case "undo": model.undo()
        case "redo": model.redo()
        case "delete": model.deleteSelected()
        case "colour": if let index = Int(rest), PDFEditorModel.palette.indices.contains(index) { model.setColour(PDFEditorModel.palette[index]) }
        case "width": if let width = Double(rest) { model.setWidth(CGFloat(width)) }
        case "size": if let size = Double(rest) { model.setSize(CGFloat(size)) }
        case "fill": model.setFilled(rest == "on")
        case "pages":
            let bits = rest.split(separator: ":").map(String.init)
            let index = bits.count > 1 ? Int(bits[1]) ?? 0 : 0
            switch bits.first ?? "" {
            case "rotate": model.rotate([index], by: bits.count > 2 ? Int(bits[2]) ?? 90 : 90)
            case "delete": model.deletePages([index])
            case "blank": model.insertBlank(after: index)
            case "dup": model.duplicate([index])
            case "move": model.move(IndexSet(integer: index), to: bits.count > 2 ? Int(bits[2]) ?? 0 : 0)
            case "insert": model.insertPages(from: [URL(fileURLWithPath: bits.dropFirst(2).joined(separator: ":"))], after: index)
            default: return "pages: rotate, delete, blank, dup, move, insert"
            }
        case "search":
            model.query = rest
            model.search()
            try? await Task.sleep(for: .milliseconds(700))
            return "matches=\(model.matches.count) at=\(model.matchIndex) page=\(model.pageIndex)"
        case "next": model.nextMatch(1); return "at=\(model.matchIndex) page=\(model.pageIndex)"
        case "saveto":
            model.file = URL(fileURLWithPath: rest)
            model.save()
        case "save": model.save()
        case "export":
            let bits = rest.split(separator: ":", maxSplits: 1).map(String.init)
            guard bits.count == 2 else { return "export:flat|small|locked=<password>:/path" }
            var options: [PDFDocumentWriteOption: Any] = [:]
            if bits[0] == "flat" { options[.burnInAnnotationsOption] = true }
            if bits[0] == "small" { options[.saveImagesAsJPEGOption] = true; options[.optimizeImagesForScreenOption] = true }
            if bits[0].hasPrefix("locked=") {
                options[.userPasswordOption] = String(bits[0].dropFirst(7))
                options[.ownerPasswordOption] = String(bits[0].dropFirst(7))
            }
            return "wrote=\(model.write(to: URL(fileURLWithPath: bits[1]), options: options))"
        case "sign":
            // A zigzag stands in for a signature.
            model.useSignature(PDFSignature(strokes: [[[0, 0.1], [0.2, 0.3], [0.4, 0.05], [0.6, 0.3], [0.8, 0.1], [1, 0.25]]], ratio: 0.3), remember: rest == "keep")
        case "picture":
            guard let image = NSImage(contentsOfFile: rest)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "no picture" }
            model.waiting = .picture(image)
            model.tool = .place
        case "redact": model.applyRedactions()
        case "zoom": if let scale = Double(rest) { model.zoom(to: CGFloat(scale)) }
        case "fit": model.fitWidth()
        case "go": if let index = Int(rest) { model.go(toPage: index) }
        case "sidebar": model.sidebar = PDFEditorModel.PDFSidebar(rawValue: rest)
        case "pad": model.signing = rest != "off"
        case "form":
            // "name=value" fills a form field, as typing in it does.
            let bits = rest.split(separator: "=", maxSplits: 1).map(String.init)
            guard bits.count == 2 else { return "form:name=value" }
            let fields = model.pages.flatMap { $0.annotations }.filter { $0.type == "Widget" && $0.fieldName == bits[0] }
            for field in fields { field.widgetStringValue = bits[1] }
            return "fields=\(fields.count) changes=\(model.hasChanges)"
        case "print":
            model.printOut()
            try? await Task.sleep(for: .milliseconds(1500))
            return canvas.window?.attachedSheet.map { "sheet: \(type(of: $0))" } ?? "no sheet"
        case "sheetshot":
            // A picture of the sheet on the editor's window (a window with a sheet cannot be captured from outside).
            guard let view = canvas.window?.attachedSheet?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "no sheet" }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: rest))
            return "sheet \(Int(view.bounds.width))x\(Int(view.bounds.height))"
        case "layers":
            // What the canvas is made of: views and layers, with the sharpness each layer draws at.
            var lines: [String] = []
            func walk(_ layer: CALayer, _ depth: Int) {
                guard lines.count < 70, depth < 9 else { return }
                let kind = String(describing: type(of: layer))
                if depth < 3 || kind != "CALayer" || layer.contents != nil {
                    lines.append(String(repeating: " ", count: depth) + "\(kind) \(Int(layer.frame.minX)),\(Int(layer.frame.minY)) \(Int(layer.frame.width))x\(Int(layer.frame.height)) scale=\(layer.contentsScale) contents=\(layer.contents.map { item in CFGetTypeID(item as CFTypeRef) == CGImage.typeID ? "image \((item as! CGImage).width)x\((item as! CGImage).height)" : String(describing: type(of: item)) } ?? "-") delegate=\(layer.delegate.map { String(describing: type(of: $0)) } ?? "-")")
                }
                for child in layer.sublayers ?? [] { walk(child, depth + 1) }
            }
            if let layer = canvas.documentView?.layer { walk(layer, 0) } else { lines.append("no layer on the inner view") }
            return lines.joined(separator: "\n")
        case "close": model.close()
        case "drop": tab.pdf = nil
        default: return "unknown: \(verb)"
        }
        try? await Task.sleep(for: .milliseconds(250))
        return state(tab)
    }

    static func state(_ tab: WebTab?) -> String {
        guard let tab else { return "No tab" }
        guard let model = tab.pdf else { return "no editor isPDF=\(tab.isPDF) opening=\(tab.pdfOpening) url=\(tab.url?.lastPathComponent ?? "-")" }
        if model.locked { return "locked name=\(model.name) wrong=\(model.wrongPassword)" }
        func count(_ item: PDFOutline?) -> Int { guard let item else { return 0 }; return (0..<item.numberOfChildren).reduce(0) { $0 + 1 + count(item.child(at: $1)) } }
        func aims(_ item: PDFOutline?) -> [String] {
            guard let item else { return [] }
            return (0..<item.numberOfChildren).compactMap { item.child(at: $0) }.map { child in
                let at = child.destination?.page.map { model.document.index(for: $0) } ?? -1
                return "\(child.label ?? "?")→\(at == NSNotFound ? -9 : at)"
            }
        }
        var lines = ["outline=\(count(model.document.outlineRoot)) \(aims(model.document.outlineRoot)) name=\(model.name) file=\(model.file?.lastPathComponent ?? "-") pages=\(model.pageCount) page=\(model.pageIndex) tool=\(model.tool.rawValue) zoom=\(Int(model.zoom * 100)) dirty=\(model.dirty) changes=\(model.hasChanges) undo=\(model.undoStack.count) redo=\(model.redoStack.count) words=\(model.hasWords) redactions=\(model.redactionCount) selected=\(model.selected?.type ?? "-") typing=\(model.canvas.isTyping)"]
        if let inner = model.canvas.documentView, let clip = inner.enclosingScrollView?.contentView {
            lines.append("view=\(Int(model.canvas.bounds.width))x\(Int(model.canvas.bounds.height)) inner=\(Int(inner.frame.width))x\(Int(inner.frame.height)) shown=\(Int(clip.bounds.minX)),\(Int(clip.bounds.minY)) \(Int(clip.bounds.width))x\(Int(clip.bounds.height)) flipped=\(model.canvas.isFlipped)")
        }
        for (index, page) in model.pages.enumerated() {
            let marks = page.annotations.map { mark -> String in
                let box = mark.bounds
                let words = (mark.contents ?? "").isEmpty ? "" : " “\((mark.contents ?? "").prefix(24))”"
                return "\(mark.type ?? "?")[\(Int(box.minX)),\(Int(box.minY)) \(Int(box.width))x\(Int(box.height))]\(words)"
            }
            let size = page.bounds(for: .mediaBox).size
            lines.append("p\(index): \(Int(size.width))x\(Int(size.height)) turn=\(page.rotation) marks=\(marks.isEmpty ? "none" : marks.joined(separator: "; "))")
        }
        return lines.joined(separator: "\n")
    }
}

extension PDFCanvas {
    var isTyping: Bool { subviews.contains { $0 is NSTextView } }

    /// Types into the open text box and closes it, as clicking away does.
    func typeForTest(_ text: String) {
        guard let view = subviews.compactMap({ $0 as? NSTextView }).first else { return }
        view.string = text
        textDidChange(Notification(name: NSText.didChangeNotification, object: view))
        endTyping()
    }
}
#endif

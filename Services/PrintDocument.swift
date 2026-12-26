import CoreGraphics
import CoreText
import Foundation

enum PrintDocument {
    struct Sheet: Sendable {
        let data: Data
        let abbreviated: Bool
    }

    static let paperSize = CGSize(width: 210 * 72 / 25.4, height: 297 * 72 / 25.4)

    static func pdf(for page: JournalPage) throws -> Data {
        try sheet(for: page).data
    }

    static func sheet(for page: JournalPage) throws -> Sheet {
        let regular = Checklist(page: page, compact: false)
        let layout = regular.abbreviated ? Checklist(page: page, compact: true) : regular
        let data = try render { canvas in
            canvas.begin(title: page.plan.focus.isEmpty ? "清单" : "优先事项", date: page.createdAt)
            layout.draw(on: canvas)
            canvas.end(index: 1, total: 1, abbreviated: layout.abbreviated)
        }
        return Sheet(data: data, abbreviated: layout.abbreviated)
    }

    static func fullPDF(for page: JournalPage) throws -> Data {
        try Task.checkCancellation()
        let text = NSMutableAttributedString()
        func section(_ title: String, _ body: String) {
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            text.append(styled((text.length == 0 ? "" : "\n") + title + "\n", size: 12, bold: true))
            text.append(styled(body + "\n", size: 9))
        }
        func items(_ values: [PlanItem]) -> String {
            values.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: "\n")
        }

        if !page.title.isEmpty { text.append(styled(page.title + "\n", size: 14, bold: true)) }
        section("优先事项", items(page.plan.focus))
        section("其他事项", items(page.plan.later))
        section("备注", page.plan.notes.joined(separator: "\n"))
        section("摘要", page.plan.summary)
        if let correction = page.correction { section("校对稿", correction) }
        section("原文", page.original)
        let typesetter = CTFramesetterCreateWithAttributedString(text)
        let body = CGPath(rect: CGRect(x: 25, y: 54, width: 296, height: Canvas.height - 132), transform: nil)
        var frames = [CTFrame]()
        var start = 0
        while start < text.length {
            try Task.checkCancellation()
            let frame = CTFramesetterCreateFrame(typesetter, CFRange(location: start, length: 0), body, nil)
            let count = CTFrameGetVisibleStringRange(frame).length
            guard count > 0 else { throw RenderError.invalidLayout }
            frames.append(frame)
            start += count
        }
        if frames.isEmpty { return try pdf(for: page) }

        return try render { canvas in
            for (index, frame) in frames.enumerated() {
                try Task.checkCancellation()
                canvas.begin(title: "清单", date: page.createdAt)
                canvas.context.saveGState()
                CTFrameDraw(frame, canvas.context)
                canvas.context.restoreGState()
                canvas.end(index: index + 1, total: frames.count, abbreviated: false)
            }
        }
    }

    private enum RenderError: LocalizedError {
        case invalidLayout
        var errorDescription: String? { "无法生成 PDF。请稍后重试。" }
    }

    private static func render(_ draw: (Canvas) throws -> Void) throws -> Data {
        let data = NSMutableData()
        var bounds = CGRect(origin: .zero, size: paperSize)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) else {
            throw RenderError.invalidLayout
        }
        do {
            defer { context.closePDF() }
            try draw(Canvas(context: context))
        }
        return data as Data
    }

    private static func styled(_ value: String, size: CGFloat, bold: Bool = false, gray: CGFloat = 0.1) -> NSAttributedString {
        let fontName = bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
        let font = CTFontCreateWithName(fontName as CFString, size, nil)
        return NSAttributedString(string: value, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)
        ])
    }

    private struct TextRow {
        let line: CTLine
        let startsItem: Bool
    }

    private struct Paragraphs {
        var rows = [TextRow]()
        var abbreviated = false

        init(_ values: [String], width: CGFloat, size: CGFloat, limit: Int) {
            for value in values {
                guard rows.count < limit else {
                    abbreviated = true
                    break
                }
                let single = value.split(whereSeparator: \.isNewline).joined(separator: " ")
                let attributed = styled(single, size: size)
                let setter = CTTypesetterCreateWithAttributedString(attributed)
                var start = 0
                while start < attributed.length {
                    let count = CTTypesetterSuggestLineBreak(setter, start, width)
                    guard count > 0 else {
                        abbreviated = true
                        return
                    }
                    let line: CTLine
                    let last = rows.count == limit - 1 && start + count < attributed.length
                    if last {
                        let token = CTLineCreateWithAttributedString(styled("…", size: size))
                        let available = width - CTLineGetTypographicBounds(token, nil, nil, nil)
                        let end = CTTypesetterSuggestClusterBreak(setter, start, available)
                        let range = NSRange(location: start, length: end)
                        let prefix = attributed.attributedSubstring(from: range).string
                        line = CTLineCreateWithAttributedString(styled(prefix + "…", size: size))
                    } else {
                        line = CTTypesetterCreateLine(setter, CFRange(location: start, length: count))
                    }
                    rows.append(TextRow(line: line, startsItem: start == 0))
                    if last {
                        abbreviated = true
                        return
                    }
                    start += count
                }
            }
        }
    }

    private struct Checklist {
        let focus: [Paragraphs]
        let labels: [String]
        let later: Paragraphs
        let notes: Paragraphs
        let compact: Bool

        var abbreviated: Bool { focus.contains(where: \.abbreviated) || later.abbreviated || notes.abbreviated }

        init(page: JournalPage, compact: Bool) {
            self.compact = compact
            let plan = page.plan
            let titles = plan.focus.map(\.title)
            focus = titles.map { Paragraphs([$0], width: 265, size: compact ? 12 : 15, limit: compact ? 3 : 2) }
            labels = Self.sequenceLabels(titles)
            var thoughts = plan.notes
            if thoughts.isEmpty && titles.isEmpty && plan.later.isEmpty && !plan.summary.isEmpty {
                thoughts = [plan.summary]
            }
            let rowHeight: CGFloat = compact ? 14 : 20
            let headingHeight: CGFloat = compact ? 25 : 36
            let sectionCount = (plan.later.isEmpty ? 0 : 1) + (thoughts.isEmpty ? 0 : 1)
            let priorities = focus.reduce(CGFloat(0)) { $0 + Self.height($1, compact: compact) }
            let diagram: CGFloat = labels.isEmpty ? 0 : (compact ? 48 : 73)
            let available = Canvas.height - 54 - 68 - priorities - diagram - CGFloat(sectionCount) * headingHeight
            let capacity = max(sectionCount, Int(available / rowHeight))
            let laterTitles = plan.later.map(\.title)
            let size: CGFloat = compact ? 9 : 12
            let allLater = Paragraphs(laterTitles, width: 278, size: size, limit: capacity)
            let allNotes = Paragraphs(thoughts, width: 296, size: size, limit: capacity)
            let laterLimit = min(allLater.rows.count, max(capacity - allNotes.rows.count, (capacity + 1) / 2))
            let notesLimit = capacity - laterLimit
            later = allLater.rows.count <= laterLimit ? allLater :
                Paragraphs(laterTitles, width: 278, size: size, limit: laterLimit)
            notes = allNotes.rows.count <= notesLimit ? allNotes :
                Paragraphs(thoughts, width: 296, size: size, limit: notesLimit)
        }

        private static func sequenceLabels(_ titles: [String]) -> [String] {
            guard titles.count > 1 else { return [] }
            let periods = ["清晨", "早上", "上午", "中午", "下午", "傍晚", "晚上", "今晚", "夜里"]
            let time = /^(?:[0-9]{1,2}[:：][0-9]{2}[前后]?|(?:[0-9]{1,2}|[一二三四五六七八九十两]{1,2})点[前后半])/
            return titles.enumerated().map { index, title in
                if let period = periods.first(where: { title.hasPrefix($0) }) { return period }
                if let match = title.firstMatch(of: time) { return String(match.0) }
                return "第 \(index + 1) 项"
            }
        }

        private static func height(_ focus: Paragraphs, compact: Bool) -> CGFloat {
            max(compact ? 36 : 44, CGFloat(focus.rows.count) * (compact ? 16 : 20) + 10)
        }

        func draw(on canvas: Canvas) {
            var top: CGFloat = 68
            for paragraph in focus {
                let height = Self.height(paragraph, compact: compact)
                let mid = top + height / 2
                canvas.box(x: 25, mid: mid, side: 21, weight: 1.4)
                let step: CGFloat = compact ? 16 : 20
                for (index, row) in paragraph.rows.enumerated() {
                    let offset = CGFloat(index) - CGFloat(paragraph.rows.count - 1) / 2
                    canvas.text(row.line, x: 56, mid: mid + step * offset)
                }
                top += height
                canvas.rule(at: top)
            }
            if !labels.isEmpty {
                canvas.sequence(labels, mid: top + (compact ? 19 : 31))
                top += compact ? 48 : 73
            }

            func section(_ title: String, _ group: Paragraphs, withBoxes: Bool) {
                guard !group.rows.isEmpty else { return }
                let rowHeight: CGFloat = compact ? 14 : 20
                let headingHeight: CGFloat = compact ? 25 : 36
                top += headingHeight
                canvas.label(title, x: 25, mid: top - (compact ? 12 : 15), size: compact ? 11 : 13, bold: true)
                for row in group.rows {
                    let mid = top + rowHeight / 2
                    if withBoxes && row.startsItem {
                        canvas.box(x: 25, mid: mid, side: compact ? 9 : 11, weight: 0.9)
                    }
                    canvas.text(row.line, x: withBoxes ? 43 : 25, mid: mid)
                    top += rowHeight
                }
            }
            section("其他事项", later, withBoxes: true)
            section("备注", notes, withBoxes: false)
        }
    }

    private struct Canvas {
        static let scale = PrintDocument.paperSize.width / 346
        static let height = PrintDocument.paperSize.height / scale
        let context: CGContext

        func begin(title: String, date: Date) {
            context.beginPDFPage(nil)
            context.scaleBy(x: Self.scale, y: Self.scale)
            context.textMatrix = .identity
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy.MM.dd   EEE"
            label(title, x: 25, mid: 41, size: 22, bold: true)
            label(formatter.string(from: date), x: 321, mid: 41, size: 11, alignment: 1)
            rule(at: 67, gray: 0.1, weight: 1.2)
        }

        func end(index: Int, total: Int, abbreviated: Bool) {
            rule(at: Self.height - 46)
            let y = Self.height - 29
            label("早页", x: 25, mid: y, size: 10, gray: 0.38)
            if abbreviated {
                label("部分内容已省略。可在“早页”中导出完整清单。", x: 173, mid: y, size: 8.5, gray: 0.25, alignment: 0.5)
            }
            label("\(index) / \(total)", x: 321, mid: y, size: 10, gray: 0.38, alignment: 1)
            context.endPDFPage()
        }

        func text(_ line: CTLine, x: CGFloat, mid: CGFloat, alignment: CGFloat = 0) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            context.textPosition = CGPoint(x: x - width * alignment, y: Self.height - mid - (ascent - descent) / 2)
            CTLineDraw(line, context)
        }

        func label(_ value: String, x: CGFloat, mid: CGFloat, size: CGFloat, bold: Bool = false,
                   gray: CGFloat = 0.1, alignment: CGFloat = 0) {
            text(CTLineCreateWithAttributedString(styled(value, size: size, bold: bold, gray: gray)),
                 x: x, mid: mid, alignment: alignment)
        }

        func rule(at y: CGFloat, gray: CGFloat = 0.8, weight: CGFloat = 0.7) {
            context.setStrokeColor(gray: gray, alpha: 1)
            context.setLineWidth(weight)
            context.move(to: CGPoint(x: 25, y: Self.height - y))
            context.addLine(to: CGPoint(x: 321, y: Self.height - y))
            context.strokePath()
        }

        func box(x: CGFloat, mid: CGFloat, side: CGFloat, weight: CGFloat) {
            let rect = CGRect(x: x, y: Self.height - mid - side / 2, width: side, height: side)
            context.setStrokeColor(gray: 0.1, alpha: 1)
            context.setLineWidth(weight)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: side / 6, cornerHeight: side / 6, transform: nil))
            context.strokePath()
        }

        func sequence(_ labels: [String], mid: CGFloat) {
            let step = 254 / CGFloat(labels.count - 1)
            let y = Self.height - mid
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [3, 3])
            context.setLineWidth(0.8)
            context.setStrokeColor(gray: 0.45, alpha: 1)
            context.move(to: CGPoint(x: 46, y: y))
            for index in 1..<labels.count {
                let x = 46 + CGFloat(index) * step
                context.addCurve(to: CGPoint(x: x, y: y),
                                 control1: CGPoint(x: x - step * 0.65, y: y + 15),
                                 control2: CGPoint(x: x - step * 0.35, y: y - 15))
            }
            context.strokePath()
            context.restoreGState()
            for (index, value) in labels.enumerated() {
                let x = 46 + CGFloat(index) * step
                context.setStrokeColor(gray: 0.1, alpha: 1)
                context.setFillColor(gray: 1, alpha: 1)
                context.setLineWidth(1.2)
                context.addEllipse(in: CGRect(x: x - 8, y: y - 8, width: 16, height: 16))
                context.drawPath(using: .fillStroke)
                context.setFillColor(gray: 0.1, alpha: 1)
                context.fillEllipse(in: CGRect(x: x - 2.6, y: y - 2.6, width: 5.2, height: 5.2))
                label(value, x: x, mid: mid + 20, size: 10, gray: 0.35, alignment: 0.5)
            }
        }
    }
}

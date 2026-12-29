import SwiftUI
import UIKit

@MainActor
enum SongRequestPDF {
    private static let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 40
    private static let width = paper.width - 2 * margin
    private static let contentTop: CGFloat = 98
    private static let contentBottom: CGFloat = 718
    private static let numberX: CGFloat = 60
    private static let titleX: CGFloat = 84
    private static let statusX: CGFloat = 420
    private static let requestsX: CGFloat = 534
    // The printed report is always dark ink on white paper, independent of UI appearance.
    private static let ink = UIColor(red: 17.0/255, green: 14.0/255, blue: 32.0/255, alpha: 1)
    private static let secondary = UIColor(red: 68.0/255, green: 54.0/255, blue: 101.0/255, alpha: 1)
    private static let bandColor = UIColor(red: 183.0/255, green: 152.0/255, blue: 255.0/255, alpha: 0.17)
    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func render(queues: [QueueSnapshot], includeStatus: Bool, generatedAt: Date = Date()) -> Data {
        let pages = paginate(queues: queues, includeStatus: includeStatus)
        let date = generatedAt.formatted(
            .dateTime.year().month(.abbreviated).day().hour().minute().timeZone(.specificName(.short))
        )
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: "Song requests",
            kCGPDFContextCreator as String: "Next Hit"
        ]
        return UIGraphicsPDFRenderer(bounds: paper, format: format).pdfData { context in
            for (index, page) in pages.enumerated() {
                context.beginPage()
                drawPage(date: date, number: index + 1, total: pages.count)
                var y = contentTop
                for block in page {
                    block.draw(y)
                    y += block.height
                }
            }
        }
    }

    // Measure and draw the same attributed strings so wrapping stays identical on both passes.
    private struct Block {
        let height: CGFloat
        let draw: @MainActor (CGFloat) -> Void
    }

    private static func paginate(queues: [QueueSnapshot], includeStatus: Bool) -> [[Block]] {
        guard !queues.isEmpty else { return [[message("No events selected.")]] }
        var pages: [[Block]] = []
        var page: [Block] = []
        var space = contentBottom - contentTop
        func finishPage() {
            pages.append(page)
            page = []
            space = contentBottom - contentTop
        }
        func add(_ block: Block) {
            page.append(block)
            space -= block.height
        }

        let nameCounts = Dictionary(grouping: queues, by: { $0.event.name }).mapValues(\.count)
        for (index, queue) in queues.enumerated() {
            let songs = queue.songs.sorted { $0.firstSequence < $1.firstSequence }
            let requests = songs.reduce(0) { $0 + $1.count }
            let sameName = nameCounts[queue.event.name, default: 0] > 1
            let cutoff = queue.event.closesAt.map { "Ends \($0.formatted(date: .abbreviated, time: .shortened))" }
            let summary = [
                queues.count > 1 ? "Event \(index + 1) of \(queues.count)" : nil,
                sameName ? cutoff : nil,
                songs.count == 1 ? "1 song" : "\(songs.count) songs",
                requests == 1 ? "1 request" : "\(requests) requests"
            ].compactMap { $0 }.joined(separator: "   ·   ")
            func heading(continued: Bool) -> Block {
                section(name: queue.event.name, summary: continued ? summary + "   ·   Continued" : summary,
                        empty: songs.isEmpty, includeStatus: includeStatus)
            }
            var rows = songs.enumerated().map { number, song in
                row(song: song, number: number + 1, includeStatus: includeStatus)
            }
            if rows.isEmpty { rows.append(message("No requests yet.")) }

            // Prefer keeping an event together. For longer lists, keep the heading with its first song.
            let header = heading(continued: false)
            if !page.isEmpty {
                let gap: CGFloat = 24
                let fullHeight = rows.reduce(header.height) { $0 + $1.height }
                let needed = fullHeight <= contentBottom - contentTop ? fullHeight : header.height + rows[0].height
                if space < gap + needed {
                    finishPage()
                } else {
                    add(Block(height: gap) { _ in })
                }
            }
            add(header)
            for row in rows {
                if row.height > space {
                    finishPage()
                    add(heading(continued: true))
                }
                add(row)
            }
        }
        pages.append(page)
        return pages
    }

    private static func drawPage(date: String, number: Int, total: Int) {
        UIColor.white.setFill()
        UIRectFill(paper)
        UIImage(named: "TurntableMark")?.draw(in: CGRect(x: margin, y: 36, width: 32, height: 32))
        label("Next Hit", font: headingFont(17), x: margin + 41, y: 52)
        label("Song requests", font: .systemFont(ofSize: 16, weight: .semibold),
              x: margin + width, y: 52, alignment: .right)
        rule(at: 80)
        rule(at: 732)
        label("Generated \(date)", font: .systemFont(ofSize: 10.5), x: margin, y: 749, color: secondary)
        label("Page \(number) of \(total)", font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
              x: margin + width, y: 749, alignment: .right)
    }

    private static func section(name: String, summary: String, empty: Bool, includeStatus: Bool) -> Block {
        let title = NSAttributedString(string: name, attributes: [.font: headingFont(19), .foregroundColor: ink])
        let titleHeight = measuredHeight(title, width: width)
        let details = NSAttributedString(string: summary, attributes: [
            .font: UIFont.systemFont(ofSize: 11.5, weight: .medium), .foregroundColor: secondary
        ])
        let detailsHeight = measuredHeight(details, width: width)
        let height = titleHeight + 6 + detailsHeight + (empty ? 0 : 38)
        return Block(height: height) { y in
            title.draw(with: CGRect(x: margin, y: y, width: width, height: titleHeight), options: options, context: nil)
            details.draw(with: CGRect(x: margin, y: y + titleHeight + 6, width: width, height: detailsHeight),
                         options: options, context: nil)
            guard !empty else { return }
            let band = CGRect(x: margin, y: y + height - 26, width: width, height: 26)
            bandColor.setFill()
            UIBezierPath(roundedRect: band, cornerRadius: 5).fill()
            let font = UIFont.systemFont(ofSize: 10.5, weight: .semibold)
            label("#", font: font, x: numberX, y: band.midY, alignment: .center)
            label("Song / Artist", font: font, x: titleX, y: band.midY)
            if includeStatus { label("Status", font: font, x: statusX, y: band.midY) }
            label("Requests", font: font, x: requestsX, y: band.midY, alignment: .center)
        }
    }

    private static func row(song: Song, number: Int, includeStatus: Bool) -> Block {
        let text = NSMutableAttributedString(string: song.displayTitle, attributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ink
        ])
        if let artist = song.displaySubtitle {
            text.append(NSAttributedString(string: "\n" + artist, attributes: [
                .font: UIFont.systemFont(ofSize: 11.5), .foregroundColor: secondary
            ]))
        }
        let textWidth = (includeStatus ? statusX - 14 : requestsX - 46) - titleX
        let textHeight = measuredHeight(text, width: textWidth)
        let height = max(36, textHeight + 16)
        return Block(height: height) { y in
            let top = y + (height - textHeight) / 2
            label("\(number)", font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                  x: numberX, y: top + 8, color: secondary, alignment: .center)
            text.draw(with: CGRect(x: titleX, y: top, width: textWidth, height: textHeight), options: options, context: nil)
            if includeStatus {
                label(song.status.label, font: .systemFont(ofSize: 11.5, weight: .medium), x: statusX, y: top + 8)
            }
            label("\(song.count)", font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                  x: requestsX, y: top + 8, alignment: .center)
            rule(at: y + height)
        }
    }

    private static func message(_ text: String) -> Block {
        Block(height: 44) { y in
            label(text, font: .systemFont(ofSize: 12.5), x: margin, y: y + 21, color: secondary)
            rule(at: y + 44)
        }
    }

    private static func headingFont(_ size: CGFloat) -> UIFont {
        UIFont(name: "Futura-Bold", size: size) ?? .boldSystemFont(ofSize: size)
    }

    private static func measuredHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let bounds = CGSize(width: width, height: .greatestFiniteMagnitude)
        return ceil(text.boundingRect(with: bounds, options: options, context: nil).height)
    }

    private static func label(_ text: String, font: UIFont, x: CGFloat, y: CGFloat,
                              color: UIColor? = nil, alignment: NSTextAlignment = .left) {
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color ?? ink])
        let size = string.size()
        let indent = alignment == .center ? size.width / 2 : (alignment == .right ? size.width : 0)
        string.draw(at: CGPoint(x: x - indent, y: y - size.height / 2))
    }

    private static func rule(at y: CGFloat) {
        secondary.withAlphaComponent(0.22).setFill()
        UIRectFill(CGRect(x: margin, y: y, width: width, height: 0.65))
    }
}

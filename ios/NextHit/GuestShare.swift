import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct GuestShareView: View {
    @Environment(\.boothPalette) private var palette
    let event: EventSummary
    var onOpenRequests: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false
    @State private var qr: UIImage?
    @State private var pdf: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        EventStatus(phase: event.state)
                        Text(event.name)
                            .font(Booth.type(24, relativeTo: .title2, strong: true))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        BoothMessage(text: instructions)
                        if event.state == .draft, let onOpenRequests {
                            Button("Open Requests", action: onOpenRequests)
                                .buttonStyle(BoothButtonStyle(prominent: true))
                                .padding(.top, 4)
                        }
                    }
                    .multilineTextAlignment(.center)

                    if let qr {
                        Image(uiImage: qr)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .frame(maxWidth: BoothLayout.qrWidth(widthClass))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityLabel("Guest QR code for \(event.name)")
                    }
                    if let error { BoothMessage(text: error, warning: true) }

                    VStack(spacing: 10) {
                        if let pdf {
                            ShareLink(item: pdf, preview: SharePreview("Guest QR code for \(event.name)")) {
                                Label("Share Printable PDF", systemImage: "doc.richtext")
                            }
                            .buttonStyle(BoothButtonStyle(prominent: event.state == .open))
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { linkButtons }
                            VStack(spacing: 10) { linkButtons }
                        }
                    }
                }
                .frame(maxWidth: BoothLayout.sharingWidth(widthClass))
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Booth.background.ignoresSafeArea())
            .navigationTitle("Guest Link & QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if typeSize < .xxLarge {
                    ToolbarItem(placement: .principal) { BoothBrand() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { prepare() }
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                copied = false
            }
        }
    }

    private var instructions: String {
        switch event.state {
        case .draft:
            "Guests can scan now. Tap Open Requests to let them send songs for \(event.durationLabel)."
        case .open:
            "Scan to request a song."
        case .closed:
            "Requests are paused. Resume them from the queue to use this same QR code."
        }
    }

    @ViewBuilder
    private var linkButtons: some View {
        Button {
            UIPasteboard.general.url = event.guestURL
            copied = true
            UIAccessibility.post(notification: .announcement, argument: "Guest link copied")
        } label: {
            Label {
                Text(copied ? "Copied" : "Copy Link")
            } icon: {
                Image(systemName: copied ? "checkmark.circle.fill" : "link")
                    .foregroundStyle(copied ? palette.color : Booth.ink)
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .animation(.easeOut(duration: 0.18), value: copied)
            }
        }
        .buttonStyle(BoothButtonStyle())
        ShareLink(item: event.guestURL) {
            Label("Share Link", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(BoothButtonStyle())
    }

    private func prepare() {
        guard qr == nil else { return }
        guard let image = GuestQR.image(for: event.guestURL) else {
            error = "Couldn’t create a QR code. You can still share the guest link."
            return
        }
        qr = image
        do {
            pdf = try GuestQR.printable(for: event, image: image)
        } catch {
            self.error = "Couldn’t prepare the printable PDF. You can still share the guest link."
        }
    }
}

enum GuestQR {
    static func image(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // Add four modules of clear space before scaling so the screen and print share the same margin.
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
            .cropped(to: output.extent.insetBy(dx: -4, dy: -4))
        let enlarged = output.composited(over: white).transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let graphics = context.createCGImage(enlarged, from: enlarged.extent) else { return nil }
        return UIImage(cgImage: graphics)
    }

    static func printable(for event: EventSummary, image: UIImage) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NextHitPrint", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Next-Hit-\(event.id).pdf")
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: file) { context in
            context.beginPage()
            UIColor.white.setFill()
            context.cgContext.fill(page)
            drawBrand(center: CGPoint(x: page.midX, y: 63))

            draw("Request a song", font: font(44, bold: true), in: CGRect(x: 36, y: 104, width: 540, height: 66))
            draw(event.name, font: font(24), in: CGRect(x: 48, y: 170, width: 516, height: 82))
            context.cgContext.interpolationQuality = .none
            image.draw(in: CGRect(x: 105, y: 252, width: 402, height: 402))

            draw("Scan with your camera", font: font(20, bold: true),
                 in: CGRect(x: 48, y: 654, width: 516, height: 36))
            let address = CGRect(x: 42, y: 696, width: 528, height: 48)
            draw(event.guestURL.absoluteString, font: .monospacedSystemFont(ofSize: 12, weight: .medium), in: address)
            context.setURL(event.guestURL, for: address)
        }
        return file
    }

    private static func font(_ size: CGFloat, bold: Bool = false) -> UIFont {
        UIFont(name: bold ? "Futura-Bold" : "Futura-Medium", size: size)
            ?? .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    }

    private static func drawBrand(center: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font(20, bold: true), .foregroundColor: UIColor.black]
        let brand = "Next Hit" as NSString
        let size = brand.size(withAttributes: attributes)
        let x = center.x - (size.width + 44) / 2
        UIImage(named: "TurntableMark")?.draw(in: CGRect(x: x, y: center.y - 17, width: 34, height: 34))
        brand.draw(at: CGPoint(x: x + 44, y: center.y - size.height / 2), withAttributes: attributes)
    }

    private static func draw(_ text: String, font: UIFont, in rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let limit = CGSize(width: rect.width, height: .greatestFiniteMagnitude)
        // Long event names may span several lines. Fit them above the QR without clipping.
        for size in stride(from: font.pointSize, through: 9, by: -1) {
            let string = NSAttributedString(string: text, attributes: [
                .font: font.withSize(size), .foregroundColor: UIColor.black, .paragraphStyle: paragraph
            ])
            let height = ceil(string.boundingRect(with: limit, options: options, context: nil).height)
            guard height <= rect.height else { continue }
            string.draw(with: rect.insetBy(dx: 0, dy: (rect.height - height) / 2), options: options, context: nil)
            break
        }
    }
}

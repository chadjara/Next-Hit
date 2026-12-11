import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct GuestShareView: View {
    let event: EventSummary
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var qr: UIImage?
    @State private var pdf: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(event.name)
                        .font(Booth.type(24, relativeTo: .title2, strong: true))
                        .accessibilityAddTraits(.isHeader)
                    if event.state == .draft {
                        BoothMessage(text: "You can share this now. Guests can send songs once you open requests.")
                    } else if event.state == .closed {
                        BoothMessage(text: "This code opens the closed request page.")
                    }
                    if let qr {
                        Image(uiImage: qr)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFit()
                            .padding(14)
                            .frame(maxWidth: 240)
                            .background(.white, in: RoundedRectangle(cornerRadius: 7))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Guest QR code for \(event.name)")
                    }
                    Button(copied ? "Guest Link Copied" : "Copy Guest Link") {
                        UIPasteboard.general.url = event.guestURL
                        copied = true
                    }
                    .buttonStyle(BoothButtonStyle())
                    ShareLink(item: event.guestURL) { Text("Share Guest Link") }
                        .buttonStyle(BoothButtonStyle())
                    if let pdf {
                        ShareLink(item: pdf, preview: SharePreview("Guest QR code for \(event.name)")) {
                            Text("Share Printable QR PDF")
                        }
                        .buttonStyle(BoothButtonStyle(prominent: true))
                    }
                    if let error { BoothMessage(text: error, warning: true) }
                }
                .padding(20)
            }
            .background(Booth.background.ignoresSafeArea())
            .navigationTitle("Guest Link & QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { prepare() }
        }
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
        let enlarged = output.transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let graphics = context.createCGImage(enlarged, from: enlarged.extent) else { return nil }
        return UIImage(cgImage: graphics)
    }

    static func printable(for event: EventSummary, image: UIImage) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NextHitPrint", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Next-Hit-\(event.id).pdf")
        let page = CGRect(x: 0, y: 0, width: 595, height: 792)
        let titleFont = UIFont(name: "Futura-Bold", size: 30) ?? .boldSystemFont(ofSize: 30)
        let bodyFont = UIFont(name: "Futura-Medium", size: 17) ?? .systemFont(ofSize: 17)
        try UIGraphicsPDFRenderer(bounds: page).writePDF(to: file) { context in
            context.beginPage()
            UIColor.white.setFill()
            context.cgContext.fill(page)
            draw("Next Hit", font: bodyFont, at: CGRect(x: 48, y: 64, width: 499, height: 28))
            draw(event.name, font: titleFont, at: CGRect(x: 48, y: 111, width: 499, height: 105))
            draw("Scan to request a song", font: bodyFont, at: CGRect(x: 48, y: 220, width: 499, height: 28))
            context.cgContext.interpolationQuality = .none
            image.draw(in: CGRect(x: 157, y: 273, width: 281, height: 281))
            draw(event.guestURL.absoluteString, font: .monospacedSystemFont(ofSize: 10, weight: .regular),
                 at: CGRect(x: 48, y: 598, width: 499, height: 80))
        }
        return file
    }

    private static func draw(_ text: String, font: UIFont, at rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byCharWrapping
        (text as NSString).draw(
            with: rect,
            options: [.usesLineFragmentOrigin],
            attributes: [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: paragraph],
            context: nil
        )
    }
}

import SwiftUI
import AppKit

/// 报告导出：把 ReportDocumentView 渲染成 PNG 长图或 PDF，走 NSSavePanel 让用户选择保存位置。
/// ImageRenderer 是 macOS 13+，这里用 NSHostingView + AppKit 渲染覆盖 macOS 12+。
@MainActor
enum ReportExporter {

    enum Format { case png, pdf }

    static func export(profile: DeviceProfile?, report: MacCheckReport, format: Format) {
        let doc = ReportDocumentView(profile: profile, report: report)
        let hosting = NSHostingView(rootView: doc)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let base = L("MacCheck-验机报告-\(fileTimestamp(report.generatedAt))", "MacCheck-Report-\(fileTimestamp(report.generatedAt))")

        switch format {
        case .png:
            guard let data = renderPNG(hosting, scale: 2.0) else { return }
            save(data: data, suggestedName: base + ".png", type: "png")

        case .pdf:
            let pdfData = NSMutableData()
            renderPDF(hosting, into: pdfData)
            save(data: pdfData as Data, suggestedName: base + ".pdf", type: "pdf")
        }
    }

    /// Retina PNG：按 scale 放大位图后渲染 hosting view 图层。
    private static func renderPNG(_ hosting: NSHostingView<ReportDocumentView>, scale: CGFloat) -> Data? {
        let pixelSize = NSSize(width: hosting.bounds.width * scale, height: hosting.bounds.height * scale)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(pixelSize.width),
            pixelsHigh: Int(pixelSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: scale, y: scale)
        hosting.layer?.render(in: ctx.cgContext)
        NSGraphicsContext.restoreGraphicsState()

        return bitmap.representation(using: .png, properties: [:])
    }

    /// PDF：CoreGraphics 建 PDF 上下文，渲染 hosting view 图层。
    private static func renderPDF(_ hosting: NSHostingView<ReportDocumentView>, into data: NSMutableData) {
        var mediaBox = CGRect(origin: .zero, size: hosting.bounds.size)
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }
        ctx.beginPDFPage(nil)
        hosting.layer?.render(in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: date)
    }

    private static func save(data: Data, suggestedName: String, type: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url)
        }
    }
}

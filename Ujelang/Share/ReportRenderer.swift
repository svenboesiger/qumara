import CoreGraphics
import CoreTransferable
import SwiftUI
import UjelangCore
import UniformTypeIdentifiers

/// Lays a `ReportContent` out on paper and writes the pages into one PDF.
@MainActor
enum ReportRenderer {
    /// US Letter in points.
    static let letter = CGSize(width: 612, height: 792)
    /// A4 in points.
    static let a4 = CGSize(width: 595, height: 842)
    /// The regions that print on Letter; everywhere else it is A4.
    private static let letterRegions: Set<String> = ["US", "CA", "MX"]

    static func pageSize(locale: Locale) -> CGSize {
        letterRegions.contains(locale.region?.identifier ?? "") ? letter : a4
    }

    static func pages(for content: ReportContent) -> [ReportPage] {
        content.pages
    }

    /// One page as it goes into the PDF: light, at the default text size, on paper of `pageSize`.
    /// - Parameter timeZone: the zone the footer's dates are days of.
    static func pageView(
        _ page: ReportPage, of content: ReportContent, pageNumber: Int, pageCount: Int, pageSize: CGSize,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> some View {
        ReportPageView(content: content, page: page, pageNumber: pageNumber, pageCount: pageCount, size: pageSize)
            .environment(\.colorScheme, .light)
            .environment(\.timeZone, timeZone)
            .dynamicTypeSize(.large)
    }

    /// The report as a PDF with one page per `pages(for:)`; `nil` when the PDF can't be written or a page is missing.
    /// The views are drawn into the PDF, not as pictures, so its text can be selected and read.
    ///
    /// `locale` picks the paper only: Letter or A4 after its region. The report's words are in the app's language
    /// and its numbers and dates in the device's formats, like every screen of the app. `timeZone` is the zone the
    /// footer's dates are days of: the device's.
    static func pdf(_ content: ReportContent, locale: Locale = .current, timeZone: TimeZone = .autoupdatingCurrent) -> Data? {
        let pages = pages(for: content)
        let size = pageSize(locale: locale)
        return document(pageCount: pages.count, pageSize: size, title: "\(content.siteName) – \(content.rangeTitle)") { index, pdf in
            let renderer = ImageRenderer(
                content: pageView(
                    pages[index], of: content, pageNumber: index + 1, pageCount: pages.count, pageSize: size, timeZone: timeZone
                )
            )
            renderer.proposedSize = ProposedViewSize(size)
            // Layout snaps to the renderer's pixels: at one per point a hairline between two rows can end up with no
            // height at all. Four per point keeps the report's 0.75 pt lines.
            renderer.scale = 4
            var isDrawn = false
            renderer.render { _, draw in
                pdf.beginPDFPage(nil)
                draw(pdf)
                pdf.endPDFPage()
                isDrawn = true
            }
            return isDrawn
        }
    }

    /// A PDF of `pageCount` pages of one size. `drawPage` gets the page's index and the PDF's context, begins and
    /// ends the page in it, and says whether it did. `nil` when the file can't be written, has no page, or does not
    /// have every page.
    static func document(
        pageCount: Int, pageSize: CGSize, title: String, drawPage: (Int, CGContext) -> Bool
    ) -> Data? {
        var mediaBox = CGRect(origin: .zero, size: pageSize)
        let data = NSMutableData()
        let information = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Qumara"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, information)
        else {
            return nil
        }
        var isWhole = pageCount > 0
        for index in 0 ..< pageCount where !drawPage(index, pdf) {
            isWhole = false
        }
        pdf.closePDF()
        // A page that was not drawn is missing from the file: a report with fewer pages than it names is not shared.
        guard isWhole, let provider = CGDataProvider(data: data as CFData),
              CGPDFDocument(provider)?.numberOfPages == pageCount
        else {
            return nil
        }
        return data as Data
    }
}

/// The report as a file for the share sheet, made and written to a temporary folder only when it is shared.
struct ReportPDFFile: Transferable {
    let content: ReportContent
    let fileName: String

    init(content: ReportContent, fileName: String? = nil) {
        self.content = content
        self.fileName = fileName ?? content.fileName(reportName: String(localized: "Report"), fileExtension: "pdf")
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { file in
            guard let data = await ReportRenderer.pdf(file.content) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("report-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.fileName)
            try data.write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

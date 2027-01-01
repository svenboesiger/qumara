import Foundation
import Testing
@testable import UjelangCore

@Suite("CSV export")
struct CSVExporterTests {
    @Test func quotesFieldsPerRFC4180() {
        let csv = CSVExporter.csv(
            header: ["Label", "Visits"],
            rows: [
                ["a,b", "1"],
                ["say \"hi\"", "2"],
                ["line\nbreak", "3"],
                ["plain", "4"],
            ]
        )
        #expect(csv == "Label,Visits\r\n\"a,b\",1\r\n\"say \"\"hi\"\"\",2\r\n\"line\nbreak\",3\r\nplain,4\r\n")
    }

    @Test func neutralizesSpreadsheetFormulas() {
        #expect(CSVExporter.cell("=SUM(A1:A9)") == "'=SUM(A1:A9)")
        #expect(CSVExporter.cell("+41 44 000 00 00") == "'+41 44 000 00 00")
        #expect(CSVExporter.cell("-2+3") == "'-2+3")
        #expect(CSVExporter.cell("@cmd") == "'@cmd")
        #expect(CSVExporter.cell("\t=1") == "'\t=1")
        // Prefixed first, then quoted when needed.
        #expect(CSVExporter.cell("=HYPERLINK(\"x\",\"y\")") == "\"'=HYPERLINK(\"\"x\"\",\"\"y\"\")\"")
        #expect(CSVExporter.cell("/blog/=draft") == "/blog/=draft")
        #expect(CSVExporter.cell("") == "")
    }

    @Test func breakdownExportHasRankShareAndOptionalCode() {
        let rows = [
            RankedRow(id: "ch", label: "Switzerland", value: 795, code: "ch"),
            RankedRow(id: "de", label: "=Germany", value: 312, code: "de"),
        ]
        let csv = CSVExporter.breakdownCSV(
            rows: rows,
            itemHeader: "Country",
            valueHeader: "Visits",
            shareHeader: "Share %",
            codeHeader: "Code",
            total: 1420
        )
        #expect(csv == "Rank,Country,Code,Visits,Share %\r\n1,Switzerland,ch,795,56.0\r\n2,'=Germany,de,312,22.0\r\n")

        let pages = CSVExporter.breakdownCSV(
            rows: [RankedRow(id: "/", label: "/", value: 7)],
            itemHeader: "Page",
            valueHeader: "Hits",
            shareHeader: "Share %",
            codeHeader: "Code",
            total: nil
        )
        #expect(pages == "Rank,Page,Hits,Share %\r\n1,/,7,100.0\r\n")
    }

    @Test func fileNamesAreSafeAndDescribeTheRange() throws {
        #expect(
            CSVExporter.fileName(site: "Alpenblog / Main", range: .preset(.last7), report: "Top Pages")
                == "Qumara-Alpenblog-Main-last7-Top-Pages.csv"
        )
        let custom = try #require(DashboardRange.custom(
            from: DayStamp(year: 2026, month: 12, day: 1),
            to: DayStamp(year: 2026, month: 12, day: 14),
            today: DayStamp(year: 2026, month: 12, day: 21)
        ))
        #expect(
            CSVExporter.fileName(site: "Zürich Café", range: custom, report: "Top Countries")
                == "Qumara-Zürich-Café-2026-12-01_2026-12-14-Top-Countries.csv"
        )
        #expect(CSVExporter.fileName(site: "///", range: .preset(.today), report: "") == "Qumara-site-today-report.csv")
        // A custom dimension's name can have 255 characters, more than a file name takes.
        let long = CSVExporter.fileName(site: "Site", range: .preset(.today), report: String(repeating: "ä", count: 255))
        #expect(long.utf8.count <= 255 && long.hasSuffix(".csv"))
    }

    @Test func aPictureOfAYearIsNamedAfterTheSite() {
        #expect(CSVExporter.pictureName(site: "Zürich Café / Main", year: 2026) == "Qumara-Zürich-Café-Main-2026.png")
        #expect(CSVExporter.pictureName(site: "///", year: 2026) == "Qumara-site-2026.png")
    }

    @Test func fileNameTakesAnExtension() {
        #expect(
            CSVExporter.fileName(site: "Alpenblog", range: .preset(.last7), report: "summary", fileExtension: "pdf")
                == "Qumara-Alpenblog-last7-summary.pdf"
        )
        #expect(CSVExporter.fileName(site: "Alpenblog", range: .preset(.last7), report: "summary").hasSuffix(".csv"))
        // The extension is the caller's, not the server's, but a dot or a slash in it must not change the name's shape.
        #expect(
            CSVExporter.fileName(site: "Alpenblog", range: .preset(.last7), report: "summary", fileExtension: "../p.d/f")
                == "Qumara-Alpenblog-last7-summary.pdf"
        )
        #expect(CSVExporter.fileName(site: "Alpenblog", range: .preset(.last7), report: "summary", fileExtension: "")
            == "Qumara-Alpenblog-last7-summary.csv")
    }
}

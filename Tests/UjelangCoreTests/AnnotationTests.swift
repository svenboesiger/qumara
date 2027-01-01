import Foundation
import Testing
@testable import UjelangCore

@Suite("Chart annotations")
struct AnnotationTests {
    /// Documented shape: annotations nested under the site id.
    static let bySite = #"""
    {"1":[
      {"date":"2026-12-10","note":"Newsletter sent","starred":"1","user":"anna","idNote":"3","canEditOrDelete":false},
      {"date":"2026-12-14","note":"Server move","starred":0,"user":"ben","idNote":"4"}
    ]}
    """#
    /// Some versions nest by date as well for multi-period requests.
    static let bySiteAndDate = #"""
    {"1":{"2026-12-10":[{"date":"2026-12-10","note":"Newsletter sent","starred":true}],"2026-12-11":[]}}
    """#

    @Test func decodesEveryNestingTolerantly() throws {
        let a = try JSONDecoder().decode(ChartAnnotationList.self, from: Data(Self.bySite.utf8)).annotations
        #expect(a == [
            ChartAnnotation(dateKey: "2026-12-10", note: "Newsletter sent", starred: true),
            ChartAnnotation(dateKey: "2026-12-14", note: "Server move", starred: false),
        ])
        let b = try JSONDecoder().decode(ChartAnnotationList.self, from: Data(Self.bySiteAndDate.utf8)).annotations
        #expect(b == [ChartAnnotation(dateKey: "2026-12-10", note: "Newsletter sent", starred: true)])

        let flat = #"[{"date":"2026-12-12 00:00:00","note":"  Sale  "},{"date":"bad","note":"x"},{"note":"no date"}]"#
        #expect(try JSONDecoder().decode(ChartAnnotationList.self, from: Data(flat.utf8)).annotations
            == [ChartAnnotation(dateKey: "2026-12-12", note: "Sale", starred: false)])
        #expect(try JSONDecoder().decode(ChartAnnotationList.self, from: Data("[]".utf8)).annotations.isEmpty)
        #expect(try JSONDecoder().decode(ChartAnnotationList.self, from: Data(#"{"1":[]}"#.utf8)).annotations.isEmpty)
    }

    @Test func annotationsLandInTheirChartBucket() {
        let notes = [
            ChartAnnotation(dateKey: "2026-12-10", note: "a", starred: false),
            ChartAnnotation(dateKey: "2026-12-14", note: "b", starred: true),
            ChartAnnotation(dateKey: "2026-11-02", note: "c", starred: false),
            ChartAnnotation(dateKey: "2025-01-01", note: "outside", starred: false),
        ]
        let days = ["2026-12-09", "2026-12-10", "2026-12-14"].map { SparklinePoint(dateKey: $0, visits: 1) }
        let byDay = ChartAnnotation.byBucket(notes, in: days)
        #expect(byDay["2026-12-10"]?.map(\.note) == ["a"])
        #expect(byDay["2026-12-14"]?.map(\.note) == ["b"])
        #expect(byDay.count == 2)

        let months = ["2026-11", "2026-12"].map { SparklinePoint(dateKey: $0, visits: 1) }
        let byMonth = ChartAnnotation.byBucket(notes, in: months)
        #expect(byMonth["2026-12"]?.map(\.note) == ["a", "b"])
        #expect(byMonth["2026-11"]?.map(\.note) == ["c"])

        let weeks = ["2026-12-07,2026-12-13", "2026-12-14,2026-12-20"].map { SparklinePoint(dateKey: $0, visits: 1) }
        let byWeek = ChartAnnotation.byBucket(notes, in: weeks)
        #expect(byWeek["2026-12-07,2026-12-13"]?.map(\.note) == ["a"])
        #expect(byWeek["2026-12-14,2026-12-20"]?.map(\.note) == ["b"])
    }

    @Test func dashboardFetchesAnnotationsForTheChartWindowAndToleratesFailure() async throws {
        let failAnnotations = FailSwitch()
        let transport = MockHTTPTransport { request in
            let query = queryDictionary(from: request.url)
            switch query["method"] {
            case "Annotations.getAll":
                if failAnnotations.isOn {
                    return (Data(#"{"result":"error","message":"The plugin Annotations is not activated."}"#.utf8), 200)
                }
                return (Data(Self.bySite.utf8), 200)
            case "VisitsSummary.get":
                if query["date"]?.hasPrefix("last") == true {
                    return (Data(#"{"2026-12-10":{"nb_visits":4},"2026-12-14":{"nb_visits":5}}"#.utf8), 200)
                }
                return (Data(#"{"nb_visits":"9"}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
        let client = MatomoAPIClient(transport: transport)
        let snapshot = try await client.fetchSiteDashboard(profile: makeProfile(), token: "t", siteID: 1, range: .preset(.last7))
        #expect(snapshot.annotations?.count == 2)
        let annotationQuery = await transport.recordedRequests()
            .map { queryDictionary(from: $0.url) }
            .first { $0["method"] == "Annotations.getAll" }
        #expect(annotationQuery?["idSite"] == "1")
        #expect(annotationQuery?["period"] == "day")
        #expect(annotationQuery?["date"] == "today", "the method can't read last7")
        #expect(annotationQuery?["lastN"] == "7")
        #expect(annotationQuery?["segment"] == nil, "annotations are never segmented")

        failAnnotations.isOn = true
        let without = try await client.fetchSiteDashboard(profile: makeProfile(), token: "t", siteID: 1, range: .preset(.last7))
        #expect(without.annotations == nil, "a failure is silent")
        #expect(without.summary == snapshot.summary, "the rest of the dashboard is unaffected")
        #expect(without.incompleteSections == nil)
    }

    @Test func snapshotsKeepAnnotationsAndOldCachesDecodeWithout() throws {
        let snapshot = DemoDataProvider.dashboardSnapshot(siteID: 1, range: .preset(.last30))
        #expect(!(snapshot.annotations ?? []).isEmpty, "the demo has annotations")
        let roundTrip = try JSONDecoder().decode(SiteDashboardSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(roundTrip.annotations == snapshot.annotations)
        #expect(ChartAnnotation.byBucket(snapshot.annotations ?? [], in: snapshot.sparkline).count == snapshot.annotations?.count)

        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        object.removeValue(forKey: "annotations")
        let legacy = try JSONDecoder().decode(SiteDashboardSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.annotations == nil)
    }
}

final class FailSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var isOn: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

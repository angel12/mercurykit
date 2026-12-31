import Foundation
import Testing

@testable import MercuryKit

/// The dashboard's cron routes: paths, bodies and row decoding, against rows
/// shaped as `hermes_cli/web_routers/cron.py` builds them.
@Suite("Routines API", .timeLimit(.minutes(1)))
struct RoutinesAPITests {
    static let job = #"""
        {"id":"j1","name":"[bot:sol] Digest","prompt":"Summarise my inbox","skills":["mail"],
         "schedule":{"kind":"cron","expr":"0 9 * * *","display":"0 9 * * *"},
         "schedule_display":"every day at 9am","timezone":"America/Denver","enabled":true,
         "state":"scheduled","last_status":"error","last_error":"no model","no_agent":false,
         "deliver":"inbox","latest_execution":{"id":"e1","status":"completed"},"live_execution":null}
        """#

    private func call<T>(
        _ reply: RoutedHTTPServer.Response, _ body: (HermesRESTClient) async throws -> T
    ) async throws -> (T, RoutedHTTPServer.Request) {
        let server = try await RoutedHTTPServer.start { _ in reply }
        defer { server.stop() }
        let client = HermesRESTClient(
            endpoint: try ServerEndpoint.parse("http://127.0.0.1:\(server.port)").endpoint, token: "tok")
        let value = try await body(client)
        return (value, try #require(server.requests.last))
    }

    private func json(_ request: RoutedHTTPServer.Request) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: request.body)
    }

    @Test func listDecodesTheFullRow() async throws {
        let (jobs, request) = try await call(.init(200, "[\(Self.job)]")) {
            try await $0.cronJobs(profile: "sol")
        }
        #expect(request.method == "GET")
        #expect(request.path == "/api/cron/jobs?profile=sol")
        let job = try #require(jobs.first)
        #expect(job.prompt == "Summarise my inbox")
        #expect(job.schedule == "every day at 9am")
        #expect(job.scheduleSpec == .cron("0 9 * * *"))
        #expect(job.timezone == "America/Denver")
        #expect(job.skills == ["mail"])
        #expect(job.lastError == "no model")
        #expect(job.displayName == "Digest")
        #expect(job.nameTag == "[bot:sol]")
        #expect(!job.isScriptOnly)
        #expect(!job.isRunning)
    }

    @Test(arguments: [
        #""latest_execution":{"id":"e","status":"running"}"#,
        #""latest_execution":{"id":"e","status":"claimed"}"#,
        #""latest_execution":{"id":"e","status":"failed"},"live_execution":{"id":"d","status":"running"}"#,
    ])
    func aClaimedOrLiveRunIsRunning(fields: String) throws {
        let row = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"id":"j",\#(fields)}"#.utf8))
        #expect(try #require(CronJob(json: row)).isRunning)
    }

    @Test func socketRowsStillDecode() throws {
        let job = try #require(CronJob(json: ["job_id": "j", "name": "Digest", "schedule": "every 60m"]))
        #expect(job.schedule == "every 60m")
        #expect(job.scheduleSpec == nil)
        #expect(job.nameTag == "")
    }

    @Test func schedulesOfEachKind() {
        #expect(CronSchedule(json: ["kind": "interval", "minutes": 60]) == .interval(minutes: 60))
        #expect(CronSchedule(json: ["kind": "once", "run_at": "2027-01-02T09:00:00-07:00"])
            == .once("2027-01-02T09:00:00-07:00"))
        #expect(CronSchedule(json: ["kind": "lunar"]) == nil)
    }

    @Test func runsDecodeSessionsAndScriptOutput() async throws {
        let body = #"""
            {"limit":20,"runs":[
             {"id":"local-1","source":"cron","title":"Digest","started_at":1700000000,"ended_at":null,"scheduler_owned":true},
             {"id":"cron_j1_20261230_090000","source":"cron","title":"Digest","started_at":1700000000,"ended_at":1700000060,
              "execution_outcome":{"status":"completed","delivery_outcome":"failed"}},
             {"id":"local-2","source":"cron","title":"Digest","started_at":1700000000,"ended_at":1700000060,
              "execution_outcome":{"status":"completed"}},
             {"id":"cron_output:j1:exec:0","source":"cron_output","title":"FAILED · exit code 2","started_at":1700000000,"ended_at":1700000000},
             {"id":"cron_output:j1:x","source":"cron_output","title":"3 files synced · ok","preview":"3 files synced","started_at":1700000000},
             {"id":"local-3","source":"cron","title":"Dead","started_at":1700000000,"ended_at":null,"scheduler_owned":false,"is_active":true}
            ]}
            """#
        let (runs, request) = try await call(.init(200, body)) {
            try await $0.cronJobRuns(jobID: "a/b", profile: "sol", limit: 20)
        }
        #expect(request.path == "/api/cron/jobs/a%2Fb/runs?profile=sol&limit=20")
        #expect(runs.map(\.outcome) == [.running, .notDelivered, .succeeded, .failed, nil, nil])
        #expect(
            runs.map(\.sessionID)
                == ["local-1", "cron_j1_20261230_090000", "local-2", nil, nil, "local-3"])
        #expect(runs[3].reason == "exit code 2")
        #expect(runs[1].endedAt?.timeIntervalSince(runs[1].startedAt!) == 60)
    }

    @Test func createSendsOnlyTheGivenFields() async throws {
        let (job, request) = try await call(.init(200, Self.job)) {
            try await $0.createCronJob(
                CronJobFields(prompt: "Hi", schedule: "0 9 * * *", deliver: "inbox"), profile: "sol")
        }
        #expect(job.jobID == "j1")
        #expect(request.method == "POST")
        #expect(request.path == "/api/cron/jobs?profile=sol")
        #expect(try json(request) == ["prompt": "Hi", "schedule": "0 9 * * *", "deliver": "inbox"])
    }

    @Test func updateWrapsOnlyTheChangedFields() async throws {
        let (_, request) = try await call(.init(200, Self.job)) {
            try await $0.updateCronJob(jobID: "j1", fields: CronJobFields(name: "New"), profile: "sol")
        }
        #expect(request.method == "PUT")
        #expect(request.path == "/api/cron/jobs/j1?profile=sol")
        #expect(try json(request) == ["updates": ["name": "New"]])
    }

    @Test func runAndStop() async throws {
        let (_, run) = try await call(.init(200, Self.job)) {
            try await $0.runCronJob(jobID: "j1", profile: "sol")
        }
        #expect(run.method == "POST")
        #expect(run.path == "/api/cron/jobs/j1/trigger?profile=sol")
        let (stopped, stop) = try await call(.init(200, #"{"job_id":"j1","cancelled":true}"#)) {
            try await $0.stopCronJobRun(jobID: "j1", profile: "sol")
        }
        #expect(stopped)
        #expect(stop.path == "/api/cron/jobs/j1/cancel?profile=sol")
    }

    @Test func aRefusedScheduleKeepsTheServersReason() async throws {
        await #expect {
            _ = try await call(.init(400, #"{"detail":"Invalid schedule 'soon'"}"#)) {
                try await $0.createCronJob(CronJobFields(prompt: "x", schedule: "soon"), profile: "sol")
            }
        } throws: { error in
            guard case HermesError.httpError(status: 400, detail: let detail) = error else { return false }
            return detail == "Invalid schedule 'soon'"
        }
    }

    @Test func deliveryTargetsSayWhichAreReady() async throws {
        let (targets, request) = try await call(
            .init(200, #"{"targets":[{"id":"local","name":"Local","home_target_set":true},{"id":"matrix","name":"Matrix","home_target_set":false}]}"#)
        ) { try await $0.cronDeliveryTargets(profile: "sol") }
        #expect(request.path == "/api/cron/delivery-targets?profile=sol")
        #expect(
            targets == [
                CronDeliveryTarget(id: "local", name: "Local"),
                CronDeliveryTarget(id: "matrix", name: "Matrix", isReady: false),
            ])
    }
}

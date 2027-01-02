import Foundation
import Testing
@testable import LiberttyApp

struct WorkbenchTests {
    @Test func planRequiresAnAcyclicGraphAndDistinctJobs() throws {
        let task = TeamPlan.Job(id: "build", command: ["make"], worktree: true)
        let review = TeamPlan.Job(id: "review", command: ["check"], reviewOf: "build")
        try TeamPlan(tasks: [review, task]).validate()
        #expect(throws: AutomationAPI.Usage.self) { try TeamPlan(tasks: [review]).validate() }
        #expect(throws: AutomationAPI.Usage.self) { try TeamPlan(tasks: [task, task]).validate() }
        var cycle = task
        cycle.needs = [review.id]
        #expect(throws: AutomationAPI.Usage.self) { try TeamPlan(tasks: [cycle, review]).validate() }
    }

    @Test func projectValidationPrecedesLaunch() throws {
        let dir = FileManager.default.temporaryDirectory
        let shell = ProjectTemplate.Pane(command: ["echo", "two words"])
        let split = ProjectTemplate.Pane(axis: "v", children: [shell, .init(block: "inbox")])
        var project = ProjectTemplate(name: "Example", tabs: [.init(root: split)])
        #expect(try project.validate(in: dir).count == 1)
        project.tabs.append(.init(root: .init(cwd: "../")))
        #expect(throws: AutomationAPI.Usage.self) { try project.validate(in: dir) }
        project.tabs[1] = .init(root: .init(axis: "v", children: [shell]))
        #expect(throws: AutomationAPI.Usage.self) { try project.validate(in: dir) }
    }

    @Test func numberedChoicesKeepTheirOriginalKeys() {
        let choices = AgentInboxBlock.choices("Proceed?\n› 1. Yes\n  2. For this session\n  3. No\n")
        #expect(choices.map { $0["key"] } == ["1", "2", "3"])
        #expect(AgentInboxBlock.choices("1. Task\n3. Another task").isEmpty)
    }

    @Test func blockNamesDoNotShadowExistingToolsOrEscapeTheDirectory() {
        #expect(BlockPackage.valid("team-status"))
        for bad in ["git", "inbox", "browser", "a/b", "../panel", "", "Tool"] {
            #expect(!BlockPackage.valid(bad))
        }
    }
}

import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation

extension BridgeServiceAppModel {
  func loadProjectProgress() {
    guard let client, connectionState == .connected else { return }
    Task { [weak self] in await self?.refreshProjectProgress(using: client) }
  }

  /// Reads every project's summary and the selected project's detail. Reads are best effort:
  /// a failure keeps what is shown, and an older service simply leaves progress empty.
  func refreshProjectProgress(using client: any BridgeServiceClientProtocol) async {
    guard !isReadingProjectProgress else {
      projectProgressReadPending = true
      return
    }
    isReadingProjectProgress = true
    defer { isReadingProjectProgress = false }
    repeat {
      projectProgressReadPending = false
      await readProjectProgress(using: client)
    } while projectProgressReadPending && connectionState == .connected
  }

  private func readProjectProgress(using client: any BridgeServiceClientProtocol) async {
    projectProgressGeneration &+= 1
    let generation = projectProgressGeneration
    let projectID = selectedProjectID
    do {
      let list = try await client.projectProgressList()
      guard generation == projectProgressGeneration else { return }
      projectProgressSupported = true
      if projectProgress != list.projects { projectProgress = list.projects }
      guard let projectID else { return }
      let detail = try await client.projectProgress(projectID: projectID)
      guard generation == projectProgressGeneration, selectedProjectID == projectID else { return }
      if projectProgressDetail != detail { projectProgressDetail = detail }
    } catch BridgeServiceClientError.serviceRestartRequired {
      projectProgressSupported = false
    } catch {
      // Transient failures keep the previous progress on screen.
    }
  }

  func updateProjectPlan(_ request: IPCProjectPlanUpdateRequest) {
    runMutation { [weak self] client in
      guard let self else { return }
      do {
        let plan = try await client.updateProjectPlan(request)
        self.applyProjectPlan(plan)
      } catch BridgeServiceIPCCodecError.remoteError(let remote)
        where remote.code == "project_plan_conflict"
      {
        await self.refreshProjectProgress(using: client)
        throw ProjectPlanConflict()
      }
      await self.refreshProjectProgress(using: client)
    }
  }

  private func applyProjectPlan(_ plan: MCPProjectPlan) {
    guard let detail = projectProgressDetail, detail.plan.projectID == plan.projectID else {
      return
    }
    projectProgressDetail = BridgeProjectProgressDetail(
      summary: detail.summary, changes: detail.changes, timeline: detail.timeline, plan: plan)
  }
}

struct ProjectPlanConflict: LocalizedError {
  var errorDescription: String? { "计划已在其他地方被修改，已重新载入，请再试一次。" }
}

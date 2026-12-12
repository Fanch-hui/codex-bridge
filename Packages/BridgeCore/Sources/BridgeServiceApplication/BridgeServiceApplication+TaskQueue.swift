import BridgeAgentCore
import BridgeMCP
import BridgeServiceCore
import Foundation

private enum QueuedModelAvailability: Sendable {
  case available
  case unavailable
  case invalid
}

extension BridgeServiceApplication {
  public func startTaskQueueProcessor() {
    guard taskQueueProcessor == nil else { return }
    let taskChanges = tasks.changes.subscribe()
    let workspaceChanges = workspaceGate.changes.subscribe()
    taskQueueProcessor = Task { [weak self] in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { [weak self] in
          for await _ in taskChanges {
            guard !Task.isCancelled, let self else { return }
            await self.requestQueuedTaskDrain()
          }
        }
        group.addTask { [weak self] in
          for await _ in workspaceChanges {
            guard !Task.isCancelled, let self else { return }
            await self.requestQueuedTaskDrain()
          }
        }
        await group.waitForAll()
      }
    }
    requestQueuedTaskDrain()
  }

  public func stopTaskQueueProcessor() {
    taskQueueProcessor?.cancel()
    taskQueueProcessor = nil
    taskQueueDrainRequested = false
  }

  func drainQueuedTasks() async {
    await requestQueuedTaskDrain().value
  }

  // Task, workspace, and catalog updates all wake the same drain. Remember any
  // wake-up received during a pass so that changes after its query are not lost.
  @discardableResult
  func requestQueuedTaskDrain() -> Task<Void, Never> {
    taskQueueDrainRequested = true
    if let taskQueueDrain { return taskQueueDrain }
    let drain = Task { [weak self] in
      guard let self else { return }
      await self.processQueuedTaskDrains()
    }
    taskQueueDrain = drain
    return drain
  }

  private func processQueuedTaskDrains() async {
    defer { taskQueueDrain = nil }
    while taskQueueDrainRequested {
      taskQueueDrainRequested = false
      await drainQueuedTasksOnce()
    }
  }

  private func drainQueuedTasksOnce() async {
    guard let queued = try? await tasks.queuedTasks(limit: 500) else { return }
    for task in queued {
      do {
        guard try await tasks.hasProjectWriteCapacity(projectID: task.projectID) else {
          continue
        }
      } catch {
        continue
      }
      do {
        guard try await workspaceGate.workspaceBusyDetail(projectID: task.projectID) == nil else {
          continue
        }
      } catch {
        continue
      }
      guard await recheckQueuedTask(task) else { continue }
      guard let admitted = await promoteQueuedTask(task) else {
        continue
      }
      do {
        if admitted.requiresLocalStartApproval {
          if try await settings.taskStartApprovalMode() == .auto {
            try await approveAndStartTask(admitted.id, automatically: true)
          }
        } else {
          try await approveAndStartTask(
            admitted.id,
            summary: "The local App submitted this queued provider invocation."
          )
        }
      } catch {
        // Once approval hands the task to the executor, only it can confirm process exit.
        _ = try? await tasks.failBeforeStart(
          taskID: admitted.id, expectedQueued: false,
          failureCode: "queued_start_failed",
          summary: "The queued task could not start after admission."
        )
      }
    }
  }

  private func promoteQueuedTask(_ task: ServiceTaskRecord) async -> ServiceTaskRecord? {
    guard let token = try? await workspaceGate.beginCodexAdmission(projectID: task.projectID) else {
      return nil
    }
    let admitted = try? await tasks.promoteQueued(taskID: task.id)
    await workspaceGate.endCodexAdmission(projectID: task.projectID, token: token)
    return admitted
  }

  private func recheckQueuedTask(_ task: ServiceTaskRecord) async -> Bool {
    guard let project = try? await projects.project(id: task.projectID) else {
      _ = try? await tasks.failBeforeStart(
        taskID: task.id, expectedQueued: true,
        failureCode: "queued_project_missing",
        summary: "The project no longer exists, so the queued task was cancelled."
      )
      return false
    }
    guard (try? project.root.validateCurrentIdentity()) != nil else {
      _ = try? await tasks.failBeforeStart(
        taskID: task.id, expectedQueued: true,
        failureCode: "queued_project_unavailable",
        summary: "The registered project directory is no longer available."
      )
      return false
    }
    switch await recheckQueuedModel(task, project: project) {
    case .available:
      break
    case .unavailable:
      return false
    case .invalid:
      _ = try? await tasks.failBeforeStart(
        taskID: task.id, expectedQueued: true,
        failureCode: "queued_model_unavailable",
        summary: "The selected model is no longer available for this queued task."
      )
      return false
    }
    guard task.providerID != serviceCodexProviderID else { return true }
    guard let installationID = task.installationID, let registry = agentRegistry else {
      _ = try? await tasks.failBeforeStart(
        taskID: task.id, expectedQueued: true,
        failureCode: "queued_agent_unavailable",
        summary: "The queued Agent installation is no longer available."
      )
      return false
    }
    do {
      let installation = try await registry.validateForRuntimeBinding(
        installationID: AgentInstallationID(rawValue: installationID),
        projectRoot: project.root.canonicalPath, runtimeBinding: runtimeBindingForTask(task))
      guard installation.providerID.rawValue == task.providerID else { throw CancellationError() }
      return true
    } catch {
      _ = try? await tasks.failBeforeStart(
        taskID: task.id, expectedQueued: true,
        failureCode: "queued_agent_unavailable",
        summary: "The queued Agent installation is no longer available."
      )
      return false
    }
  }

  private func recheckQueuedModel(
    _ task: ServiceTaskRecord,
    project: ServiceProjectRecord
  ) async -> QueuedModelAvailability {
    guard task.providerID != serviceCodexProviderID else { return .available }
    let usesExplicitSelection =
      task.executionModel != serviceDefaultProviderExecutionModel
      || task.executionEffort != serviceDefaultProviderExecutionEffort
      || task.fastMode
    guard usesExplicitSelection else { return .available }
    do {
      guard let installationID = task.installationID, let registry = agentRegistry else {
        return .invalid
      }
      let providerID = AgentProviderID(rawValue: task.providerID)
      let requiresKnownModel = try ServiceAgentDefaultSettings.requiresKnownModel(for: providerID)
      let modelID =
        task.executionModel == serviceDefaultProviderExecutionModel
        ? nil : task.executionModel
      let models: [AgentModelDescriptor]
      do {
        models = try await serviceAgentModelCatalog(
          registry: registry,
          installationID: AgentInstallationID(rawValue: installationID),
          projectRoot: project.root.canonicalPath,
          selectedModelID: Self.agentCatalogModelID(providerID: providerID, modelID: modelID),
          requireSelectedModel: requiresKnownModel,
          runtimeBinding: runtimeBindingForTask(task))
      } catch AgentRuntimeError.modelUnavailable {
        return .invalid
      } catch {
        return !requiresKnownModel && task.executionEffort == serviceDefaultProviderExecutionEffort
          ? .available : .unavailable
      }
      let model = Self.agentModelDescriptor(
        providerID: providerID, modelID: modelID, catalog: models)
      if requiresKnownModel, modelID != nil, model == nil { return .invalid }
      guard
        task.executionEffort == serviceDefaultProviderExecutionEffort
          || model?.supportedReasoningEfforts.contains(task.executionEffort) == true
      else { return .invalid }
      return .available
    } catch {
      return .unavailable
    }
  }

  public func shutdownTaskQueueProcessor() {
    stopTaskQueueProcessor()
  }
}

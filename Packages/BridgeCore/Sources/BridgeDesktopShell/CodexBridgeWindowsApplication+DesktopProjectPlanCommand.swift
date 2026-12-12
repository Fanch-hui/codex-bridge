#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC

  extension CodexBridgeDesktopApplication {
    /// Validates a plan edit from the desktop and starts saving it. Returns the running save, or
    /// nil when the command is not acceptable (disconnected, older service, unknown project,
    /// missing revision, or an empty or oversized edit list).
    @discardableResult
    static func startProjectPlanUpdate(
      _ payload: BridgeDesktopCommandPayload,
      management: WindowsManagementModel
    ) -> Task<Void, Never>? {
      guard management.connectionState == .connected, management.progress.isSupported,
        let projectID = BridgeDesktopCommandValue.nonEmpty(
          payload.projectID, maximumUTF8Bytes: 1_024),
        management.projects.contains(where: { $0.projectID == projectID }),
        let revision = payload.planRevision, revision >= 0,
        let operations = payload.planOperations, (1...100).contains(operations.count)
      else { return nil }
      let request = IPCProjectPlanUpdateRequest(
        projectID: projectID, baseRevision: revision, operations: operations)
      return Task { @MainActor in await management.updateProjectPlan(request) }
    }
  }
#endif

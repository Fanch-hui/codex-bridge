#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeMCP
  import BridgeServiceAppCore

  extension WindowsWorkbenchModel {
    func continueNativeAgentSession(
      projectID: String,
      providerID: String,
      installationID: String,
      sessionID: String,
      prompt: String
    ) async {
      let request = IPCAgentSubmitRequest(
        projectID: projectID, providerID: providerID, installationID: installationID,
        permissionMode: workbenchPermissionMode, prompt: prompt, threadID: sessionID)
      do {
        let response = try await client.submitAgentTask(request)
        await refreshTasks()
        selectTask(id: response.taskID)
        feedback.postToast("已续写原生会话")
      } catch {
        feedback.postAlert(BridgeServiceErrorMessage.message(error))
      }
    }

    func manageNativeSessionDirectory(_ request: MCPNativeSessionDirectoryRequest) async {
      nativeSessionDirectoryGeneration &+= 1
      let generation = nativeSessionDirectoryGeneration
      nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.requesting(
        request, prior: nativeSessionDirectory, isLoading: true,
        status: "正在读取原生会话…", error: nil)
      refreshDisplaySnapshot()
      do {
        let response = try await client.manageAgentNativeSessionDirectory(request)
        guard generation == nativeSessionDirectoryGeneration else { return }
        if let refresh = BridgeDesktopNativeSessionDirectoryPresentation.refreshRequest(
          after: request)
        {
          let page = try await client.manageAgentNativeSessionDirectory(refresh).page
          guard let page else { throw BridgeServiceClientError.unavailable }
          guard generation == nativeSessionDirectoryGeneration else { return }
          nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.applying(
            .init(page: page), to: refresh, prior: nativeSessionDirectory,
            status: BridgeDesktopNativeSessionDirectoryPresentation.successMessage(
              request.operation),
            deletingSessionID: request.operation == .delete ? request.sessionID : nil)
        } else {
          nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.applying(
            response, to: request, prior: nativeSessionDirectory, status: nil)
        }
      } catch {
        guard generation == nativeSessionDirectoryGeneration else { return }
        nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.requesting(
          request, prior: nativeSessionDirectory, isLoading: false,
          status: nil, error: BridgeServiceErrorMessage.message(error))
      }
      refreshDisplaySnapshot()
    }

    func closeNativeSessionDirectory() {
      nativeSessionDirectoryGeneration &+= 1
      guard let prior = nativeSessionDirectory else { return }
      nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.closed(prior)
      refreshDisplaySnapshot()
    }
  }
#endif

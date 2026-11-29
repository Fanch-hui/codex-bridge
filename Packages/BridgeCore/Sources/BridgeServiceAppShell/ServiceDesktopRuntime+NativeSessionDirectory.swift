import BridgeDesktopUI
import BridgeIPC
import BridgeMCP
import BridgeServiceAppCore
import Foundation

extension BridgeServiceAppModel {
  func continueNativeAgentSession(
    projectID: String,
    providerID: String,
    installationID: String,
    sessionID: String,
    prompt: String,
    requestID: String
  ) {
    let request = IPCAgentSubmitRequest(
      projectID: projectID, providerID: providerID, installationID: installationID,
      permissionMode: workbenchPermissionMode, prompt: prompt, threadID: sessionID,
      clientRequestID: requestID)
    runWorkbenchMutation(
      requestID: requestID, command: BridgeDesktopCommand.continueNativeAgentSession.rawValue,
      taskID: nil, input: prompt
    ) { [weak self] client in
      guard let self else { return (false, nil) }
      let response = try await client.submitAgentTask(request)
      await self.refresh(silent: true, includeCatalog: false)
      self.openTask(response.taskID)
      self.postToast("已续写原生会话")
      return (true, response.taskID)
    }
  }

  func manageNativeSessionDirectory(_ request: MCPNativeSessionDirectoryRequest) {
    nativeSessionDirectoryGeneration &+= 1
    let generation = nativeSessionDirectoryGeneration
    nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.requesting(
      request, prior: nativeSessionDirectory, isLoading: true,
      status: "正在读取原生会话…", error: nil)
    Task { [weak self] in
      guard let self else { return }
      do {
        let client = try currentClient()
        let response = try await client.manageAgentNativeSessionDirectory(request)
        guard nativeSessionDirectoryGeneration == generation else { return }
        if let refresh = BridgeDesktopNativeSessionDirectoryPresentation.refreshRequest(
          after: request)
        {
          let page = try await client.manageAgentNativeSessionDirectory(refresh).page
          guard let page else { throw BridgeServiceClientError.unavailable }
          guard nativeSessionDirectoryGeneration == generation else { return }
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
        guard nativeSessionDirectoryGeneration == generation else { return }
        nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.requesting(
          request, prior: nativeSessionDirectory, isLoading: false,
          status: nil, error: BridgeServiceErrorMessage.message(error))
      }
    }
  }

  func closeNativeSessionDirectory() {
    nativeSessionDirectoryGeneration &+= 1
    guard let prior = nativeSessionDirectory else { return }
    nativeSessionDirectory = BridgeDesktopNativeSessionDirectoryPresentation.closed(prior)
  }
}

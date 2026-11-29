#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeServiceAppCore

  enum WindowsDesktopAgentPresentation {
    static func provider(_ provider: IPCAgentProviderSummary) -> BridgeDesktopAgentProviderRow {
      self.provider(provider, desktop: nil)
    }

    static func provider(
      _ provider: IPCAgentProviderSummary,
      desktop: BridgeDesktopDeepSeekHarnessDesktopState?
    ) -> BridgeDesktopAgentProviderRow {
      BridgeDesktopConnectionPresentation.provider(
        provider,
        detail: ProjectAgentPresentation.provider(provider).detailText,
        desktop: desktop
      )
    }

    static func model(_ model: IPCAgentModelSummary) -> BridgeDesktopModelOption {
      BridgeDesktopModelOption(
        modelID: model.modelID,
        displayName: model.displayName,
        reasoningEfforts: model.supportedReasoningEfforts.map {
          BridgeDesktopChoice(id: $0, title: DirectWorkspacePresentation.effortLabel($0))
        },
        defaultReasoningEffort: model.defaultReasoningEffort,
        reasoningCapabilitiesAvailable: model.reasoningCapabilitiesAvailable,
        isDefaultModel: model.isDefaultModel,
        inputModalities: model.inputModalities
      )
    }
  }

  extension WindowsAgentDefaultsModel {
    nonisolated static func permissionValues(for providerID: String?) -> [String] {
      BridgeDesktopPresentation.agentPermissionOptions(for: providerID).map(\.id)
    }
  }
#endif

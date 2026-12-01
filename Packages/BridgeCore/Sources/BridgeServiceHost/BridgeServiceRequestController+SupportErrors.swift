import BridgeAgentCore
import BridgeCodexService
import BridgeDeepSeekHarnessACP
import BridgeDomain
import BridgeEmbeddedDSH
import BridgeIPC
import BridgeMCP
import BridgeSecurity
import BridgeServiceApplication
import BridgeServiceCore
import BridgeServiceGateway
import BridgeServiceTunnel
import BridgeSkills
import BridgeTunnel
import BridgeWorkbenchService
import Foundation

extension BridgeServiceRequestController {
  static func map(_ error: Error) -> BridgeServiceIPCError {
    if let error = error as? WorkbenchSearchError {
      return .init(code: error.code, message: error.message, retryable: error.retryable)
    }
    if let error = error as? WorkbenchAvailabilityError {
      switch error {
      case .busy:
        return .init(code: "workbench_busy", message: "请先结束工作台任务和待处理操作后再关闭。", retryable: true)
      case .disabled:
        return .init(code: "workbench_disabled", message: "工作台已关闭，请在设置中开启。")
      }
    }
    if let mapped = mapSubagentRoundError(error) { return mapped }
    if let mapped = mapCommunityProviderError(error) { return mapped }
    if case .invalidArgument("workbench.workspace_recovery_required") = error as? ServiceStoreError
    {
      return .init(
        code: "workbench_workspace_recovery_pending",
        message: "原会话的后台写入进程尚待核对。请在工作台恢复区检查状态，或结束所属进程。",
        retryable: false)
    }
    if case .invalidArgument(let field) = error as? ServiceStoreError,
      ["workbench.workspace_merge_recovery_required", "embedded_dsh.workspace_recovery_required"]
        .contains(field)
    {
      return .init(
        code: "workbench_workspace_merge_recovery_pending",
        message: "项目合并尚待恢复。请在工作台恢复区继续合并或撤回本次合并。",
        retryable: false)
    }
    if case .invalidArgument("embedded_dsh.workspace_reclaimed") = error as? ServiceStoreError {
      return .init(
        code: "workbench_workspace_reclaimed",
        message: "该子 Agent 的隔离副本已被清理（已合并的改动都保留在项目中）。请重新委派一个新的子 Agent 继续。",
        retryable: false)
    }
    if case .invalidArgument("embedded_dsh.read_only_unsupported") = error as? ServiceStoreError {
      return .init(
        code: "workbench_agent_read_only_unsupported",
        message: "该 Agent 不支持只读执行。请改用支持只读的 Agent；若当前会话为完整权限，也可省略 access，让它以完整权限运行。",
        retryable: false)
    }
    if error is ServiceDefaultWorkspaceError {
      return .init(code: "default_workspace_protected", message: "默认工作区不能移除。")
    }
    if let error = error as? WorkbenchTaskOperationNotDispatched {
      return .init(
        code: "workbench_preflight_failed", message: error.causeMessage, retryable: false)
    }
    if let error = error as? EmbeddedDSHRuntimeError {
      if case .remote(_, let message) = error, message.hasPrefix("project_capacity_reached:") {
        return .init(
          code: "project_capacity_reached", message: "项目已达到同时运行的 Agent 上限。", retryable: true)
      }
      return .init(
        code: "embedded_dsh_runtime", message: error.localizedDescription,
        retryable: error == .startupTimedOut)
    }
    if case EmbeddedDSHRecoveryError.pendingProcessReconciliation = error {
      return .init(
        code: "embedded_dsh_recovery_pending", message: "正在核对原 Agent 执行，请恢复连接后重试。",
        retryable: true)
    }
    if let error = error as? GeminiCloudError {
      return .init(code: "gemini_cloud_configuration", message: error.localizedDescription)
    }
    if let mapped = mapDeepSeekDesktopError(error) { return mapped }
    if let error = error as? WorkbenchFileReadError {
      let code: String
      switch error {
      case .binaryFile: code = "workbench_binary_file"
      case .fileTooLarge: code = "workbench_file_too_large"
      }
      return .init(code: code, message: error.localizedDescription)
    }
    if let error = error as? TaskHandoffError {
      return .init(code: "handoff_rejected", message: error.localizedDescription, retryable: false)
    }
    if error is BridgeServiceIPCCodecError {
      return .init(code: "invalid_request", message: "The XPC request is invalid.")
    }
    if let error = error as? ServiceLocalMCPError {
      return mapLocalMCPError(error)
    }
    if error is ServiceCodexExecutableError {
      return .init(
        code: "codex_executable_invalid",
        message:
          "The selected file is not a usable Codex executable. Choose codex.exe, or the npm codex.cmd shim."
      )
    }
    if let error = error as? ServiceMCPClientRegistryError {
      return mapMCPClientRegistryError(error)
    }
    if let error = error as? ServiceAgentRegistryError {
      return mapAgentRegistryError(error)
    }
    if let error = error as? ServiceAgentConnectionError {
      switch error {
      case .installationNotFound:
        return .init(code: "agent_installation_not_found", message: error.localizedDescription)
      case .headlessPermissionConfirmationRequired:
        return .init(
          code: "agent_headless_permission_confirmation_required",
          message: error.localizedDescription
        )
      }
    }
    if let error = error as? ServiceAgentCredentialError {
      return mapAgentCredentialError(error)
    }
    if let error = error as? ServiceDeepSeekHarnessMCPError {
      return mapDeepSeekHarnessMCPError(error)
    }
    if let error = error as? AgentNativePermissionPolicyError {
      return mapAgentNativePermissionPolicyError(error)
    }
    if error as? ServiceCodexGatewayCatalogError == .invalidLocalPromptCatalog {
      return .init(
        code: "external_codex_prompt_catalog_invalid",
        message: "Codex 本地模型目录格式无效。请检查原模型目录后重新预览。")
    }
    if let error = error as? ExternalAgentConnectionError {
      switch error {
      case .activeCodexCoexistence:
        return .init(
          code: "external_codex_coexistence_active",
          message: "请先撤销 Codex 桌面版的共存配置，再停用或撤销应用访问。")
      case .unreadableCodexPromptCatalog:
        return .init(
          code: "external_codex_prompt_catalog_unreadable",
          message: "无法读取 Codex 本地模型目录。请检查原文件是否存在且可读，再重新预览。")
      case .configurationChanged, .conflictingFields:
        return .init(
          code: "external_configuration_conflict",
          message: "目标应用配置已发生变化，请检查配置后重新预览。")
      case .editorFailed("owned_name_in_use"):
        return .init(
          code: "external_configuration_conflict",
          message: "目标应用已有同名供应商配置，请检查后再试。")
      case .invalidPreview:
        return .init(
          code: "external_configuration_changed",
          message: "配置预览已失效，请重新查看配置变更。")
      case .invalidConfiguration, .editorFailed:
        return .init(
          code: "external_configuration_invalid", message: "无法读取或编辑目标应用的配置文件。")
      case .editorUnavailable, .editorProcessStillRunning:
        return .init(
          code: "external_configuration_unavailable", message: "目标应用配置编辑器暂不可用。")
      }
    }
    if let error = error as? SecretStoreError {
      return mapSecretStoreError(error)
    }
    if let error = error as? AgentRuntimeError {
      return mapAgentRuntimeError(error)
    }
    if let diagnostic = error as? ClaudeLauncherDiagnostic {
      return .init(code: diagnostic.code, message: diagnostic.localizedDescription)
    }
    if let error = error as? AgentModelCatalogError {
      return .init(
        code: error.code, message: error.localizedDescription, retryable: error.retryable)
    }
    if let error = error as? AgentNativeSessionDirectoryError {
      switch error {
      case .invalidRequest:
        return .init(code: "invalid_request", message: error.localizedDescription)
      case .unsupported:
        return .init(code: "agent_history_unsupported", message: error.localizedDescription)
      case .unavailable:
        return .init(code: "agent_history_unavailable", message: error.localizedDescription)
      case .sessionNotFound:
        return .init(code: "agent_session_not_found", message: error.localizedDescription)
      case .activeSession:
        return .init(code: "agent_session_active", message: error.localizedDescription)
      case .scopeMismatch:
        return .init(code: "agent_session_scope_mismatch", message: error.localizedDescription)
      case .runtimeFailure:
        return .init(
          code: "agent_history_failed", message: error.localizedDescription, retryable: true)
      }
    }
    if let error = error as? DeepSeekHarnessModelCatalogError {
      return .init(
        code: "agent_model_catalog_failed", message: error.localizedDescription, retryable: true)
    }
    if let error = error as? DeepSeekHarnessACPError {
      return mapDeepSeekHarnessError(error)
    }
    if let error = error as? ServiceStoreError {
      return mapStoreError(error)
    }
    if let error = error as? BridgeMCPQueryError {
      return mapMCPQueryError(error)
    }
    if let error = error as? SkillHubError {
      switch error {
      case .skillNotFound, .variantNotFound:
        return .init(code: "skill_not_found", message: error.localizedDescription)
      default:
        return .init(code: "skill_hub_error", message: error.localizedDescription)
      }
    }
    if let error = error as? TunnelConfigurationError {
      if error == .invalidHTTPProxy {
        return .init(
          code: "invalid_tunnel_http_proxy",
          message:
            "The Tunnel HTTP proxy must be an HTTP(S) URL without credentials, path, query, or fragment."
        )
      }
      return .init(
        code: "invalid_tunnel_configuration",
        message: "The Tunnel configuration is invalid."
      )
    }
    if let error = error as? ServiceTunnelError {
      return mapTunnelError(error)
    }
    if let error = error as? ExecutionServiceError {
      return mapMCPQueryError(BridgeServiceApplication.publicExecutionError(error))
    }
    return .init(
      code: "internal_error",
      message: "The service operation failed.",
      retryable: true
    )
  }

  private static func mapLocalMCPError(_ error: ServiceLocalMCPError) -> BridgeServiceIPCError {
    switch error {
    case .localPortUnavailable:
      return .init(
        code: "local_port_unavailable",
        message: "The configured local MCP port is unavailable.",
        retryable: true
      )
    case .endpointManagedByConfiguration:
      return .init(
        code: "endpoint_managed_by_configuration",
        message: "The local MCP endpoint is managed by the service configuration."
      )
    }
  }

  private static func mapMCPClientRegistryError(
    _ error: ServiceMCPClientRegistryError
  ) -> BridgeServiceIPCError {
    switch error {
    case .unsupportedClient:
      return .init(code: "invalid_client", message: "The MCP client is unsupported.")
    case .clientDisabled:
      return .init(code: "client_disabled", message: "The MCP client is disabled.")
    case .externalStoreUnavailable:
      return .init(
        code: "mcp_client_store_unavailable", message: "The MCP client store is unavailable.")
    case .invalidExternalClient:
      return .init(
        code: "invalid_client", message: "The external MCP client configuration is invalid.")
    case .externalClientLimit:
      return .init(
        code: "mcp_client_limit", message: "The external MCP client limit has been reached.")
    }
  }

  private static func mapAgentCredentialError(
    _ error: ServiceAgentCredentialError
  ) -> BridgeServiceIPCError {
    switch error {
    case .unsupportedProvider:
      return .init(
        code: "agent_credentials_unsupported",
        message: "The Agent Provider does not accept connection credentials."
      )
    case .invalidBaseURL:
      return .init(
        code: "agent_base_url_invalid",
        message: "The Agent Base URL is invalid."
      )
    case .invalidAPIKey:
      return .init(
        code: "agent_api_key_invalid",
        message: "The Agent API key is invalid."
      )
    case .invalidConfigurationPath:
      return .init(
        code: "agent_configuration_invalid",
        message: "The Agent configuration path is invalid."
      )
    case .invalidStoredAPIKey:
      return .init(
        code: "agent_credentials_unavailable",
        message: "The stored Agent credentials are unavailable."
      )
    }
  }

  private static func mapAgentNativePermissionPolicyError(
    _ error: AgentNativePermissionPolicyError
  ) -> BridgeServiceIPCError {
    switch error {
    case .unavailable:
      return .init(
        code: "agent_native_permissions_unavailable",
        message: "Native permission settings are unavailable for this Agent installation."
      )
    case .revisionConflict:
      return .init(
        code: "agent_permission_revision_conflict",
        message: "The native permission settings changed. Reload them before saving.",
        retryable: true
      )
    case .settingsInvalid:
      return .init(
        code: "agent_permission_settings_invalid",
        message: "The native permission settings file is invalid."
      )
    case .settingsUnsafe:
      return .init(
        code: "agent_permission_settings_unsafe",
        message: "The native permission settings file cannot be modified safely."
      )
    case .ruleInvalid:
      return .init(
        code: "agent_permission_rule_invalid",
        message: "The native permission rule is invalid."
      )
    case .remediationUnavailable:
      return .init(
        code: "agent_permission_remediation_unavailable",
        message: "A safe native permission rule could not be derived for this tool call."
      )
    }
  }

  private static func mapDeepSeekHarnessMCPError(
    _ error: ServiceDeepSeekHarnessMCPError
  ) -> BridgeServiceIPCError {
    switch error {
    case .serverNotFound:
      return .init(code: "dsh_mcp_server_not_found", message: error.localizedDescription)
    case .secretStoreUnavailable, .invalidStoredSecret:
      return .init(code: "dsh_mcp_credentials_unavailable", message: error.localizedDescription)
    }
  }

  private static func mapDeepSeekHarnessError(
    _ error: DeepSeekHarnessACPError
  ) -> BridgeServiceIPCError {
    switch error {
    case .artifactInvalid(let field):
      if field == "runtime_manifest.node_engine" {
        return .init(
          code: "agent_runtime_incompatible",
          message:
            "DeepSeek Harness declares an unsupported Node version requirement. Update Codex Bridge."
        )
      }
      return .init(
        code: "agent_artifact_invalid",
        message:
          "The selected DeepSeek Harness build is incomplete or incompatible (\(field)). Select the built apps/cli/lib/bin.js entry, or packages/examples/acp-demo/lib/bin.js for an ACP demo build."
      )
    case .templateMismatch:
      return .init(
        code: "agent_configuration_mismatch",
        message:
          "DSH 的 cordis.yml 与 Codex Bridge 配置档案不兼容。请在连接设置中填写服务地址和 API Key，使用 Bridge 自动生成的配置；手动登记需使用当前 Bridge 模板，并保留其中的沙箱与审批配置。"
      )
    case .nodeVersionIncompatible:
      return .init(
        code: "agent_runtime_incompatible",
        message: "DeepSeek Harness requires Node ^22.19.0 or >=24.0.0."
      )
    case .nodeRequirementIncompatible(let version, let required):
      return .init(
        code: "agent_runtime_incompatible",
        message: "DeepSeek Harness requires Node \(required); found \(version)."
      )
    case .processUnavailable:
      return .init(
        code: "agent_runtime_unavailable",
        message: "The DeepSeek Harness Node runtime could not be launched."
      )
    case .processExited:
      return .init(
        code: "agent_runtime_probe_failed",
        message: "The DeepSeek Harness Node version probe failed."
      )
    default:
      return .init(
        code: "agent_validation_failed",
        message: "The DeepSeek Harness installation could not be validated."
      )
    }
  }

  private static func mapStoreError(_ error: ServiceStoreError) -> BridgeServiceIPCError {
    switch error {
    case .unknownProject:
      return .init(code: "project_not_found", message: "The project is unavailable.")
    case .unknownTask:
      return .init(code: "task_not_found", message: "The task is unavailable.")
    case .unknownAgentInstallation:
      return .init(
        code: "agent_installation_not_found",
        message: "The Agent installation is unavailable."
      )
    case .duplicateAgentInstallation, .duplicateAgentExecutable:
      return .init(
        code: "duplicate_agent_installation",
        message: "The Agent executable is already registered."
      )
    case .activeWriteTaskExists:
      return .init(
        code: "busy",
        message: "The project already has an active write task.",
        retryable: true
      )
    case .idempotencyConflict, .duplicateTask:
      return .init(
        code: "idempotency_conflict",
        message: "The request identifier is already in use."
      )
    case .invalidArgument, .invalidTaskTransition, .immutableTaskChanged:
      return .init(
        code: "invalid_state",
        message: "The operation is invalid for the current state."
      )
    case .duplicateProject, .duplicateProjectRoot:
      return .init(
        code: "duplicate_project",
        message: "The project root is already registered."
      )
    case .corruptSchema, .corruptRecord, .unsupportedSchemaVersion, .storageFailure:
      return .init(
        code: "unavailable",
        message: "The local service store is unavailable.",
        retryable: true
      )
    case .storageBusy:
      return .init(
        code: "busy",
        message: "The service database is busy; please retry shortly.",
        retryable: true
      )
    }
  }

  private static func mapTunnelError(_ error: ServiceTunnelError) -> BridgeServiceIPCError {
    switch error {
    case .invalidRuntimeKey, .invalidStoredConfiguration:
      return .init(code: "invalid_tunnel_configuration", message: error.localizedDescription)
    case .notConfigured:
      return .init(code: "tunnel_not_configured", message: error.localizedDescription)
    case .helperUnavailable:
      return .init(code: "tunnel_helper_unavailable", message: error.localizedDescription)
    case .httpProxyUnsupported:
      return .init(code: "tunnel_proxy_unsupported", message: error.localizedDescription)
    case .secretStoreUnavailable:
      return .init(code: "keychain_unavailable", message: error.localizedDescription)
    case .localMCPUnavailable, .serviceStopped, .startFailed:
      return .init(
        code: "tunnel_unavailable",
        message: error.localizedDescription,
        retryable: true
      )
    }
  }
}

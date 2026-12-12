#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeServiceAppCore

  extension WindowsAgentDefaultsModel {
    func refreshAllProviderModels(
      forceRefresh: Bool = false, projects: IPCProjectListResponse? = nil
    ) async {
      guard connectionState == .connected, !providers.isEmpty else { return }
      providerBatchGeneration &+= 1
      let batch = providerBatchGeneration
      let project = workbenchProjectID
      let projectRead: Result<IPCProjectListResponse, any Error>
      do {
        if let projects {
          projectRead = .success(projects)
        } else {
          projectRead = .success(try await client.projectList())
        }
      } catch { projectRead = .failure(error) }
      guard batch == providerBatchGeneration, project == workbenchProjectID else { return }
      if case .success(let list) = projectRead { workbenchProjectID = contextProjectID(in: list) }
      let selectedProject = workbenchProjectID
      // Keep room for foreground commands and Codex on the shared service connection.
      await withTaskGroup(of: Void.self) { group in
        for (index, provider) in providers.enumerated() {
          if index >= 4 { await group.next() }
          guard batch == providerBatchGeneration, selectedProject == workbenchProjectID,
            !Task.isCancelled
          else { return }
          let id = provider.providerID
          let installationID = availableInstallation(for: id)?.installationID
          group.addTask { [self] in
            await refreshBatchProvider(
              id, installationID: installationID, projectRead: projectRead,
              batch: batch, projectID: selectedProject, forceRefresh: forceRefresh)
          }
        }
      }
    }

    private func refreshBatchProvider(
      _ providerID: String, installationID: String?,
      projectRead: Result<IPCProjectListResponse, any Error>, batch: UInt64,
      projectID: String?, forceRefresh: Bool
    ) async {
      guard batch == providerBatchGeneration, projectID == workbenchProjectID,
        !Task.isCancelled
      else { return }
      await refreshModels(
        providerID: providerID, installationID: installationID, forceRefresh: forceRefresh,
        projectRead: projectRead)
    }

    func refreshModels(forceRefresh: Bool = true) async {
      guard let providerID = selectedProviderID else { return }
      await refreshModels(
        providerID: providerID,
        installationID: selectedInstallationID,
        forceRefresh: forceRefresh
      )
    }

    func refreshModels(
      providerID: String,
      installationID: String?,
      forceRefresh: Bool = false,
      projectRead: Result<IPCProjectListResponse, any Error>? = nil
    ) async {
      guard connectionState == .connected,
        let provider = providers.first(where: { $0.providerID == providerID }),
        !refreshingProviderIDs.contains(providerID)
      else { return }
      let installation = installationID.flatMap { requestedID in
        installations.first {
          $0.installationID == requestedID && $0.providerID == providerID
            && $0.isEnabled && $0.availability == "available"
        }
      }
      guard installationID == nil || installation != nil else { return }

      modelRefreshGenerations[providerID, default: 0] &+= 1
      let generation = modelRefreshGenerations[providerID, default: 0]
      var locksModelSelection = true
      refreshingProviderIDs.insert(providerID)
      providerErrors[providerID] = nil
      statusText = "正在读取 \(provider.displayName) 模型…"
      publishDisplay()
      defer {
        if locksModelSelection, modelRefreshGenerations[providerID] == generation {
          refreshingProviderIDs.remove(providerID)
          publishDisplay()
        }
      }

      do {
        await saveTasks[providerID]?.value
        guard modelRefreshGenerations[providerID] == generation else { return }
        let projectID: String?
        if AgentModelCatalogResolver.usesWorkbenchProject(providerID: providerID) {
          let projectList: IPCProjectListResponse
          if let projectRead {
            projectList = try projectRead.get()
          } else {
            projectList = try await client.projectList()
          }
          guard modelRefreshGenerations[providerID] == generation else { return }
          projectID = contextProjectID(in: projectList)
        } else {
          projectID = nil
        }
        let cached =
          forceRefresh
          ? nil
          : cachedCatalog(
            providerID: providerID, installationID: installation?.installationID,
            projectID: projectID)
        locksModelSelection = forceRefresh || cached == nil
        if !locksModelSelection { refreshingProviderIDs.remove(providerID) }
        let persistedDefault = try await client.agentModelDefault(providerID: providerID)
        guard modelRefreshGenerations[providerID] == generation else { return }
        persistedDefaults[providerID] = persistedDefault
        applySelectedProvider(
          providerID: providerID, installation: installation, defaults: persistedDefault,
          catalog: cached ?? modelCatalogs[providerID] ?? [])
        publishDisplay()
        guard let installation else {
          persistedDefaults[providerID] = persistedDefault
          modelCatalogs[providerID] = []
          catalogScopes[providerID] = modelCatalogScope(
            providerID: providerID, installationID: nil, projectID: projectID)
          applySelectedProvider(
            providerID: providerID, installation: nil, defaults: persistedDefault, catalog: [])
          statusText = "已读取 \(provider.displayName) 的默认设置。"
          return
        }
        let catalogResponse: IPCAgentModelsResponse
        if let cached {
          catalogResponse = IPCAgentModelsResponse(models: cached)
        } else {
          catalogResponse = try await loadModels(
            provider: provider,
            installation: installation,
            projectID: projectID,
            modelID: nil,
            forceRefresh: forceRefresh
          )
        }
        guard modelRefreshGenerations[providerID] == generation else { return }
        let defaultWasRemoved = AgentModelCatalogResolver.defaultModelWasRemoved(
          persistedDefault.model,
          from: catalogResponse
        )
        let response = try await modelSpecificResponse(
          provider: provider,
          installation: installation,
          projectID: projectID,
          persistedDefault: persistedDefault,
          catalogResponse: catalogResponse,
          defaultWasRemoved: defaultWasRemoved
        )
        guard modelRefreshGenerations[providerID] == generation else { return }
        let resolution = AgentModelCatalogResolver.resolve(
          previousOptions: modelCatalogs[providerID] ?? [],
          catalogResponse: catalogResponse,
          response: response,
          defaultModel: persistedDefault.model,
          persistedEffort: persistedDefault.effort,
          defaultWasRemoved: defaultWasRemoved
        )
        if defaultNeedsCorrection(
          providerID: providerID, defaults: persistedDefault, resolution: resolution)
        {
          locksModelSelection = true
          refreshingProviderIDs.insert(providerID)
          publishDisplay()
        }
        let finalDefault = try await correctDefaultIfNeeded(
          providerID: providerID,
          persistedDefault: persistedDefault,
          resolution: resolution
        )
        guard modelRefreshGenerations[providerID] == generation else { return }

        persistedDefaults[providerID] = finalDefault
        modelCatalogs[providerID] = resolution.response.models
        applySelectedProvider(
          providerID: providerID,
          installation: installation,
          defaults: finalDefault,
          catalog: resolution.response.models
        )
        catalogScopes[providerID] = modelCatalogScope(
          providerID: providerID, installationID: installation.installationID, projectID: projectID)
        if providerID == "pi", resolution.defaultWasRemoved {
          providerErrors[providerID] =
            AgentModelDefaultResolutionError.piModelUnavailable(modelID: persistedDefault.model)
            .errorDescription
          statusText = providerErrors[providerID] ?? "Pi 已保存模型暂不可用。"
          publishDisplay()
          return
        }
        providerErrors[providerID] = nil
        if resolution.addedCount == 0, resolution.removedCount == 0 {
          statusText = "已加载 \(provider.displayName) 的 \(resolution.response.models.count) 个模型。"
        } else {
          statusText =
            "\(provider.displayName) 模型已刷新：新增 \(resolution.addedCount) 个，移除 \(resolution.removedCount) 个。"
        }
        if !locksModelSelection {
          publishDisplay()
        }
      } catch {
        guard modelRefreshGenerations[providerID] == generation else { return }
        let message = BridgeServiceErrorMessage.message(error)
        providerErrors[providerID] = "Agent 模型读取失败：\(message)"
        statusText = providerErrors[providerID]!
        publishDisplay()
      }
    }

    private func modelSpecificResponse(
      provider: IPCAgentProviderSummary,
      installation: IPCAgentInstallationSummary?,
      projectID: String?,
      persistedDefault: IPCAgentModelDefaultResponse,
      catalogResponse: IPCAgentModelsResponse,
      defaultWasRemoved: Bool
    ) async throws -> IPCAgentModelsResponse {
      guard !defaultWasRemoved,
        let modelID = persistedDefault.model,
        AgentModelCatalogResolver.modelForSelection(
          modelID: modelID, models: catalogResponse.models)?
          .reasoningCapabilitiesAvailable != true
      else { return catalogResponse }
      let detailed = try await loadModels(
        provider: provider,
        installation: installation,
        projectID: projectID,
        modelID: modelID,
        forceRefresh: false
      )
      return IPCAgentModelsResponse(
        models: mergedCatalog(catalogResponse.models, with: detailed.models)
      )
    }

    private func correctDefaultIfNeeded(
      providerID: String,
      persistedDefault: IPCAgentModelDefaultResponse,
      resolution: AgentModelCatalogResolution
    ) async throws -> IPCAgentModelDefaultResponse {
      guard
        defaultNeedsCorrection(
          providerID: providerID, defaults: persistedDefault, resolution: resolution)
      else {
        return persistedDefault
      }
      return try await client.setAgentDefaults(
        providerID: providerID,
        model: resolution.defaultWasRemoved
          ? nil : resolution.canonicalDefaultModelID ?? persistedDefault.model,
        permissionMode: persistedDefault.permissionMode,
        effort: resolution.defaultWasRemoved || resolution.effortWasRemoved
          ? nil : persistedDefault.effort
      )
    }

    private func defaultNeedsCorrection(
      providerID: String, defaults: IPCAgentModelDefaultResponse,
      resolution: AgentModelCatalogResolution
    ) -> Bool {
      if providerID == "pi", resolution.defaultWasRemoved { return false }
      return resolution.defaultWasRemoved || resolution.effortWasRemoved
        || resolution.canonicalDefaultModelID != defaults.model
    }

    func loadModels(
      provider: IPCAgentProviderSummary,
      installation: IPCAgentInstallationSummary?,
      projectID: String?,
      modelID: String?,
      forceRefresh: Bool = false
    ) async throws -> IPCAgentModelsResponse {
      guard provider.supportsModelSelection, let installation else {
        return IPCAgentModelsResponse(models: [])
      }
      return try await client.agentModels(
        installationID: installation.installationID,
        projectID: projectID,
        modelID: modelID,
        useStoredDefault: false,
        forceRefresh: forceRefresh && modelID == nil
      )
    }

    func cachedCatalog(
      providerID: String, installationID: String?, projectID: String?
    ) -> [IPCAgentModelSummary]? {
      guard
        catalogScopes[providerID]
          == modelCatalogScope(
            providerID: providerID, installationID: installationID, projectID: projectID)
      else { return nil }
      return modelCatalogs[providerID]
    }

    func mergedCatalog(
      _ catalog: [IPCAgentModelSummary],
      with detailedModels: [IPCAgentModelSummary]
    ) -> [IPCAgentModelSummary] {
      guard !detailedModels.isEmpty else { return catalog }
      let detailsByID = Dictionary(
        detailedModels.map { ($0.modelID, $0) }, uniquingKeysWith: { first, _ in first })
      var seen = Set(catalog.map(\.modelID))
      return catalog.map { detailsByID[$0.modelID] ?? $0 }
        + detailedModels.filter { seen.insert($0.modelID).inserted }
    }

    func applySelectedProvider(
      providerID: String,
      installation: IPCAgentInstallationSummary?,
      defaults: IPCAgentModelDefaultResponse,
      catalog: [IPCAgentModelSummary]
    ) {
      guard selectedProviderID == providerID else { return }
      let visibleDefaults = pendingDefaults[providerID] ?? defaults
      selectedInstallationID = installation?.installationID
      models = catalog
      selectedModelID = visibleDefaults.model
      selectedEffort = visibleDefaults.effort ?? ""
      let permissions = Self.permissionValues(for: providerID)
      selectedPermissionMode =
        permissions.contains(visibleDefaults.permissionMode)
        ? visibleDefaults.permissionMode : permissions[0]
    }

  }
#endif

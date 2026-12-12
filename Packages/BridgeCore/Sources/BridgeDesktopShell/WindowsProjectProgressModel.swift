#if os(Windows) || os(Linux)
  import BridgeIPC
  import BridgeMCP
  import BridgeServiceAppCore
  import Foundation

  /// Best-effort reads of every project's activity summary and the selected project's plan.
  ///
  /// A failed read keeps what is shown. A service that predates the feature leaves progress empty
  /// and the plan read-only. Overlapping reads fold into one extra pass, and a response that
  /// belongs to a previously selected project is dropped.
  @MainActor
  final class WindowsProjectProgressModel {
    enum PlanUpdateOutcome: Equatable {
      case saved
      case conflict
      case unsupported
      /// Another edit is still being saved; the command is ignored.
      case busy
      case failed(String)
    }

    private let client: any BridgeServiceClientProtocol
    private let selectedProjectID: @MainActor () -> String?
    private let isActive: @MainActor () -> Bool
    private let onChange: @MainActor () -> Void
    private let serviceChangeCooldown: Duration

    private(set) var summaries: [BridgeProjectProgressSummary] = []
    private(set) var detail: BridgeProjectProgressDetail?
    /// False until the service answers a progress read, and again once it reports it cannot.
    private(set) var isSupported = false
    private(set) var isUpdatingPlan = false
    var canEditPlan: Bool { isSupported && !isUpdatingPlan }

    private var generation: UInt64 = 0
    private var isReading = false
    private var readPending = false
    private var serviceChangeTask: Task<Void, Never>?
    private var serviceChangePending = false

    init(
      client: any BridgeServiceClientProtocol,
      selectedProjectID: @escaping @MainActor () -> String?,
      isActive: @escaping @MainActor () -> Bool,
      onChange: @escaping @MainActor () -> Void,
      serviceChangeCooldown: Duration = .seconds(1)
    ) {
      self.client = client
      self.selectedProjectID = selectedProjectID
      self.isActive = isActive
      self.onChange = onChange
      self.serviceChangeCooldown = serviceChangeCooldown
    }

    /// Reads the summaries and the selected project's detail. A call that arrives while a read is
    /// running returns at once and makes that read run one more pass.
    func refresh() async {
      guard !isReading else {
        readPending = true
        return
      }
      isReading = true
      defer { isReading = false }
      repeat {
        readPending = false
        await readOnce()
      } while readPending && !Task.isCancelled
    }

    /// Loads the detail of the selected project unless it is already shown or being read.
    func loadSelectionIfNeeded() async {
      guard !isReading, let projectID = selectedProjectID(),
        detail?.plan.projectID != projectID
      else { return }
      await refresh()
    }

    /// Invalidates the read of the previous selection and, on the projects page, loads the new one.
    func selectionDidChange() {
      generation &+= 1
      if isReading {
        readPending = true
        return
      }
      guard isActive() else { return }
      Task { [weak self] in await self?.loadSelectionIfNeeded() }
    }

    /// Service pushes arrive in bursts; on the projects page they cause at most one read per
    /// cooldown window, and the last push of a burst is always followed by a read.
    func scheduleRefreshForServiceChange() {
      guard isActive() else { return }
      serviceChangePending = true
      guard serviceChangeTask == nil else { return }
      serviceChangeTask = Task { [weak self] in
        while let self, self.serviceChangePending, self.isActive(), !Task.isCancelled {
          self.serviceChangePending = false
          await self.refresh()
          try? await Task.sleep(for: self.serviceChangeCooldown)
        }
        self?.serviceChangeTask = nil
      }
    }

    func updatePlan(_ request: IPCProjectPlanUpdateRequest) async -> PlanUpdateOutcome {
      guard isSupported, !isUpdatingPlan else { return isSupported ? .busy : .unsupported }
      isUpdatingPlan = true
      onChange()
      defer {
        isUpdatingPlan = false
        onChange()
      }
      do {
        applyPlan(try await client.updateProjectPlan(request))
        await refresh()
        return .saved
      } catch BridgeServiceIPCCodecError.remoteError(let remote)
        where remote.code == "project_plan_conflict"
      {
        await refresh()
        return .conflict
      } catch BridgeServiceClientError.serviceRestartRequired {
        markUnsupported()
        return .unsupported
      } catch {
        return .failed(BridgeServiceErrorMessage.message(error))
      }
    }

    private func readOnce() async {
      generation &+= 1
      let current = generation
      let projectID = selectedProjectID()
      do {
        let list = try await client.projectProgressList()
        guard current == generation else { return }
        isSupported = true
        if summaries != list.projects {
          summaries = list.projects
          onChange()
        }
      } catch BridgeServiceClientError.serviceRestartRequired {
        if current == generation { markUnsupported() }
        return
      } catch {
        // A transient failure keeps the progress on screen.
      }
      guard let projectID else { return }
      do {
        let value = try await client.projectProgress(projectID: projectID)
        guard current == generation, selectedProjectID() == projectID, detail != value else {
          return
        }
        detail = value
        onChange()
      } catch BridgeServiceClientError.serviceRestartRequired {
        if current == generation { markUnsupported() }
      } catch {
        // A transient failure keeps the detail on screen.
      }
    }

    private func applyPlan(_ plan: MCPProjectPlan) {
      guard let detail, detail.plan.projectID == plan.projectID else { return }
      self.detail = BridgeProjectProgressDetail(
        summary: detail.summary, changes: detail.changes, timeline: detail.timeline, plan: plan)
      onChange()
    }

    private func markUnsupported() {
      isSupported = false
      summaries = []
      detail = nil
      onChange()
    }
  }
#endif

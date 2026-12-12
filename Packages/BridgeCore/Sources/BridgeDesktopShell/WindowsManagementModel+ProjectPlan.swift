#if os(Windows) || os(Linux)
  import BridgeIPC

  extension WindowsManagementModel {
    /// Saves a plan edit and reports a failure; a saved edit shows up through the display itself.
    func updateProjectPlan(_ request: IPCProjectPlanUpdateRequest) async {
      switch await progress.updatePlan(request) {
      case .saved, .busy:
        break
      case .conflict:
        reportProjectPlanFailure("项目计划已在其他位置被修改，已重新载入，请在最新内容上再改一次。")
      case .unsupported:
        reportProjectPlanFailure("后台服务版本较旧，暂不支持编辑项目计划。请重启后台服务后再试。")
      case .failed(let message):
        reportProjectPlanFailure("项目计划保存失败：\(message)")
      }
    }

    private func reportProjectPlanFailure(_ message: String) {
      feedback.postAlert(message, title: "项目计划未保存")
    }
  }
#endif

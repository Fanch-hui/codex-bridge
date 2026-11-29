#if os(Windows) || os(Linux)
  import BridgeDesktopUI
  import BridgeIPC
  import BridgeServiceAppCore

  extension WindowsConnectionModel {
    /// `nil` until a Service status round trip has completed.
    var projectedTunnel: BridgeDesktopTunnelState? {
      guard let tunnel = serviceStatus?.tunnel else { return nil }
      return BridgeDesktopConnectionPresentation.tunnel(
        tunnel, serviceConnected: connectionState == .connected)
    }

    func configureTunnel(tunnelID: String, runtimeKey: String) async {
      await mutate("正在配置 Secure Tunnel…", success: "Secure Tunnel 配置已保存。") {
        _ = try await self.client.configureTunnel(
          IPCTunnelConfigurationRequest(tunnelID: tunnelID, runtimeKey: runtimeKey)
        )
      }
    }

    func setTunnelHTTPProxy(_ httpProxy: String?) async {
      await mutate("正在保存 Tunnel 代理…", success: "Tunnel 代理配置已保存。") {
        _ = try await self.client.setTunnelHTTPProxy(
          IPCTunnelHTTPProxyRequest(httpProxy: httpProxy)
        )
      }
    }

    func connectTunnel() async {
      await mutate("正在连接 Secure Tunnel…", success: "Secure Tunnel 连接已启动。") {
        _ = try await self.client.connectTunnel()
      }
    }

    func disconnectTunnel() async {
      await mutate("正在断开 Secure Tunnel…", success: "Secure Tunnel 已断开。") {
        try await self.client.disconnectTunnel()
      }
    }

    func clearTunnel() async {
      await mutate("正在清除 Secure Tunnel 配置…", success: "Secure Tunnel 配置已清除。") {
        try await self.client.clearTunnel()
      }
    }
  }
#endif

# Dependencies

The package manifests and `Package.resolved` define the Swift dependencies used to build Codex Bridge. Release packages include an SPDX software bill of materials and SHA-256 checksums.

| Component | Selection | Use |
| --- | --- | --- |
| MCP Swift SDK | 0.12.1, vendored with Windows compatibility changes | MCP protocol and transport |
| GRDB.swift | 7.11.1 | SQLite persistence |
| swift-log | 1.15.0 | Structured logging |
| swift-nio | `1a69138cb7f2e63de709c9716e0348ffd6522ac7` | Local HTTP transport; Windows loopback wakeup support |
| swift-crypto | 3.12.0 | Cryptographic hashes and primitives |
| OpenAI tunnel-client | 0.0.23, commit `72a71696e39463b60e1b9a9eb87fe98d75c3aec1` | Secure MCP Tunnel |
| WebView2 SDK | 1.0.4191.47 | Windows embedded browser loader |
| zcode-api and proxy adaptations | `158e7653b738cbed0996243eeabd26f816638e81`, included in dsh-zcode 0.2.1 | ZCode model connection; CC BY-NC-SA 4.0 |

macOS uses WKWebView and XPC. Windows uses WebView2 and named pipes. Linux uses GTK 3 / WebKitGTK 4.1 and Unix domain sockets. All three platforms load the shared local `BridgeDesktopUI` resources.

Codex, Claude Code, OpenCode, DeepSeek Harness, Antigravity, Pi, and Qoder run as separate agent processes, while the built-in Workbench uses the bundled `EmbeddedDSH` runtime. Available capabilities are determined by each installed agent's entrypoint and runtime probe. DeepSeek Harness uses a Node runtime and ACP configuration managed by the Bridge adapter.

## Packaging

- Swift runtime files must match the selected Swift toolchain and target architecture.
- Windows packages include matching SQLite, WebView2 loader, and app-local VC runtime files.
- Tunnel helper binaries are checked for the expected architecture and SHA-256 before staging.
- macOS signs embedded executable components before signing the app, then records the final helper digest.
- Application data and browser profiles remain outside the installation payload.

See [NOTICE](../NOTICE) and the bundled dependency licenses for third-party attribution.

## ZCode proxy license and source

The embedded dsh-zcode package includes zcode-api by TriDefender and contributors and adaptations of its proxy. These components are licensed under [CC BY-NC-SA 4.0](../Integrations/EmbeddedDSH/licenses/ZCODE-UPSTREAM-LICENSE), which requires attribution, noncommercial use and share-alike. The adapter's remaining source is Apache-2.0; see the [third-party notices](../Integrations/EmbeddedDSH/licenses/ZCODE-THIRD-PARTY-NOTICES.md) for attribution and component details.

Release packages include the license and notices in `EmbeddedDSH/licenses/`, and the corresponding upstream and integration source in `EmbeddedDSH/vendor/dsh-zcode-0.2.1.tgz` (the archive's `package/vendor/zcode-api/` and `package/integration/` directories). On macOS, `EmbeddedDSH` is in the app's `Contents/Resources/`; on Windows and Linux it is in the installed payload.

## Tunnel helper supply pin

The official v0.0.23 full-client ZIP files were checked against GitHub Release asset digests on 2026-12-11. Build and staging scripts pin these SHA-256 values and preserve upstream LICENSE, NOTICE, third-party licenses and SPDX metadata. The macOS Universal 2 helper is derived from the two verified thin executables.

| Platform | ZIP SHA-256 | Client SHA-256 |
| --- | --- | --- |
| darwin-amd64 | `26de56db159b428c583e29ddeaf5fdce29847c42bf9cd3b2e05c33ff9fdf11ee` | `370460371b4b6cc9581dce4a6e077741762f63ea3d9bfbb5c256fb48204d9876` |
| darwin-arm64 | `945de1baef2786169f61ea487e6ba5d97ceaa675fa4d4be6f96908eba70232e7` | `3f155c955bc34a52bcb4bca567396d82838c69b68ecf6e89c4657008b6900eb7` |
| windows-amd64 | `9a6916c05318ec1eca4caeb2b1706e6f888560476633784aa93b887519bc5e36` | `c1a06b0ee0f6f5c50eef66069d97a1936188420717f20f9461e39d5f127932a4` |
| windows-arm64 | `29e8c117560d0ec4b81c0ae4ce99d9469a4070a6c842ce18af8f46a0c7270ba1` | `4c1b3091805271d84db474a2558a67bb9ea31f4eb5be5dd19b28bae02afa3eb6` |
| linux-amd64 | `efec9415c4a565f569d93cb535782428bf53d0ec9566afbb80a352e8525c192f` | `6e70d8b256390aa4b7382a5a621eb48450e96606700c43e1afa438539c8dd906` |
| linux-arm64 | `eb2613d8d6dbcfdb6ed1babf9e7cedb031a4294e9ebddeead74b59621a06787a` | `e1377314e2488f8a51a5a27243f380164c2b92a40e1ae34e1f1a9b4908c4ff49` |

Official source and artifacts: [OpenAI tunnel-client v0.0.23](https://github.com/openai/tunnel-client/releases/tag/v0.0.23).

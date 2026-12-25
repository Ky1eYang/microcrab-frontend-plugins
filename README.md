# MicroCrab Frontend Plugins

This repository builds WebAssembly Component plugins for the MicroCrab browser client.
Each plugin uses a WIT world that declares the host interfaces it can import.

Current examples include:

- [Variables Injector](<plugins/variables-injector/>) (`variables-injector`) manages ordinary Client-owned variables using checked, single-key writes. Reopen the submitted draft in the same live scope and observe a pending operation by its original ID.
- [MCP Bridge](<plugins/mcp-bridge/>) (`mcp-bridge`) connects configured MCP servers to MicroCrab's tool interface.
- [Output Translator](<plugins/output-translator/>) (`output-translator`) translates settled conversation text and publishes variants for browser display.
- [Prompt Redactor](<plugins/prompt-redactor/README.md>) (`prompt-redactor`) scans pasted text locally and lets users review and copy a bounded redacted preview.
- [External Speaker Test](<plugins/external-speaker-test/>) (`external-speaker-test`) is an opt-in visual plugin for sending a text message to an authorized Session over A2A and inspecting its replies.

## Build

Install Zig 0.13.0 and `wasm-tools` on your `PATH`.

### Aggregate build (repository root)

Run these commands from the plugin repository root.

```powershell
zig build
zig build output-translator
zig build test
```

`zig build`, `zig build component`, and `zig build all` build and validate all bundled components by default (excluding External Speaker Test). Use `-Dplugins=variables-injector,output-translator` to select plugins for an aggregate target. `zig build test` runs native tests for the selected plugins plus the installer tests.

### Standalone build (plugin directory)

Run these commands from any `plugins/<slug>/` directory in a full checkout of
this plugin repository:

```sh
zig build           # Build and validate just this Component
zig build test      # Run just this plugin's native unit tests
zig build component # Explicit equivalent of the default Component build
```

Each plugin declares its own package inputs and local dependencies in
`build.zig.zon`. A copied plugin directory alone is not a complete source tree:
it needs the checkout's shared library, bundler, and WIT mirror. The aggregate
`-Dplugins` selection, installer tests, and browser staging targets remain at
the repository root only.

Both entry points write `zig-out/bin/<stem>.component.wasm` under their own
build root by default. Each plugin's registration sets `<stem>`, and the
default guest optimization is `ReleaseSmall`. Ordinary builds leave browser
asset directories untouched.

### External Speaker Test

External Speaker Test is disabled by default. Use a disposable test Session and
speaker key. Enable External Messaging on the destination Project, then enable
the plugin in the browser. Disabling External Messaging suspends ingress and
reply observation without revoking the credential.

Build with `zig build component -Dplugins=external-speaker-test`. Run native tests
with `zig build external-speaker-test-test`. The package commands `zig build
component` and `zig build test` work from `plugins/external-speaker-test`. Neither
build needs a deployment address.

1. Open a Session. Select its connected Server or paste the exact RPC URL from
   the destination Session's external speaker settings. The address must use
   HTTPS or loopback HTTP and end in `/api/v1/a2a/sessions/<session-id>`.
2. Approve POST access to that exact URL with the test speaker key. An old
   Inbox grant can only be revoked. The new address needs fresh approval.
   The Host saves credentials in browser local storage. The webview clears the
   key field after submission. The request and cURL previews use a placeholder.
3. Review the draft and send once. The plugin negotiates
   `urn:microcrab:a2a:external-dialogue:v1` on that same URL. It sends
   `message/send` with one UUIDv4 as both `Idempotency-Key` and `messageId`.
   A nonterminal Task opens a read-only `tasks/resubscribe` POST stream.
   Admission, explicit reply text, stream interruption and terminal reason
   appear separately. The panel shows at most 8 KiB of reply text.
4. If the acknowledgement is lost, use **Check operation**. Before sending,
   the plugin saves the latest operation UUID under the current Server, owner,
   plugin, open Session and grant incarnation. It stores no draft or key in this
   record. Reopen the same Session and destination or enter an earlier UUID to
   call `microcrab/operations/get`. A missing receipt leaves the outcome uncertain.
   Use **Fetch task** (`tasks/get`) for replies after an interruption. A historical
   receipt without a task alias still shows its admission state.
5. **Close replies** calls `microcrab/dialogues/close`. The message stays in the
   Session and the turn continues. A turn with no explicit reply settles
   automatically. Check the operation or fetch the task if closure is uncertain.
   Nothing reconnects or resends automatically.
6. **Revoke each grant and wait for confirmation after testing.** Leaving the
   page, switching Sessions or closing the browser keeps saved credentials.
   Revoke the disposable key at the issuing Server as well.

Webview code has no direct network access. Browser and Wisp v1/v2 transports
omit login cookies, reject redirects and avoid direct fallback. Direct
cross-origin Browser requests need target-side CORS, including exposure of
`X-A2A-Extensions`. The Host HTTP deadline applies to the stream. Configure a
longer deadline in the plugin manager for slow turns.

## Stage components for the browser

From the plugin repository root, run an explicit staging target. Relative `-Dinstall-dir` paths are resolved from that root.

```powershell
zig build install-output-translator -Dinstall-dir=../microcrab-apps/microcrab-web/frontend/public/plugins
```

Use `install-frontend` for all selected plugins or `install-<slug>` for one. Without `-Dinstall-dir`, both targets stage to `../microcrab-apps/microcrab-web/frontend/public/plugins` and `../public/plugins`. The installer writes content-addressed components and atomically updates each destination's `current.json`.

If using the MicroCrab superproject, run these commands from its root. The second command stages to the specified directory, relative to the caller's working directory.

```powershell
cargo xtask wasm zig-plugins -p output-translator
cargo xtask wasm zig-plugins -p output-translator --install-dir microcrab-apps/microcrab-web/frontend/public/plugins
```

## Reference

- [Architecture and ABI specification](<SPECIFICATION.md>)
- [Client plugin WIT mirror](<wit/client-plugin.wit>)
- [Output Translator UI contract](<plugins/output-translator/ui/README.md>)
- [Repository development rules](<AGENTS.md>)

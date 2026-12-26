# microcrab-frontend-plugins

Zig WebAssembly Component client plugins for the MicroCrab browser UI
(`microcrab-apps/microcrab-web`). Each plugin declares its required capabilities
through canonical client-plugin WIT imports and renders into governed browser UI
targets (`sidebar`, `expanded-page`, `session-tab`, `block-slot`, `setting-page`).

## Included Plugins

- **[Variables Injector](plugins/variables-injector/)** (`variables-injector`):
  Manages client-owned Session variables with checked single-key writes.
- **[MCP Bridge](plugins/mcp-bridge/)** (`mcp-bridge`):
  Connects configured MCP servers to MicroCrab's client tool interface.
- **[Output Translator](plugins/output-translator/)** (`output-translator`):
  Translates settled conversation replies and publishes display variants.
- **[Prompt Redactor](plugins/prompt-redactor/README.md)** (`prompt-redactor`):
  Scans pasted text locally and provides a bounded redaction preview before sending.
- **[External Speaker Test](plugins/external-speaker-test/)** (`external-speaker-test`):
  Opt-in visual test console for sending A2A messages to an authorized Session
  and inspecting replies (excluded from default aggregate builds).

## Quick Use

Ensure Zig and `wasm-tools` are installed on `PATH`.

### Build plugins

From the repository root, build and validate all default bundled plugins (or
filter with `-Dplugins=<slug1>,<slug2>`):

```sh
zig build
zig build test
```

You can also run `zig build` and `zig build test` inside an individual
`plugins/<slug>/` directory within a full repository checkout. Compiled
components are emitted under `zig-out/bin/<stem>.component.wasm`.

### Stage into the browser UI

Install content-addressed plugin bundles and update `current.json` in a target
`public/plugins` directory:

```sh
zig build install-frontend -Dinstall-dir=../microcrab-apps/microcrab-web/frontend/public/plugins
```

Or from the MicroCrab superproject root:

```sh
cargo xtask wasm zig-plugins \
  -p variables-injector -p mcp-bridge -p output-translator -p prompt-redactor \
  --install-dir microcrab-apps/microcrab-web/frontend/public/plugins
```

### External Speaker Test

Build explicitly with `zig build component -Dplugins=external-speaker-test`.
Enable **External Messaging** on a disposable target Project, approve `POST`
access to the destination Session's `/api/v1/a2a/sessions/<session-id>` RPC URL
with a disposable speaker key, and revoke both the browser grant and Server
speaker key when finished testing.

## Development and Documentation

See [`SPECIFICATION.md`](SPECIFICATION.md) for the local Zig plugin ABI layout.
Full browser plugin contracts, host resource governance, and acceptance matrices
are maintained in the MicroCrab superproject root (`docs/`).

## License

MIT License.

const std = @import("std");
const helpers = @import("shared").helpers;
const variables_injector = @import("plugins/variables-injector/build.zig");
const mcp_bridge = @import("plugins/mcp-bridge/build.zig");
const translator = @import("plugins/output-translator/build.zig");
const prompt_redactor = @import("plugins/prompt-redactor/build.zig");
const speaker = @import("plugins/external-speaker-test/build.zig");

pub fn build(b: *std.Build) void {
    const context = helpers.Context.init(b);
    const bundled = [_]helpers.PluginArtifacts{
        variables_injector.register(b, context, b.path("plugins/variables-injector")),
        mcp_bridge.register(b, context, b.path("plugins/mcp-bridge")),
        translator.register(b, context, b.path("plugins/output-translator")),
        prompt_redactor.register(b, context, b.path("plugins/prompt-redactor")),
    };
    const plugins = bundled ++ [_]helpers.PluginArtifacts{
        speaker.register(b, context, b.path("plugins/external-speaker-test")),
    };
    const selection = b.option([]const u8, "plugins", "Comma-separated aggregate selection (default builtins; opt-in plugins require explicit selection)");
    const install_directory = b.option([]const u8, "install-dir", "Override browser installation destinations with this directory");
    if (install_directory) |directory| {
        if (directory.len == 0) {
            std.log.err("install-dir must be nonempty", .{});
            b.invalid_user_input = true;
            return;
        }
    }
    const selected = selectPlugins(b.allocator, &plugins, &bundled, selection) catch |err| {
        std.log.err("invalid plugins selection: {s}; use comma-separated registered plugin slugs", .{@errorName(err)});
        b.invalid_user_input = true;
        return;
    };
    const all = b.step("all", "Build and validate selected WIT Components");
    const component = b.step("component", "Build and validate selected WIT Components");
    const tests = b.step("test", "Run native plugin and installer tests");
    for (selected) |plugin| {
        all.dependOn(plugin.component_step);
        component.dependOn(plugin.component_step);
        b.getInstallStep().dependOn(plugin.component_step);
        tests.dependOn(plugin.test_step);
    }
    const installer_source = b.dependency("tools", .{}).path("install.zig");
    const installer = b.addExecutable(.{
        .name = "install_plugins",
        .root_source_file = installer_source,
        .target = b.host,
        .optimize = .Debug,
    });
    installer.root_module.addImport("shared", context.shared);
    const installer_tests = b.addTest(.{
        .root_source_file = installer_source,
        .target = b.host,
        .optimize = .Debug,
    });
    installer_tests.root_module.addImport("shared", context.shared);
    const installer_test = b.step("installer-test", "Run native aggregate installer tests");
    installer_test.dependOn(&installer.step);
    installer_test.dependOn(&b.addRunArtifact(installer_tests).step);
    const shared_test = b.step("shared-test", "Run shared ABI, allocator, and JSON helper tests");
    for ([_][]const u8{ "shared/src/memory.zig", "shared/src/json.zig", "shared/src/abi.zig", "shared/src/tool_tree.zig" }) |src_path| {
        const t = b.addTest(.{
            .root_source_file = b.path(src_path),
            .target = b.host,
            .optimize = .Debug,
        });
        shared_test.dependOn(&b.addRunArtifact(t).step);
    }
    tests.dependOn(shared_test);
    tests.dependOn(installer_test);

    const fixture_step = b.step("tool-tree-fixtures", "Build and validate test-only ABI 0.4.1 tool-tree fixture Components");
    const fixture_defs = [_]struct { stem: []const u8, world: []const u8, source: []const u8, wit_override: ?[]const u8 = null }{
        .{ .stem = "local-tool-tree", .world = "local-tool-tree", .source = "fixtures/local-tool-tree/main.zig" },
        .{ .stem = "network-tool-tree", .world = "network-tool-tree", .source = "fixtures/network-tool-tree/main.zig" },
        .{ .stem = "dual-network-tool-tree", .world = "dual-network-tool-tree", .source = "fixtures/dual-network-tool-tree/main.zig" },
        .{ .stem = "bad-sig-tool-tree", .world = "bad-sig-tool-tree", .source = "fixtures/bad-sig-tool-tree/main.zig", .wit_override = "fixtures/bad-sig-tool-tree/bad.wit" },
    };
    for (fixture_defs) |def| {
        const wasm = b.addExecutable(.{
            .name = def.stem,
            .root_source_file = b.path(def.source),
            .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }),
            .optimize = context.optimize,
        });
        wasm.entry = .disabled;
        wasm.rdynamic = true;
        wasm.root_module.addImport("shared", context.shared);
        const embed = b.addSystemCommand(&.{ "wasm-tools", "component", "embed" });
        embed.addFileArg(if (def.wit_override) |w| b.path(w) else context.wit);
        embed.addArgs(&.{ "-w", def.world });
        embed.addFileArg(wasm.getEmittedBin());
        embed.addArg("-o");
        const embedded = embed.addOutputFileArg(b.fmt("{s}.embedded.wasm", .{def.stem}));
        const componentize = b.addSystemCommand(&.{ "wasm-tools", "component", "new" });
        componentize.addFileArg(embedded);
        componentize.addArg("-o");
        const component_out = componentize.addOutputFileArg(b.fmt("{s}.component.wasm", .{def.stem}));
        const validate = b.addSystemCommand(&.{ "wasm-tools", "validate" });
        validate.addFileArg(component_out);
        const wit_check = b.addSystemCommand(&.{ "wasm-tools", "component", "wit" });
        wit_check.addFileArg(component_out);
        wit_check.addArg("-o");
        _ = wit_check.addOutputFileArg(b.fmt("{s}.wit", .{def.stem}));
        const install_fix = b.addInstallFileWithDir(component_out, .bin, b.fmt("{s}.component.wasm", .{def.stem}));
        install_fix.step.dependOn(&validate.step);
        install_fix.step.dependOn(&wit_check.step);
        fixture_step.dependOn(&install_fix.step);
    }

    helpers.addFrontendInstall(b, installer, "install-frontend", selected, install_directory);
    for (plugins) |plugin| {
        helpers.addFrontendInstall(b, installer, b.fmt("install-{s}", .{plugin.slug}), &.{plugin}, install_directory);
    }
}

fn selectPlugins(allocator: std.mem.Allocator, plugins: []const helpers.PluginArtifacts, bundled: []const helpers.PluginArtifacts, selection: ?[]const u8) ![]const helpers.PluginArtifacts {
    const names = selection orelse return bundled;
    var selected = std.ArrayList(helpers.PluginArtifacts).init(allocator);
    var items = std.mem.splitScalar(u8, names, ',');
    while (items.next()) |name| {
        if (name.len == 0) return error.EmptyPluginSelection;
        var found = false;
        for (plugins) |plugin| {
            if (!std.mem.eql(u8, name, plugin.slug)) continue;
            found = true;
            var duplicate = false;
            for (selected.items) |existing| {
                if (std.mem.eql(u8, existing.slug, plugin.slug)) duplicate = true;
            }
            if (!duplicate) try selected.append(plugin);
        }
        if (!found) return error.UnknownPlugin;
    }
    return selected.toOwnedSlice();
}

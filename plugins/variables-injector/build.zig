const std = @import("std");
const helpers = @import("shared").helpers;

pub fn build(b: *std.Build) void {
    helpers.buildStandalone(b, @This());
}

pub fn register(b: *std.Build, ctx: helpers.Context, package: std.Build.LazyPath) helpers.PluginArtifacts {
    return helpers.buildPlugin(b, ctx, package, .{
        .slug = "variables-injector",
        .stem = "variables_injector",
        .id = "microcrab.variables-injector",
        .world = "state-viewer",
        .root_source = "src/main.zig",
        .test_source = "src/state.zig",
        .surfaces = &.{.{ .field = "html", .directory = "ui" }},
    });
}

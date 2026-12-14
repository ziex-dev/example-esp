const std = @import("std");
const ziex = @import("ziex");
const esp = @import("esp");

pub fn build(b: *std.Build) !void {
    const firmware = esp.init(b, .{ .root_source_file = b.path("app/main.zig"), .name = "ziex_esp32_c3" }) orelse return;

    const app = try ziex.init(b, firmware.exe, .{
        .cli = .{ .steps = .{} },
        .app = .{
            .server = .{ .transport = .std },
            .static = .{ .embed = true, .compress = .gzip },
            .features = .{ .kv = .{ .server = .enabled } },
        },
    });

    for (app.platforms) |p| {
        const board = b.createModule(.{ .root_source_file = b.path("app/board.zig") });
        board.addImport("zx", app.zx_module);
        if (p.kind == .server) {
            board.addImport("esp", firmware.module);
            p.addImport("esp", firmware.module);
        }
        p.addImport("board", board);
    }

    firmware.install();
}

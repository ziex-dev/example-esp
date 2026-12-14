const zx = @import("zx");
const esp = @import("esp");
const board = @import("board");

pub fn main(init: zx.Init) !void {
    var app = try zx.App.init(init, board.allocator, .{ .io = board.io, .server = board.server }, {});
    defer app.deinit();

    try board.start();
    try app.start();
}

pub const std_options = zx.std_options;

pub const esp_options: esp.Options = .{ .task_stack_size = 4 * 1024, .main_stack_size = 28 * 1024 };

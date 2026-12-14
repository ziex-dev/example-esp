pub fn GET(route: zx.Route) !void {
    try route.socket.upgrade(Viewer{});
}

pub fn SocketOpen(ctx: zx.SocketOpen(Viewer)) !void {
    _ = board.viewers.fetchAdd(1, .monotonic);
    ctx.socket.subscribe(board.stats_topic);
    var buf: board.Stats.Buffer = undefined;
    try ctx.socket.send(.{ .text = board.Stats.read().encode(&buf) orelse return });
}

/// Viewers send nothing, but ziex only upgrades routes that take messages.
pub fn Socket(_: zx.SocketMessage(Viewer)) void {}

pub fn SocketClose(_: zx.SocketClose(Viewer)) void {
    _ = board.viewers.fetchSub(1, .monotonic);
}

const Viewer = struct {};

const board = @import("board");
const zx = @import("zx");

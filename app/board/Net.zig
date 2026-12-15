const Net = @This();

const std = @import("std");
const zx = @import("zx");
const esp = @import("esp");

const net = esp.net;
const wifi = net.wifi;

ssid_buf: [wifi.max_ssid_len]u8 = @splat(0),
ssid_len: u8 = 0,
password_buf: [wifi.max_password_len]u8 = @splat(0),
password_len: u8 = 0,

pub const address = [4]u8{ 192, 168, 4, 1 };
pub const host = std.fmt.comptimePrint("{d}.{d}.{d}.{d}", .{ address[0], address[1], address[2], address[3] });
pub const url = "http://" ++ host ++ "/";

pub const Mode = enum { station, setup };
pub var mode: Mode = .station;

pub const JoinError = wifi.ConnectError || error{SaveFailed};

pub const Attempt = struct {
    state: State = .idle,
    ssid_buf: [wifi.max_ssid_len]u8 = undefined,
    ssid_len: u8 = 0,
    ip_buf: [16]u8 = undefined,
    ip_len: u8 = 0,
    err: ?JoinError = null,

    pub const State = enum { idle, trying, failed, joined };

    fn init(state: State, name: []const u8) Attempt {
        var a: Attempt = .{ .state = state, .ssid_len = @intCast(name.len) };
        @memcpy(a.ssid_buf[0..name.len], name);
        return a;
    }

    pub fn ssid(a: *const Attempt) []const u8 {
        return a.ssid_buf[0..a.ssid_len];
    }

    pub fn ip(a: *const Attempt) []const u8 {
        return a.ip_buf[0..a.ip_len];
    }
};

const saved_key = "wifi";
const connect_timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } };
const join_timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };
const retry_interval: std.Io.Duration = .fromSeconds(60);

var mutex: std.Io.Mutex = .init;
var current: Attempt = .{};
var pending: ?Net = null;
var retry: ?Net = null;

pub fn connect(hostname: []const u8, setup_ssid: []const u8) !void {
    if (esp.qemu) {
        const ethernet = net.ethernet.interface();
        try ethernet.waitForAddress(esp.io, connect_timeout);
        try net.mdns.start(ethernet, hostname);
        std.log.info("on Ethernet as http://{s}/", .{ethernet.address()});
        return;
    }
    const saved = load();
    if (saved) |*n| {
        if (wifi.connect(esp.io, n.ssid(), n.password(), connect_timeout)) {
            try net.mdns.start(wifi.station(), hostname);
            _ = try esp.Thread.spawn(.{}, wifi.stayConnected, .{esp.io});
            std.log.info("on `{s}` as http://{s}.local/ and http://{s}/", .{ n.ssid(), hostname, wifi.station().address() });
            return;
        } else |err| std.log.warn("couldn't join `{s}`: {t}", .{ n.ssid(), err });
    }
    mode = .setup;
    retry = saved;
    const access_point = try wifi.startAccessPoint(setup_ssid, address);
    try net.dhcp.serve(access_point, .{ .captive_portal = url });
    try net.dns.serve(access_point);
    _ = try esp.Thread.spawn(.{ .stack_size = 8 * 1024 }, run, .{});
    std.log.info("join `{s}` and open {s}", .{ setup_ssid, url });
}

pub fn attempt() Attempt {
    mutex.lockUncancelable(esp.io);
    defer mutex.unlock(esp.io);
    return current;
}

pub fn retrying() ?[]const u8 {
    return if (retry) |*n| n.ssid() else null;
}

pub fn join(name: []const u8, passphrase: []const u8) !void {
    const n: Net = try .init(name, passphrase);
    mutex.lockUncancelable(esp.io);
    defer mutex.unlock(esp.io);
    if (pending != null) return error.Busy;
    pending = n;
    current = .init(.trying, n.ssid());
}

fn init(name: []const u8, passphrase: []const u8) error{InvalidNetwork}!Net {
    if (name.len == 0 or name.len > wifi.max_ssid_len or passphrase.len > wifi.max_password_len) return error.InvalidNetwork;
    var n: Net = .{ .ssid_len = @intCast(name.len), .password_len = @intCast(passphrase.len) };
    @memcpy(n.ssid_buf[0..name.len], name);
    @memcpy(n.password_buf[0..passphrase.len], passphrase);
    return n;
}

fn ssid(n: *const Net) []const u8 {
    return n.ssid_buf[0..n.ssid_len];
}

fn password(n: *const Net) []const u8 {
    return n.password_buf[0..n.password_len];
}

fn load() ?Net {
    return zx.kv.as(esp.allocator, saved_key, Net) catch null;
}

fn save(n: *const Net) !void {
    try zx.kv.putAs(esp.allocator, saved_key, n.*, .{});
}

fn run() void {
    const io = esp.io;
    var next_retry = std.Io.Clock.boot.now(io).addDuration(retry_interval);
    while (true) {
        io.sleep(.fromMilliseconds(250), .awake) catch {};
        mutex.lockUncancelable(io);
        const next = pending;
        mutex.unlock(io);
        if (next) |*n| {
            n.switchTo();
        } else if (retry) |*n| {
            const now = std.Io.Clock.boot.now(io);
            if (now.compare(.lt, next_retry)) continue;
            next_retry = now.addDuration(retry_interval);
            n.rejoin();
        }
    }
}

fn rejoin(n: *const Net) void {
    if (wifi.clients.load(.monotonic) > 0) return;
    wifi.connect(esp.io, n.ssid(), n.password(), join_timeout) catch return;
    std.log.info("`{s}` is back, restarting to join it", .{n.ssid()});
    esp.restart();
}

fn switchTo(n: *const Net) void {
    var result: Attempt = .init(.joined, n.ssid());
    if (wifi.connect(esp.io, n.ssid(), n.password(), join_timeout)) {
        const ip = wifi.station().address();
        result.ip_len = @intCast(@min(ip.len, result.ip_buf.len));
        @memcpy(result.ip_buf[0..result.ip_len], ip[0..result.ip_len]);
        n.save() catch {
            result.state = .failed;
            result.err = error.SaveFailed;
        };
    } else |err| {
        result.state = .failed;
        result.err = err;
    }
    mutex.lockUncancelable(esp.io);
    current = result;
    pending = null;
    mutex.unlock(esp.io);
    if (result.state == .joined) {
        esp.io.sleep(.fromSeconds(10), .awake) catch {};
        esp.restart();
    }
}

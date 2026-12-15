const std = @import("std");
const zx = @import("zx");
const esp = @import("esp");

pub const Net = @import("board/Net.zig");

const on_board = !@import("builtin").cpu.arch.isWasm();

pub const hostname = "esp32.ziex";
pub const allocator = if (on_board) esp.allocator else zx.allocator;
pub const io: std.Io = if (on_board) esp.io else .failing;

pub const server: zx.App.Config.ServerConfig = .{
    .address = "0.0.0.0",
    .port = 80,
    .thread_pool = .{ .count = 1, .backlog = 2, .buffer_size = 8 * 1024 },
    .workers = .{ .max_conn = 8 },
    .websocket = .{ .max_connections = 4 },
    .timeout = .{ .keepalive = .fromSeconds(5) },
    .request = .{ .buffer_size = 2048 },
    .response = .{ .buffer_size = 2048 },
};

pub const stats_topic = "stats";
pub var viewers: std.atomic.Value(u32) = .init(0);

var boots: u32 = 0;
var visits: std.atomic.Value(u32) = .init(0);
var saved_visits: u32 = 0;
var saved_at: std.atomic.Value(u32) = .init(0);
var publisher: ?std.Io.Future(void) = null;
var cpu_percent: std.atomic.Value(u8) = .init(0);
/// Tenths of a °C.
var chip_temp_tenths: std.atomic.Value(i16) = .init(no_reading);
const no_reading = std.math.minInt(i16);

pub fn start() !void {
    if (!on_board) return;
    boots = countBoot() catch |err| blk: {
        std.log.err("boot count: {t}", .{err});
        break :blk 0;
    };
    saved_visits = loadCount("visits") catch 0;
    visits.store(saved_visits, .monotonic);
    try Net.connect(hostname, "Ziex Setup - ESP32");
    publisher = try io.concurrent(publish, .{});
}

pub fn visit() void {
    if (!on_board) return;
    _ = visits.fetchAdd(1, .monotonic);
    saveVisits();
}

pub const Stats = struct {
    uptime_s: u32 = 0,
    cpu: u32 = 0,
    rssi: i8 = 0,
    viewers: u32 = 0,
    ram_used: u32 = 0,
    ram_peak: u32 = 0,
    ram_total: u32 = 1,
    flash_used: u32 = 0,
    flash_total: u32 = 1,
    files_used: u32 = 0,
    files_total: u32 = 1,
    /// Tenths of a °C; null in QEMU, which lacks the sensor.
    chip_temp_tenths: ?i16 = null,
    boots: u32 = 0,
    visits: u32 = 0,

    pub const Buffer = [384]u8;

    pub fn read() Stats {
        const ram = esp.usage.ram();
        const flash = esp.usage.flash();
        const files = esp.usage.storage();
        return .{
            .uptime_s = uptime(),
            .cpu = cpu_percent.load(.monotonic),
            .rssi = esp.net.wifi.rssi(),
            .viewers = viewers.load(.monotonic),
            .ram_used = ram.used,
            .ram_peak = ram.peak,
            .ram_total = ram.total,
            .flash_used = flash.used,
            .flash_total = flash.total,
            .files_used = files.used,
            .files_total = @max(files.total, 1),
            .chip_temp_tenths = switch (chip_temp_tenths.load(.monotonic)) {
                no_reading => null,
                else => |t| t,
            },
            .boots = boots,
            .visits = visits.load(.monotonic),
        };
    }

    pub fn encode(s: Stats, buf: *Buffer) ?[]const u8 {
        var w: std.Io.Writer = .fixed(buf);
        zx.util.zxon.serialize(s, &w, .{}) catch return null;
        return w.buffered();
    }
};

fn publish() void {
    var cpu: esp.usage.Cpu = .init(io);
    const chip_temperature: ?esp.sensor.ChipTemperature = if (esp.qemu) null else esp.sensor.ChipTemperature.init(io) catch return;
    defer if (chip_temperature) |t| t.deinit();
    while (true) {
        io.sleep(.fromSeconds(1), .awake) catch return;
        if (cpu.percent(io)) |percent| cpu_percent.store(percent, .monotonic);
        if (chip_temperature) |t| {
            const reading = t.read(io) catch return;
            chip_temp_tenths.store(@intFromFloat(@round(reading.celsius * 10)), .monotonic);
        }
        saveVisits();
        if (viewers.load(.monotonic) == 0) continue;
        var buf: Stats.Buffer = undefined;
        _ = zx.App.Server.PubSub.publishAll(io, stats_topic, Stats.read().encode(&buf) orelse continue);
    }
}

fn countBoot() !u32 {
    const n = try loadCount("boots") + 1;
    try zx.kv.putAs(allocator, "boots", n, .{});
    return n;
}

fn saveVisits() void {
    const now = uptime();
    const last = saved_at.load(.monotonic);
    const n = visits.load(.monotonic);
    if (n == saved_visits or now - last < 60) return;
    if (saved_at.cmpxchgStrong(last, now, .monotonic, .monotonic) != null) return;
    zx.kv.putAs(allocator, "visits", n, .{}) catch |err| return std.log.err("visit count: {t}", .{err});
    saved_visits = n;
}

fn loadCount(key: []const u8) !u32 {
    const value = zx.kv.as(allocator, key, u32) catch |err| switch (err) {
        error.InvalidType => null,
        else => return err,
    };
    return value orelse 0;
}

fn uptime() u32 {
    return @intCast(std.Io.Clock.boot.now(io).toSeconds());
}

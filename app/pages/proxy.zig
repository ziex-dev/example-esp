/// In setup mode, redirects every other host to the setup page, so phones open it as
/// a captive portal.
pub fn Proxy(proxy: *zx.Proxy) !void {
    if (Net.mode != .setup) return proxy.next();
    const host = proxy.request.headers.get("Host") orelse return proxy.next();
    if (std.mem.eql(u8, host, Net.host)) return proxy.next();
    proxy.response.redirect(Net.url, .found);
    proxy.abort();
}

const Net = @import("board").Net;
const zx = @import("zx");
const std = @import("std");

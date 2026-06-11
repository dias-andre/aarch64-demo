const std = @import("std");
pub const UART_BASE: u64 = 0x09000000;
const UART_DR: *volatile u8 = @ptrFromInt(UART_BASE);
const UART_FR: *volatile u32 = @ptrFromInt(UART_BASE + 0x18);
const TXFF: u32 = 1 << 5;

pub fn write(str: []const u8) void {
    var i: u32 = 0;
    while (i < str.len) : (i += 1) {
        // TXFF poll
        while ((UART_FR.* & TXFF) != 0) {}
        UART_DR.* = str[i];
    }
}

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [256]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch {
        write("## printf error: Buffer Overflow");
        return;
    };
    write(msg);
}

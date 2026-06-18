const std = @import("std");
pub const UART_PHYS: u64 = 0x09000000;
pub const UART_VIRT: usize = 0xFFFFFFFFB0000000;
const TXFF: u32 = 1 << 5;

var UART_BASE: u64 = UART_PHYS;
pub fn write(str: []const u8) void {
    const UART_DR: *volatile u8 = @ptrFromInt(UART_BASE);
    const UART_FR: *volatile u32 = @ptrFromInt(UART_BASE + 0x18);
    var i: u32 = 0;
    while (i < str.len) : (i += 1) {
        // TXFF poll
        while ((UART_FR.* & TXFF) != 0) {}
        UART_DR.* = str[i];
    }
}

pub fn set_base(new_base: usize) void {
    UART_BASE = new_base;
}

var buf: [1024]u8 = undefined;

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch {
        write("## printf error: Buffer Overflow");
        return;
    };
    write(msg);
}

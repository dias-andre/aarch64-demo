const std = @import("std");
const uart = @import("./uart.zig");

export fn bootmain(dtb_address: u64) callconv(.c) noreturn {
    uart.init();
    uart.printf("Code reached Boot main!\n", .{});
    if (dtb_address == 0) @panic("Device Tree pointer is null (0)!");

    uart.printf("Device Tree pointer 0x{x}\n", .{dtb_address});
    while (true) {}
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.printf("[PANIC]: {s}\n", .{msg});
    while (true) {}
}

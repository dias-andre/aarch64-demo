const std = @import("std");
const uart = @import("./uart.zig");

export fn bootmain(dtb: u64) callconv(.c) noreturn {
    uart.write("Boot main!\n");
    if (dtb == 0) @panic("Device Tree pointer is null! (0)");
    uart.printf("Device Tree Address: 0x{x}\n", .{dtb});
    uart.write("Validating Device Tree...\n");
    while (true) {}
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.write("[PANIC]: ");
    uart.write(msg);
    uart.write("\n");
    while (true) {}
}

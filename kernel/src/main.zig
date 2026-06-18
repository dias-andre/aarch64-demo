const std = @import("std");
const uart = @import("./uart.zig");
const traps = @import("./traps.zig");

export fn kernelmain(dtb: u64) callconv(.c) noreturn {
    uart.write("\n=== Reached kernel main! ===\n\n");
    uart.write("Loading all traps (interrupt handlers)...\n");
    traps.load_alltraps();
    uart.write("Load complete! Kernel and User handlers were online!\n");
    if (dtb == 0) @panic("Invalid device tree address!");
    uart.write("Mapping hardware by Device Tree...\n");

    uart.write("Entering idle loop...\n");
    while (true) {
        asm volatile ("wfi");
    }
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.write("[PANIC]: ");
    uart.write(msg);
    uart.write("\n");
    while (true) {
        asm volatile ("wfi");
    }
}

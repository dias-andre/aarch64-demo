const std = @import("std");
const uart = @import("./uart.zig");
const dt = @import("./device_tree.zig");
const mem = @import("./memory.zig");

extern fn load_vbar() void;

export fn bootmain(dtb: u64) callconv(.c) noreturn {
    uart.write("Boot main!\n");
    load_vbar();
    uart.write("Exception Table loaded!\n");
    if (dtb == 0) @panic("Device Tree pointer is null! (0)");
    uart.printf("Device Tree Address: 0x{x}\n", .{dtb});
    dt.read(dtb);
    const machine_memory = dt.get_memory_info();
    uart.printf("Machine Memory: Start 0x{x}, Size: {d} bytes\n", .{ machine_memory.base, machine_memory.size });
    mem.BuddyAllocator.init_buddy(machine_memory.base, machine_memory.size);
    mem.test_buddy();
    mem.enable_paging(machine_memory.base);
    uart.write("Entering idle loop...");
    while (true) {}
}

export fn exception_handler() void {
    uart.write("## SYNCHRONOUS EXCEPTION ##\n");
    while (true) {
        asm volatile ("wfi");
    }
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.write("[PANIC]: ");
    uart.write(msg);
    uart.write("\n");
    while (true) {}
}

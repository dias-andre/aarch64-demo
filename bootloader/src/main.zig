const std = @import("std");
const uart = @import("./uart.zig");
const traps = @import("./traps.zig");
const dt = @import("./device_tree.zig");
const mem = @import("./memory.zig");
const virtio = @import("./virtio.zig");
const fs = @import("./fs.zig");

export fn bootmain(dtb: u64) callconv(.c) noreturn {
    uart.write("Boot main!\n");
    traps.load_vbar();
    uart.write("Exception Table loaded!\n");
    if (dtb == 0) @panic("Device Tree pointer is null! (0)");
    uart.printf("Device Tree Address: 0x{x}\n", .{dtb});
    dt.Fdt.init(dtb);
    const machine_memory = dt.Fdt.get_memory_info();
    uart.printf("Machine Memory: Start 0x{x}, Size: {d} bytes\n", .{ machine_memory.base, machine_memory.size });
    mem.init(machine_memory.base, machine_memory.size);
    virtio.init();
    fs.init();
    uart.write("Entering idle loop...");
    while (true) {}
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.write("[PANIC]: ");
    uart.write(msg);
    uart.write("\n");
    while (true) {}
}

comptime {
    _ = traps;
}

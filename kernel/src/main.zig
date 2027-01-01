const std = @import("std");
const uart = @import("./uart.zig");
const traps = @import("./traps.zig");
const dt = @import("./device_tree.zig");
const mem = @import("./memory.zig");

export fn kernelmain(dtb: u64) callconv(.c) noreturn {
    uart.write("\n=== Reached kernel main! ===\n\n");
    uart.write("Loading all traps (interrupt handlers)...\n");
    traps.load_alltraps();
    asm volatile ("msr daifclr, #4"); // unmask SError so the CPU can report it
    uart.write("Load complete. Kernel and User handlers initialized.\n");
    const phys_addr = mem.translateV(mem.KERNEL_OFFSET);
    uart.printf("Kernel physical address: 0x{x}\n", .{phys_addr});
    dt.Fdt.init(dtb);
    mem.init();
    mem.updatePointers();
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

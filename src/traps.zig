const uart = @import("./uart.zig");

const TrapFrame = extern struct {
    regs: [31]u64, // reg[0] = x0
    elr_el1: u64,
    spsr_el1: u64,
    sp: u64,
};

const ExceptionData = extern struct {
    esr_el1: u64,
    far_el1: u64,
};

pub extern fn load_vbar() void;

extern fn get_exception_data() callconv(.c) ExceptionData;

export fn exception_handler(frame: *TrapFrame) void {
    uart.write("Exception caught!\n");
    uart.printf("Fault address (ELR): 0x{x}\n", .{frame.elr_el1});
    uart.printf("x0: 0x{x}\n", .{frame.regs[0]});
    const data = get_exception_data();
    uart.printf("esr: 0x{x}, far: 0x{x}\n", .{ data.esr_el1, data.far_el1 });
    while (true) {
        asm volatile ("wfi");
    }
}

export fn irq_handler(_: *TrapFrame) void {
    while (true) {
        asm volatile ("wfi");
    }
}

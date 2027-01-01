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

pub extern fn load_alltraps() void;

extern fn get_exception_data() callconv(.c) ExceptionData;

fn printDataAbortCause(dfsc: u64) void {
    switch (dfsc) {
        0x04 => uart.write("Cause: Translation fault, level 0\n"),
        0x05 => uart.write("Cause: Translation fault, level 1\n"),
        0x06 => uart.write("Cause: Translation fault, level 2\n"),
        0x07 => uart.write("Cause: Translation fault, level 3\n"),
        0x09 => uart.write("Cause: Access flag fault, level 1\n"),
        0x0A => uart.write("Cause: Access flag fault, level 2\n"),
        0x0B => uart.write("Cause: Access flag fault, level 3\n"),
        0x0D => uart.write("Cause: Permission fault, level 1\n"),
        0x0E => uart.write("Cause: Permission fault, level 2\n"),
        0x0F => uart.write("Cause: Permission fault, level 3\n"),
        0x21 => uart.write("Cause: Alignment fault\n"),
        else => uart.printf("Unknown Cause (DFSC: 0x{x})\n", .{dfsc}),
    }
}

pub fn analyzeESR(esr: u64, far: u64) void {
    const ec = (esr >> 26) & 0x3F; // Exception Class (Bits 31:26)
    const iss = esr & 0x1FFFFFF; // Instruction Specific Syndrome (Bits 24:0)

    uart.printf("--- Exception Details ---\n", .{});
    uart.printf("ESR: 0x{x} | FAR: 0x{x}\n", .{ esr, far });
    uart.printf("Exception Class (EC): 0x{x}\n", .{ec});

    switch (ec) {
        0x15 => uart.write("Type: SVC (System Call) instruction execution\n"),
        0x20 => uart.write("Type: Instruction Abort from a lower Exception Level\n"),
        0x21 => uart.write("Type: Instruction Abort from current Exception Level\n"),
        0x24 => uart.write("Type: Data Abort from a lower Exception Level\n"),
        0x25 => {
            uart.write("Type: Data Abort from current Exception Level\n");
            // Se for Data Abort, extraímos os 6 ultimos bits do ISS para ver a causa
            const dfsc = iss & 0x3F;
            printDataAbortCause(dfsc);

            // O Bit 6 do ISS num Data Abort (WnR) diz se foi uma leitura ou escrita
            const wnr = (iss >> 6) & 1;
            if (wnr == 1) {
                uart.write("Action: Failed to write in memmory\n");
            } else {
                uart.write("Action: Failed to read from memory\n");
            }
        },
        0x3C => uart.write("Type: BRK (Breakpoint) instruction execution\n"),
        else => uart.write("Type: Class not found.\n"),
    }
    uart.write("--------------------------\n");
}

export fn kerneltrap(frame: *TrapFrame) void {
    const data = get_exception_data();
    uart.write("!!! EXCEPTION CAUGHT !!!\n");
    uart.printf("Fault address (ELR): 0x{x}\n", .{frame.elr_el1});
    analyzeESR(data.esr_el1, data.far_el1);
    while (true) {
        asm volatile ("wfi");
    }
}

export fn kernelirq(_: *TrapFrame) void {
    uart.write("\nIRQ\n");
}

export fn kernelserror(frame: *TrapFrame) void {
    const data = get_exception_data();
    uart.write("!!! SERROR !!!\n");
    uart.printf("ESR: 0x{x} | ELR: 0x{x}\n", .{ data.esr_el1, frame.elr_el1 });
    while (true) {
        asm volatile ("wfi");
    }
}

export fn usertrap(frame: *TrapFrame) void {
    uart.write("!!! USER EXCEPTION CAUGHT !!!\n");
    uart.printf("Fault address (ELR): 0x{x}\n", .{frame.elr_el1});
    while (true) {
        asm volatile ("wfi");
    }
}

export fn userirq(_: *TrapFrame) void {
    uart.write("\nIRQ\n");
}

const std = @import("std");
const uart = @import("./uart.zig");

const FdtHeader = extern struct {
    magic: u32,
    totalsize: u32,
    off_dt_struct: u32,
    off_dt_strings: u32,
    off_mem_rsvmap: u32,
    version: u32,
    last_comp_version: u32,
    boot_cpuid_phys: u32,
    size_dt_strings: u32,
    size_dt_struct: u32,
};

const FdtToken = enum(u32) {
    BeginNode = 0x00000001,
    EndNode = 0x00000002,
    Prop = 0x00000003,
    Nop = 0x00000004,
    StructEnd = 0x00000009,
};

const FdtReserveEntry = extern struct {
    address: u64,
    size: u64,
};

fn validate_dtb(address: u64) void {
    uart.write("Validating Device Tree...\n");
    const header = @as(*const FdtHeader, @ptrFromInt(address));
    const magic = @byteSwap(header.magic);
    const version = @byteSwap(header.version);
    const totalsize = @byteSwap(header.totalsize);
    if (magic != 0xd00dfeed) @panic("Invalid Device Tree magic!");
    if (version < 17) @panic("Invalid Device Tree version!");
    uart.printf(" - Version: {d}\n", .{version});
    uart.printf(" - Total Size: {d} bytes\n", .{totalsize});
    uart.write("Reading Memory Reservation Block...\n");
    const mem_rsvmap = @byteSwap(header.off_mem_rsvmap) + address;
    uart.printf(" - Block address: 0x{x}\n", .{mem_rsvmap});
    uart.write("Reserved Regions: \n");
    var region_count: usize = 0;
    var ptr: usize = mem_rsvmap;
    var entry: *FdtReserveEntry = @ptrFromInt(ptr);
    while (true) {
        const rsv_address = @byteSwap(entry.address);
        const rsv_size = @byteSwap(entry.size);
        if (rsv_address == 0 and rsv_size == 0) break;
        uart.printf(" - Region base: 0x{x}, Size: {d} bytes\n", .{ rsv_address, rsv_size });
        region_count += 1;
        ptr += 16;
        entry = @ptrFromInt(ptr);
    }
    uart.printf("Found {d} reserved regions.\n", .{region_count});

    uart.write("Validating Structure Block...\n");
    const str_block = @byteSwap(header.off_dt_struct) + address;
    uart.printf(" Block start: 0x{x}\n", .{str_block});
}
extern fn load_vbar() void;

export fn bootmain(dtb: u64) callconv(.c) noreturn {
    uart.write("Boot main!\n");
    if (dtb == 0) @panic("Device Tree pointer is null! (0)");
    uart.printf("Device Tree Address: 0x{x}\n", .{dtb});
    validate_dtb(dtb);
    load_vbar();
    uart.write("Exception Table loaded!\n");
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

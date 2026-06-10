const uart = @import("./uart.zig");
const std = @import("std");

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

const MachineMemoryInfo = struct { base: u64, size: u64 };

var root_node_props: struct { size_cells: u32, address_cells: u32 } = undefined;
var machine_memory: MachineMemoryInfo = undefined;

pub fn get_memory_info() MachineMemoryInfo {
    return machine_memory;
}

pub fn read(address: u64) void {
    uart.write("Reading Device Tree...\n");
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
    parse_structure_block(header, @byteSwap(header.off_dt_struct));
    if (machine_memory.size == 0) @panic("Device Tree Error: failed to get machine memory!");
    uart.printf("Machine Memory: Start 0x{x}, Size: {d} bytes\n", .{ machine_memory.base, machine_memory.size });
}

inline fn align4(addr: usize) usize {
    return (addr + 3) & ~@as(usize, 3);
}

fn parse_structure_block(header: *const FdtHeader, struct_offset: u32) void {
    const address = @intFromPtr(header);
    uart.write("Parsing Structure Block...\n");
    uart.printf("Structure Block Address: 0x{x}", .{address + struct_offset});
    uart.write("\n--- Scanning Device Tree Nodes ---\n");

    var ptr: usize = address + struct_offset;
    var depth: usize = 0;
    var in_memory_node: bool = false;
    var in_root_node: bool = false;
    while (true) {
        const token_raw = @byteSwap(@as(*const u32, @ptrFromInt(ptr)).*);
        ptr += 4;

        const token: FdtToken = @enumFromInt(token_raw);

        switch (token) {
            .BeginNode => {
                const name_ptr = @as([*]const u8, @ptrFromInt(ptr));

                var len: usize = 0;
                while (name_ptr[len] != 0) {
                    len += 1;
                }

                if (len == 0) {
                    printIndent(depth);
                    uart.write("Node: /\n");
                    in_root_node = true;
                } else {
                    const name_slice = name_ptr[0..len];
                    printIndent(depth);
                    uart.printf("Node: {s}\n", .{name_slice});
                    if (std.mem.startsWith(u8, name_slice, "memory@")) {
                        in_memory_node = true;
                    }
                    in_root_node = false;
                }

                depth += 1;

                ptr += len + 1;

                ptr = align4(ptr);
            },

            .EndNode => {
                if (depth > 0) depth -= 1;
                if (in_memory_node) in_memory_node = false;
            },

            .Prop => {
                const prop_header = @as(*const extern struct {
                    len: u32,
                    nameoff: u32,
                }, @ptrFromInt(ptr));
                const prop_len = @byteSwap(prop_header.len);
                if (prop_len > 0) {
                    const name_addr: [*]const u8 = @ptrFromInt(@byteSwap(prop_header.nameoff) + @byteSwap(header.off_dt_strings) + address);
                    var len: usize = 0;
                    while (name_addr[len] != 0) {
                        len += 1;
                    }
                    const name_slice = name_addr[0..len];
                    depth += 1;
                    printIndent(depth);
                    uart.printf("{s}\n", .{name_slice});
                    depth -= 1;

                    if (in_root_node) {
                        if (std.mem.eql(u8, name_slice, "#size-cells")) {
                            const prop: *const u32 = @ptrFromInt(ptr + 8);
                            root_node_props.size_cells = @byteSwap(@constCast(prop).*);
                        }
                        if (std.mem.eql(u8, name_slice, "#address-cells")) {
                            const prop: *const u32 = @ptrFromInt(ptr + 8);
                            root_node_props.address_cells = @byteSwap(@constCast(prop).*);
                        }
                    }

                    if (in_memory_node) {
                        if (std.mem.eql(u8, name_slice, "reg")) {
                            const reg_data = @as([*]const u32, @ptrFromInt(ptr + 8));
                            const total_words = prop_len / 4;
                            const words_per_entry = root_node_props.address_cells + root_node_props.size_cells;
                            const entry_count = total_words / words_per_entry;
                            var i: usize = 0;
                            var word_index: usize = 0;
                            while (i < entry_count) : (i += 1) {
                                const base_addr = read_cells(reg_data, word_index, root_node_props.address_cells);
                                word_index += root_node_props.address_cells;
                                const size = read_cells(reg_data, word_index, root_node_props.size_cells);
                                word_index += root_node_props.size_cells;
                                // uart.printf("- RAM Base: 0x{x}, Size: {d} bytes\n", .{ base_addr, size });
                                machine_memory = .{ .base = base_addr, .size = size };
                            }
                        }
                    }
                }
                ptr += 8 + prop_len;
                ptr = align4(ptr);
            },

            .Nop => {},

            .StructEnd => {
                uart.write("--- End of Device Tree ---\n");
                break;
            },
        }
    }

    // uart.printf("\n Root Node Props: {any}\n", .{root_node_props});
}

fn printIndent(depth: usize) void {
    var i: usize = 0;
    while (i < depth) : (i += 1) {
        uart.write("  ");
    }
}

inline fn read_cells(data_ptr: [*]const u32, index: usize, cell_count: u32) u64 {
    if (cell_count == 1) {
        return @as(u64, @byteSwap(data_ptr[index]));
    } else if (cell_count == 2) {
        const high = @as(u64, @byteSwap(data_ptr[index]));
        const low = @as(u64, @byteSwap(data_ptr[index + 1]));
        return (high << 32) | low;
    }
    return 0;
}

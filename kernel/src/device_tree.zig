const uart = @import("./uart.zig");
// const virtio = @import("./virtio.zig");
const kmem = @import("./memory.zig");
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

const FdtMemoryReservedEntry = extern struct { address: u64, size: u64 };
const MachineMemoryInfo = struct { base: u64, size: u64 };
const RootNodeProps = struct { size_cells: u32, address_cells: u32 };
const FindNodeCallbackFn = *const fn (ptr: u64) bool;
const PropHeader = struct { len: u32, nameoff: u32 };

inline fn align4(addr: usize) usize {
    return (addr + 3) & ~@as(usize, 3);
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

pub const Fdt = struct {
    var header: *const FdtHeader = undefined;
    var version: u64 = undefined;
    var totalsize: u64 = undefined;
    var root: RootNodeProps = undefined;
    var machine_memory: MachineMemoryInfo = undefined;

    pub inline fn get_ptr() u64 {
        return @intFromPtr(header);
    }

    pub inline fn get_size() u64 {
        return totalsize;
    }

    pub inline fn get_memory_info() MachineMemoryInfo {
        return machine_memory;
    }

    pub fn update_header(ptr: usize) void {
        header = @ptrFromInt(ptr);
    }

    pub fn init(address: u64) void {
        uart.write("Reading Device Tree...\n");
        uart.printf("Flat Device Tree address: 0x{x}\n", .{address});

        header = @as(*const FdtHeader, @ptrFromInt(address));
        const magic = @byteSwap(header.magic);
        uart.printf("Magic: 0x{x}\n", .{magic});

        if (magic != 0xd00dfeed) @panic("Invalid Device Tree magic!");
        version = @byteSwap(header.version);
        totalsize = @byteSwap(header.totalsize);

        kmem.StaticLowMemoryZones.register_zone(.{ .base = address, .size = totalsize });

        if (version < 17) @panic("Invalid Device Tree version!");
        uart.printf(" - Version: {d}\n", .{version});
        uart.printf(" - Total Size: {d} bytes\n", .{totalsize});
        uart.write("Reading Memory Reservation Block...\n");
        const mem_rsvmap = @byteSwap(header.off_mem_rsvmap) + address;
        uart.printf(" - Block address: 0x{x}\n", .{mem_rsvmap});
        uart.write("Reserved Regions: \n");
        var region_count: usize = 0;
        var ptr: usize = mem_rsvmap;
        var entry: *FdtMemoryReservedEntry = @ptrFromInt(ptr);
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
        prepare();
        if (machine_memory.size == 0) @panic("Device Tree Error: failed to get machine memory!");
    }

    fn prepare() void {
        const address = @intFromPtr(header);
        const struct_offset = @byteSwap(header.off_dt_struct);
        uart.write("Parsing Structure Block...\n");
        uart.printf("Structure Block Address: 0x{x}", .{address + struct_offset});
        uart.write("\nScanning Device Tree Nodes...\n");

        var ptr: usize = address + struct_offset;

        while (true) {
            const token_raw = @byteSwap(@as(*const u32, @ptrFromInt(ptr)).*);
            const token: FdtToken = @enumFromInt(token_raw);
            ptr += 4;

            switch (token) {
                .BeginNode => {
                    const name_ptr = @as([*]const u8, @ptrFromInt(ptr));

                    var len: usize = 0;
                    while (name_ptr[len] != 0) {
                        len += 1;
                    }

                    if (len == 0) {
                        ptr = parse_root_node(header, align4(ptr + len + 1));
                        continue;
                    }
                    const name_slice = name_ptr[0..len];
                    if (std.mem.startsWith(u8, name_slice, "memory@")) {
                        ptr = parse_memoy_node(header, align4(ptr + len + 1));
                        break;
                    }
                    ptr += len + 1;
                    ptr = align4(ptr);
                },

                .Prop => {
                    const prop_header = @as(*const extern struct {
                        len: u32,
                        nameoff: u32,
                    }, @ptrFromInt(ptr));
                    const prop_len = @byteSwap(prop_header.len);
                    ptr += 8 + prop_len;
                    ptr = align4(ptr);
                },

                .StructEnd => {
                    uart.write("Scam complete!\n");
                    break;
                },

                .EndNode => {},
                .Nop => {},
            }
        }
        uart.write("Parse complete!\n");
    }

    fn parse_structure_block() void {
        const address = @intFromPtr(header);
        const struct_offset = @byteSwap(header.off_dt_struct);
        uart.write("Parsing Structure Block...\n");
        uart.printf("Structure Block Address: 0x{x}", .{address + struct_offset});
        uart.write("\nScanning Device Tree Nodes...\n");

        var ptr: usize = address + struct_offset;

        while (true) {
            const token_raw = @byteSwap(@as(*const u32, @ptrFromInt(ptr)).*);
            const token: FdtToken = @enumFromInt(token_raw);
            ptr += 4;

            switch (token) {
                .BeginNode => {
                    const name_ptr = @as([*]const u8, @ptrFromInt(ptr));

                    var len: usize = 0;
                    while (name_ptr[len] != 0) {
                        len += 1;
                    }

                    if (len == 0) {
                        ptr = parse_root_node(header, align4(ptr + len + 1));
                        continue;
                    }
                    const name_slice = name_ptr[0..len];
                    // if (std.mem.startsWith(u8, name_slice, "memory@")) {
                    //     ptr = parse_memoy_node(header, align4(ptr + len + 1));
                    //     continue;
                    // }
                    if (std.mem.startsWith(u8, name_slice, "virtio_mmio@")) {
                        ptr = parse_virtio_node(header, align4(ptr + len + 1));
                        continue;
                    }
                    ptr += len + 1;
                    ptr = align4(ptr);
                },

                .Prop => {
                    const prop_header = @as(*const extern struct {
                        len: u32,
                        nameoff: u32,
                    }, @ptrFromInt(ptr));
                    const prop_len = @byteSwap(prop_header.len);
                    ptr += 8 + prop_len;
                    ptr = align4(ptr);
                },

                .StructEnd => {
                    uart.write("Scam complete!\n");
                    break;
                },

                .EndNode => {},
                .Nop => {},
            }
        }
    }

    pub fn find_node(nodename: []const u8, callback: FindNodeCallbackFn) !void {
        if (nodename.len == 0) return error.InvalidNodeName;
        var ptr: usize = @intFromPtr(header) + @byteSwap(header.off_dt_struct);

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
                    if (len >= 0) {
                        const name_slice = name_ptr[0..len];

                        if (std.mem.startsWith(u8, name_slice, nodename)) {
                            if (callback(ptr) == true) break;
                        }
                    }
                    ptr += len + 1;
                    ptr = align4(ptr);
                },
                .EndNode => {},
                .Prop => {
                    const prop_header: *const PropHeader = @ptrFromInt(ptr);
                    const prop_len = @byteSwap(prop_header.len);
                    ptr += 8 + prop_len;
                    ptr = align4(ptr);
                },
                .Nop => {},
                .StructEnd => {
                    break;
                },
            }
        }
    }
};

inline fn parse_memoy_node(fdt_header: *const FdtHeader, addr: u64) usize {
    uart.write("Scanning memory node...\n");
    const fdt_addr: u64 = @intFromPtr(fdt_header);
    var ptr: usize = addr;
    while (true) {
        const token_raw = @byteSwap(@as(*u32, @ptrFromInt(ptr)).*);
        const token: FdtToken = @enumFromInt(token_raw);
        ptr += 4;
        switch (token) {
            .BeginNode => {
                const name_ptr: [*]u8 = @ptrFromInt(ptr);
                var len: usize = 0;
                while (name_ptr[len] != 0) {
                    len += 1;
                }
                ptr += len + 1;
                ptr = align4(ptr);
                if (!std.mem.startsWith(u8, name_ptr[0..len], "memory@")) {
                    break;
                }
            },
            .EndNode => {
                break;
            },
            .Prop => {
                const prop_header: *const PropHeader = @ptrFromInt(ptr);
                const prop_name_ptr: [*]const u8 = @ptrFromInt(fdt_addr + @byteSwap(fdt_header.off_dt_strings) + @byteSwap(prop_header.nameoff));
                const prop_len = @byteSwap(prop_header.len);
                var len: usize = 0;
                while (prop_name_ptr[len] != 0) {
                    len += 1;
                }
                if (len > 0) {
                    const prop_name = prop_name_ptr[0..len];
                    if (std.mem.eql(u8, prop_name, "reg")) {
                        const reg_data = @as([*]const u32, @ptrFromInt(ptr + 8));
                        const total_words = @byteSwap(prop_header.len) / 4;
                        const words_per_entry = Fdt.root.address_cells + Fdt.root.size_cells;
                        const entry_count = total_words / words_per_entry;
                        var i: usize = 0;
                        var word_index: usize = 0;
                        while (i < entry_count) : (i += 1) {
                            const base_addr = read_cells(reg_data, word_index, Fdt.root.address_cells);
                            word_index += Fdt.root.address_cells;
                            const size = read_cells(reg_data, word_index, Fdt.root.size_cells);
                            word_index += Fdt.root.size_cells;
                            Fdt.machine_memory = .{ .base = base_addr, .size = size };
                        }
                    }
                }
                ptr += 8 + prop_len;
                ptr = align4(ptr);
            },
            .Nop => {},
            .StructEnd => {
                ptr -= 4;
                break;
            },
        }
    }
    return ptr;
}

inline fn parse_root_node(fdt_header: *const FdtHeader, address: u64) u64 {
    uart.write("Scanning root node...\n");
    var ptr: u64 = address;
    const fdt_addr: u64 = @intFromPtr(fdt_header);
    while (true) {
        const token_raw = @byteSwap(@as(*u32, @ptrFromInt(ptr)).*);
        const token: FdtToken = @enumFromInt(token_raw);
        ptr += 4;
        switch (token) {
            .BeginNode => {
                ptr -= 4;
                break;
            },
            .EndNode => {
                break;
            },
            .Prop => {
                const prop_header: *const PropHeader = @ptrFromInt(ptr);
                const prop_len = @byteSwap(prop_header.len);
                const prop_name_off = @byteSwap(prop_header.nameoff);
                const prop_name_ptr: [*]const u8 = @ptrFromInt(prop_name_off + fdt_addr + @byteSwap(fdt_header.off_dt_strings));
                var name_len: usize = 0;
                while (prop_name_ptr[name_len] != 0) {
                    name_len += 1;
                }
                if (std.mem.eql(u8, prop_name_ptr[0..name_len], "#size-cells")) {
                    const prop: *const u32 = @ptrFromInt(ptr + 8);
                    Fdt.root.size_cells = @byteSwap(@constCast(prop).*);
                }
                if (std.mem.eql(u8, prop_name_ptr[0..name_len], "#address-cells")) {
                    const prop: *const u32 = @ptrFromInt(ptr + 8);
                    Fdt.root.address_cells = @byteSwap(@constCast(prop).*);
                }
                ptr += 8 + prop_len;
                ptr = align4(ptr);
            },
            .Nop => {},
            .StructEnd => {
                ptr -= 4;
                break;
            },
        }
    }
    return ptr;
}

inline fn parse_virtio_node(fdt_header: *const FdtHeader, addr: u64) u64 {
    var ptr = addr;
    const fdt_addr: u64 = @intFromPtr(fdt_header);
    while (true) {
        const token_raw = @byteSwap(@as(*u32, @ptrFromInt(ptr)).*);
        const token: FdtToken = @enumFromInt(token_raw);
        ptr += 4;
        switch (token) {
            .BeginNode => {
                ptr -= 4;
                break;
            },
            .EndNode => {
                ptr -= 4;
                break;
            },
            .Prop => {
                const prop_header: *const PropHeader = @ptrFromInt(ptr);
                const prop_len = @byteSwap(prop_header.len);
                const prop_name_off = @byteSwap(prop_header.nameoff);
                const prop_name_ptr: [*]const u8 = @ptrFromInt(prop_name_off + fdt_addr + @byteSwap(fdt_header.off_dt_strings));
                var name_len: usize = 0;
                while (prop_name_ptr[name_len] != 0) {
                    name_len += 1;
                }
                const name_slice = prop_name_ptr[0..name_len];
                if (std.mem.eql(u8, name_slice, "reg")) {
                    const reg_data: [*]const u32 = @ptrFromInt(ptr + @sizeOf(PropHeader));
                    const base_addr = read_cells(reg_data, 0, Fdt.root.address_cells);
                    const size = read_cells(reg_data, Fdt.root.address_cells, Fdt.root.size_cells);
                    uart.printf("VirtIO Slot found -> base: 0x{x}, size: 0x{x}\n", .{ base_addr, size });
                    // virtio.register_slot(base_addr, size);
                }

                ptr += 8 + prop_len;
                ptr = align4(ptr);
            },
            .StructEnd => {
                ptr -= 4;
                break;
            },
            .Nop => {},
        }
    }
    return ptr;
}

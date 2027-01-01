const std = @import("std");
const mem = @import("./memory.zig");
const uart = @import("./uart.zig");

extern fn load_page_table(l0: u64) callconv(.c) void;
var vmap_offset: usize = 0;

inline fn physToVirt(phys_addr: usize) usize {
    return phys_addr + vmap_offset;
}

inline fn get_l0_index(addr: usize) usize {
    return (addr >> 39) & 0x1FF;
}
inline fn get_l1_index(addr: usize) usize {
    return (addr >> 30) & 0x1FF;
}
inline fn get_l2_index(addr: usize) usize {
    return (addr >> 21) & 0x1FF;
}
inline fn get_l3_index(addr: usize) usize {
    return (addr >> 12) & 0x1FF;
}

const PageTable = extern struct {
    entries: [512]u64 align(4096),
    pub fn clear(self: *PageTable) void {
        @memset(&self.entries, 0);
    }
};

pub const PagingErrors = error{
    OutOfMemory,
};

fn allocPageTable() PagingErrors!usize {
    const phys_ptr = mem.Buddy.allocPages(0) orelse return error.OutOfMemory;

    const virt_ptr = physToVirt(phys_ptr);
    var page_table: *PageTable = @ptrFromInt(virt_ptr);
    page_table.clear();

    return phys_ptr;
}

pub const Flags = struct {
    const PTE_VALID: u64 = 1 << 0;
    const PTE_PAGE: u64 = 1 << 1;
    const PTE_TABLE: u64 = 1 << 1;
    const PTE_BLOCK: u64 = 0;
    const PTE_AF: u64 = 1 << 10;

    pub const ATTR_DEVICE: u64 = 0 << 2;
    pub const ATTR_NORMAL: u64 = 1 << 2;
    pub const INNER_SHAREABLE: u64 = 3 << 8;
    pub const AP_RW_EL1: u64 = 0b00 << 6;
    pub const AP_RO_EL1: u64 = 0b10 << 6;
    pub const AP_RW_EL0: u64 = 0b01 << 6;
    pub const AP_RO_EL0: u64 = 0b11 << 6;

    pub const UXN: u64 = 1 << 54; // User Execute Never
    pub const PXN: u64 = 1 << 53; // Privileged Execute Never

    pub const PAGE_MMIO: u64 = ATTR_DEVICE | AP_RW_EL1 | PXN | UXN;
    pub const PAGE_KERNEL_CODE: u64 = Flags.ATTR_NORMAL | Flags.INNER_SHAREABLE | Flags.AP_RW_EL1 | Flags.UXN;
};

fn getNextTable(entry_ptr: *u64) PagingErrors!*PageTable {
    if ((entry_ptr.* & Flags.PTE_VALID) == 0) {
        const new_table_phys = try allocPageTable();
        entry_ptr.* = new_table_phys | Flags.PTE_VALID | Flags.PTE_TABLE | Flags.PTE_AF;
    }

    const p_addr = entry_ptr.* & 0x0000FFFFFFFFF000;
    const v_addr = physToVirt(p_addr);
    return @as(*PageTable, @ptrFromInt(v_addr));
}

pub fn initPageDirectory(page_addr_phys: usize) void {
    const v_addr = physToVirt(page_addr_phys);
    const table = @as(*PageTable, @ptrFromInt(v_addr));
    table.clear();
}

/// dsb ishst waits for the new entry to reach memory, so the MMU can see it.
/// isb makes the next instructions use the new mapping.
pub fn mapPage(table_addr_phys: u64, v_addr: usize, p_addr: usize, flags: usize) PagingErrors!void {
    const idx_l0 = get_l0_index(v_addr);
    const idx_l1 = get_l1_index(v_addr);
    const idx_l2 = get_l2_index(v_addr);
    const idx_l3 = get_l3_index(v_addr);

    const l0_virt = physToVirt(table_addr_phys);
    const l0 = @as(*PageTable, @ptrFromInt(l0_virt));

    const l1 = try getNextTable(&l0.entries[idx_l0]);
    const l2 = try getNextTable(&l1.entries[idx_l1]);
    const l3 = try getNextTable(&l2.entries[idx_l2]);

    if ((l3.entries[idx_l3] & Flags.PTE_VALID) != 0) return;

    l3.entries[idx_l3] = p_addr | Flags.PTE_VALID | Flags.PTE_PAGE | Flags.PTE_AF | flags;
    asm volatile (
        \\ dsb ishst
        \\ isb
        ::: .{ .memory = true });
}

pub fn setVmapOffset(offset: usize) void {
    vmap_offset = offset;
}

/// Same as mapPage: dsb ishst + isb publish the new entry to the MMU.
pub fn map2MbRegion(table_addr_phys: u64, v_addr: usize, p_addr: usize, flags: usize) !void {
    const idx_l0 = get_l0_index(v_addr);
    const idx_l1 = get_l1_index(v_addr);
    const idx_l2 = get_l2_index(v_addr);

    const l0_virt = physToVirt(table_addr_phys);
    const l0 = @as(*PageTable, @ptrFromInt(l0_virt));
    const l1 = try getNextTable(&l0.entries[idx_l0]);
    const l2 = try getNextTable(&l1.entries[idx_l1]);

    l2.entries[idx_l2] = p_addr | Flags.PTE_VALID | Flags.PTE_BLOCK | Flags.PTE_AF | flags;
    asm volatile (
        \\ dsb ishst
        \\ isb
        ::: .{ .memory = true });
}

pub fn enable(table: u64) void {
    load_page_table(table);
}

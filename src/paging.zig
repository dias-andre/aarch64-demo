const uart = @import("./uart.zig");
const mem = @import("./memory.zig");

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

fn alloc_page_table() *PageTable {
    const ptr = mem.BuddyAllocator.alloc_pages(0) orelse @panic("OOM: Failed to allocate memory to Page Table!");
    var page_table: *PageTable = @ptrFromInt(ptr);
    page_table.clear();
    return page_table;
}

pub const Flags = struct {
    const PTE_VALID: u64 = 1 << 0;
    const PTE_PAGE: u64 = 1 << 1;
    const PTE_TABLE: u64 = 1 << 1;
    const PTE_BLOCK: u64 = 0 << 1;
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

fn get_next_table(entry_ptr: *u64) *PageTable {
    if ((entry_ptr.* & Flags.PTE_VALID) == 0) {
        const new_table_ptr = alloc_page_table();
        entry_ptr.* = @intFromPtr(new_table_ptr) | Flags.PTE_VALID | Flags.PTE_TABLE;
    }
    const p_addr = entry_ptr.* & 0x0000FFFFFFFFF000;
    return @as(*PageTable, @ptrFromInt(p_addr));
}

pub fn init_page_directory(page_addr: usize) void {
    const table = @as(*PageTable, @ptrFromInt(page_addr));
    table.clear();
}

pub fn map_page(table_addr: u64, v_addr: usize, p_addr: usize, flags: usize) void {
    const idx_l0 = get_l0_index(v_addr);
    const idx_l1 = get_l1_index(v_addr);
    const idx_l2 = get_l2_index(v_addr);
    const idx_l3 = get_l3_index(v_addr);

    const l0 = @as(*PageTable, @ptrFromInt(table_addr));
    const l1 = get_next_table(&l0.entries[idx_l0]);
    const l2 = get_next_table(&l1.entries[idx_l1]);
    const l3 = get_next_table(&l2.entries[idx_l2]);

    if ((l3.entries[idx_l3] & Flags.PTE_VALID) != 0) return;

    l3.entries[idx_l3] = p_addr | Flags.PTE_VALID | Flags.PTE_PAGE | Flags.PTE_AF | flags;
}

pub fn map_2mb_region(table_addr: u64, v_addr: usize, p_addr: usize, flags: usize) void {
    const idx_l0 = get_l0_index(v_addr);
    const idx_l1 = get_l1_index(v_addr);
    const idx_l2 = get_l2_index(v_addr);

    const l0 = @as(*PageTable, @ptrFromInt(table_addr));
    const l1 = get_next_table(&l0.entries[idx_l0]);
    const l2 = get_next_table(&l1.entries[idx_l1]);
    l2.entries[idx_l2] = p_addr | Flags.PTE_VALID | Flags.PTE_BLOCK | Flags.PTE_AF | flags;
}

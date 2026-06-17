const std = @import("std");
const paging = @import("./paging.zig");
const uart = @import("./uart.zig");

pub const PAGE_SIZE: u64 = 4096;
const MAX_ORDER: u64 = 11;

const FreeBlock = extern struct {
    next: ?*FreeBlock,
};

var global_l0: u64 = undefined;
var memory_start: u64 = undefined;
var memory_size: u64 = undefined;

extern const _code_start: u8;
extern const _code_end: u8;

pub inline fn align_up(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return (addr + alignment - 1) & ~(alignment - 1);
}

pub inline fn align_down(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return addr & ~(alignment - 1);
}

extern fn enable_mmu(l0: u64) callconv(.c) void;

pub fn init(ram_base: u64, ram_limit: u64) void {
    memory_start = ram_base;
    memory_size = ram_limit;
    Buddy.init_buddy(memory_start, memory_size);
    test_buddy();
    enable_paging(memory_start, memory_size);
}

pub fn map_page(v_addr: usize, p_addr: u64) void {
    paging.map_page(global_l0, v_addr, p_addr, paging.Flags.PAGE_KERNEL_CODE);
}

fn enable_paging(ram_base: u64, ram_size: u64) void {
    uart.write("Enabling paging...\n");
    const page_l0 = Buddy.alloc_pages(0) orelse @panic("OOM: Failed to allocate L0!");
    paging.init_page_directory(page_l0);
    global_l0 = page_l0;
    uart.printf(" Global page directory (L0) initialized at: 0x{x}\n", .{global_l0});
    const ram_end = ram_base + ram_size;
    var current_addr = ram_base;
    uart.printf(" Starting Linear RAM Mapping up to: 0x{x}\n", .{ram_end});
    while (current_addr < ram_end) : (current_addr += 0x200000) {
        paging.map_2mb_region(global_l0, current_addr, current_addr, paging.Flags.PAGE_KERNEL_CODE);
    }
    paging.map_page(global_l0, align_down(uart.UART_BASE, PAGE_SIZE), align_down(uart.UART_BASE, PAGE_SIZE), paging.Flags.PAGE_MMIO);
    uart.write(" Linear mapping complete\n");
    uart.write(" Enabling MMU...\n");
    enable_mmu(global_l0);
    uart.write(" MMU enabled!\n");
    uart.write("Paging enabled!\n");
}

pub inline fn page_dir() u64 {
    return global_l0;
}

pub const Buddy = struct {
    var free_lists: [MAX_ORDER]?*FreeBlock = .{null} ** MAX_ORDER;
    fn init_buddy(ram_base: u64, ram_size: u64) void {
        uart.write("Initializing Buddy Allocator...\n");
        const code_end_addr = @intFromPtr(&_code_end);

        const max_block_size = PAGE_SIZE * (1 << (MAX_ORDER - 1));
        var current_addr = align_up(code_end_addr, max_block_size);
        const ram_end = ram_base + ram_size;

        var created_blocks: usize = 0;
        while (current_addr + max_block_size <= ram_end) {
            const block = @as(*FreeBlock, @ptrFromInt(current_addr));
            block.next = free_lists[MAX_ORDER - 1];
            free_lists[MAX_ORDER - 1] = block;
            current_addr += max_block_size;
            created_blocks += 1;
        }
        uart.printf("- {d} blocks of 4MB created.\n", .{created_blocks});
    }

    pub fn alloc_pages(order: usize) ?usize {
        if (order >= MAX_ORDER) return null;
        var current_order = order;
        while (current_order < MAX_ORDER) {
            if (free_lists[current_order]) |block| {
                free_lists[current_order] = block.next;
                const block_addr = @intFromPtr(block);
                while (current_order > order) {
                    current_order -= 1;
                    const split_size = PAGE_SIZE * (@as(usize, 1) << @intCast(current_order));
                    const buddy_addr = block_addr + split_size;
                    const buddy_block: *FreeBlock = @ptrFromInt(buddy_addr);
                    buddy_block.next = free_lists[current_order];
                    free_lists[current_order] = buddy_block;
                }
                return block_addr;
            }
            current_order += 1;
        }
        return null;
    }

    pub fn free_pages(address: usize, order: usize) void {
        if (order >= MAX_ORDER) return;
        var current_addr = address;
        var current_order = order;
        while (current_order < MAX_ORDER - 1) {
            const block_size = PAGE_SIZE * (@as(usize, 1) << @intCast(current_order));
            const buddy_addr = current_addr ^ block_size;
            var prev_ptr: ?*FreeBlock = null;
            var curr_ptr = free_lists[current_order];
            var found_buddy = false;
            while (curr_ptr) |node| {
                const node_addr = @intFromPtr(node);
                if (node_addr == buddy_addr) {
                    if (prev_ptr) |prev| {
                        prev.next = node.next;
                    } else {
                        free_lists[current_order] = node.next;
                    }
                    found_buddy = true;
                    break;
                }
                prev_ptr = node;
                curr_ptr = node.next;
            }
            if (!found_buddy) {
                break;
            }

            if (buddy_addr < current_addr) {
                current_addr = buddy_addr;
            }
            current_order += 1;
        }
        const final_block = @as(*FreeBlock, @ptrFromInt(current_addr));
        final_block.next = free_lists[current_order];
        free_lists[current_order] = final_block;
    }
};

fn test_buddy() void {
    uart.write("Testing Buddy Allocator...\n");
    const ptr_a = Buddy.alloc_pages(0) orelse @panic("OOM: Failed to get page of order 0 (4kb)");
    const ptr_b = Buddy.alloc_pages(1) orelse @panic("OOM: Failed to get page of order 1 (8kb)");
    uart.printf(" Page with order 0 (4KB) 0x{x}, Page with order 1 (KB) 0x{x}\n", .{ ptr_a, ptr_b });
    const my_array: [*]u8 = @ptrFromInt(ptr_a);
    my_array[0] = 0xAA;
    Buddy.free_pages(ptr_a, 0);
    Buddy.free_pages(ptr_b, 1);
    uart.write("Test complete!\n");
}

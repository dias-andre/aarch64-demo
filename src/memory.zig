const uart = @import("./uart.zig");

pub const PAGE_SIZE: u64 = 4096;
const MAX_ORDER: u64 = 11;

const FreeBlock = extern struct {
    next: ?*FreeBlock,
};

extern const _code_end: u8;

pub inline fn alignUp(addr: usize, alignment: usize) usize {
    return (addr + alignment - 1) & ~(alignment - 1);
}

pub const BuddyAllocator = struct {
    var free_lists: [MAX_ORDER]?*FreeBlock = .{null} ** MAX_ORDER;
    pub fn init_buddy(ram_base: u64, ram_size: u64) void {
        uart.write("Initializing Buddy Allocator...\n");
        const code_end_addr = @intFromPtr(&_code_end);

        const max_block_size = PAGE_SIZE * (1 << (MAX_ORDER - 1));
        var current_addr = alignUp(code_end_addr, max_block_size);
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

pub fn test_buddy() void {
    uart.write("Testing Buddy Allocator...\n");
    const ptr_a = BuddyAllocator.alloc_pages(0) orelse @panic("OOM: Failed to get page of order 0 (4kb)");
    const ptr_b = BuddyAllocator.alloc_pages(1) orelse @panic("OOM: Failed to get page of order 1 (8kb)");
    uart.printf("Page of order 0 (4k) 0x{x}, Page of order (1) 0x{x}\n", .{ ptr_a, ptr_b });
    const my_array: [*]u8 = @ptrFromInt(ptr_a);
    my_array[0] = 0xAA;
    BuddyAllocator.free_pages(ptr_a, 0);
    BuddyAllocator.free_pages(ptr_b, 1);
    uart.write("Test complete!\n");
}

const std = @import("std");
const uart = @import("./uart.zig");
const dt = @import("./device_tree.zig");
const paging = @import("./paging.zig");

extern const _kernel_vma_start: u8;
extern const _kernel_vma_end: u8;

pub const PAGE_SIZE: u64 = 4096;
pub const KERNEL_OFFSET: usize = 0xFFFFFFFF80000000;
pub const HF_OFFSET: usize = 0xFFFF800000000000;

const FreeBlock = extern struct {
    next: ?*FreeBlock,
};

var global_l0: u64 = undefined;
var memory_start: u64 = undefined;
var memory_size: u64 = undefined;

var v_kernel_start: usize = undefined;
var v_kernel_end: usize = undefined;
var p_kernel_start: u64 = undefined;
var p_kernel_end: u64 = undefined;

pub inline fn align_up(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return (addr + alignment - 1) & ~(alignment - 1);
}

pub inline fn align_down(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return addr & ~(alignment - 1);
}

pub inline fn page_dir() u64 {
    return global_l0;
}

pub inline fn phys_to_virt(addr: u64) usize {
    return addr + HF_OFFSET;
}

pub inline fn virt_to_phys(addr: usize) u64 {
    return addr - HF_OFFSET;
}

pub fn translate_v(vaddr: usize) u64 {
    var par_value: usize = 0;
    asm volatile (
        \\ at s1e1r, %[v]
        \\ isb
        \\ mrs %[p], par_el1
        : [p] "=r" (par_value),
        : [v] "r" (vaddr),
    );

    if ((par_value & 1) != 0) @panic("Translation failed!");
    const phys_base = par_value & 0x0000FFFFFFFFF000;
    const page_offset = vaddr & 0xFFF;
    return phys_base | page_offset;
}

pub fn init() void {
    uart.write("Initializing kernel memory...\n");
    const machine_memory = dt.Fdt.get_memory_info();
    memory_start = machine_memory.base;
    memory_size = machine_memory.size;
    v_kernel_start = @intFromPtr(&_kernel_vma_start);
    v_kernel_end = @intFromPtr(&_kernel_vma_end);
    const size = v_kernel_end - v_kernel_start;
    p_kernel_start = translate_v(v_kernel_start);
    p_kernel_end = p_kernel_start + size;
    StaticLowMemoryZones.register_zone(.{ .base = p_kernel_start, .size = size });
    uart.printf(" Kernel physical range: 0x{x} -> 0x{x}\n", .{ p_kernel_start, p_kernel_end });
    uart.printf(" Kernel virtual range: 0x{x} -> 0x{x}\n", .{ v_kernel_start, v_kernel_end });
    uart.printf(" Kernel size: {d}KB\n", .{size / 1024});
    uart.write(" Initializing kernel Buddy allocator...\n");

    Buddy.init(memory_start, memory_size);
    uart.write(" Kernel buddy initialized!\n");
    enable_paging();
    uart.write("Kernel memory initialized!\n");
}

pub fn update_pointers() void {
    const old_dtb = dt.Fdt.get_ptr();
    dt.Fdt.update_header(phys_to_virt(old_dtb));
    uart.write("All pointers updated! Using virtual addresses...\n");
}

fn enable_paging() void {
    uart.write("Enabling kernel paging...\n");
    const page_l0 = Buddy.alloc_pages(0) orelse @panic("OOM: Failed to allocate L0!");
    paging.init_page_directory(page_l0);
    global_l0 = page_l0;
    uart.printf(" Global page directory (L0) initialized at: 0x{x}\n", .{global_l0});
    {
        const ram_end = memory_start + memory_size;
        var current_addr = memory_start;
        uart.printf(" Starting Linear RAM Mapping up to: 0x{x}\n", .{ram_end});
        while (current_addr < ram_end) : (current_addr += 0x200000) {
            paging.map_2mb_region(global_l0, phys_to_virt(current_addr), current_addr, paging.Flags.PAGE_KERNEL_CODE) catch @panic("Out of memory while mapping machine memory!");
        }
        uart.write(" Linear mapping complete\n");
    }
    {
        uart.write(" Start mapping kernel code...\n");
        const aligned_limit = align_up(v_kernel_end, PAGE_SIZE);
        var offset: usize = 0;
        while ((v_kernel_start + offset) < aligned_limit) : (offset += 4096) {
            paging.map_page(global_l0, v_kernel_start + offset, p_kernel_start + offset, paging.Flags.PAGE_KERNEL_CODE) catch @panic("OOM while mapping kernel code...");
        }
        uart.write(" Kernel code mapped!\n");
    }

    paging.map_page(global_l0, uart.UART_VIRT, align_down(uart.UART_PHYS, PAGE_SIZE), paging.Flags.PAGE_MMIO) catch @panic("Failed to map UART to virtual address");
    uart.printf(" Translate UART address: 0x{x} to 0x{x}\n", .{ uart.UART_PHYS, uart.UART_VIRT });
    uart.write(" Loading kernel page directory...\n");
    paging.enable(global_l0);
    paging.set_vmap_offset(HF_OFFSET);
    uart.set_base(uart.UART_VIRT);
    uart.write(" Ok!\n");
    uart.write("Kernel paging enabled!\n");
}

pub const StaticLowMemoryZones = struct {
    const Zone = struct { base: usize, size: usize };
    var registered_zones: [100]Zone = undefined;
    var zone_count: usize = 0;

    pub fn register_zone(new_zone: Zone) void {
        if (zone_count >= 100) @panic("Low memory zones reached limit!");
        registered_zones[zone_count] = new_zone;
        zone_count += 1;
    }

    pub fn has_zone_in_range(addr: usize) bool {
        for (0..zone_count) |idx| {
            const zone = &registered_zones[idx];
            if (addr >= zone.base and addr < (zone.base + zone.size)) return true;
        }
        return false;
    }
};

pub const Buddy = struct {
    const MAX_ORDER: u64 = 11;
    var block_list: [MAX_ORDER]?*FreeBlock = .{null} ** MAX_ORDER;

    fn init(ram_base: u64, ram_size: u64) void {
        const code_end_addr = p_kernel_end;

        const max_block_size = PAGE_SIZE * (1 << (MAX_ORDER - 1));
        var current_addr = align_up(code_end_addr, max_block_size);
        const ram_end = ram_base + ram_size;

        while (current_addr < ram_end) : (current_addr += PAGE_SIZE) {
            if (StaticLowMemoryZones.has_zone_in_range(current_addr)) {
                continue;
            }
            free_pages(current_addr, 0);
        }
    }

    pub fn alloc_pages(order: usize) ?usize {
        if (order >= MAX_ORDER) return null;
        var current_order = order;
        while (current_order < MAX_ORDER) {
            if (block_list[current_order]) |block| {
                block_list[current_order] = block.next;
                const block_addr = @intFromPtr(block);
                while (current_order > order) {
                    current_order -= 1;
                    const split_size = PAGE_SIZE * (@as(usize, 1) << @intCast(current_order));
                    const buddy_addr = block_addr + split_size;
                    const buddy_block: *FreeBlock = @ptrFromInt(buddy_addr);
                    buddy_block.next = block_list[current_order];
                    block_list[current_order] = buddy_block;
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
            var curr_ptr = block_list[current_order];
            var found_buddy = false;
            while (curr_ptr) |node| {
                const node_addr = @intFromPtr(node);
                if (node_addr == buddy_addr) {
                    if (prev_ptr) |prev| {
                        prev.next = node.next;
                    } else {
                        block_list[current_order] = node.next;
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
        final_block.next = block_list[current_order];
        block_list[current_order] = final_block;
    }

    fn reserve_page(target_page: u64) void {
        var found_order: usize = 0;
        var found_block_addr: usize = 0;
        var found = false;

        var order: usize = 0;

        while (order < MAX_ORDER) : (order += 1) {
            var prev_ptr: ?*FreeBlock = null;
            var curr_ptr = block_list[order];
            const block_size = PAGE_SIZE * (@as(usize, 1) << @intCast(order));

            while (curr_ptr) |node| {
                const node_addr = @intFromPtr(node);
                if (target_page >= node_addr and target_page < node_addr + block_size) {
                    if (prev_ptr) |prev| {
                        prev.next = node.next;
                    } else {
                        block_list[order] = node.next;
                    }
                    found_block_addr = node_addr;
                    found_order = order;
                    found = true;
                    break;
                }
                prev_ptr = node;
                curr_ptr = node.next;
            }
            if (found) break;
        }
        if (!found) return;

        var current_addr = found_block_addr;
        var current_order = found_order;

        while (current_order > 0) {
            current_order -= 1;
            const split_size = PAGE_SIZE * (@as(usize, 1) << @intCast(current_order));
            const left_addr = current_addr;
            const right_addr = current_addr + split_size;

            if (target_page < right_addr) {
                const right_block = @as(*FreeBlock, @ptrFromInt(right_addr));
                right_block.next = block_list[current_order];
                block_list[current_order] = right_block;
            } else {
                const left_block = @as(*FreeBlock, @ptrFromInt(left_addr));
                left_block.next = block_list[current_order];
                block_list[current_order] = left_block;
                current_addr = right_addr;
            }
        }
    }

    pub fn reserve(start: usize, size: usize) void {
        const align_start = (start / PAGE_SIZE) * PAGE_SIZE;
        const align_end = ((start + size + PAGE_SIZE - 1) / PAGE_SIZE) * PAGE_SIZE;

        var current_page = align_start;
        while (current_page < align_end) : (current_page += PAGE_SIZE) {
            reserve_page(current_page);
        }
    }

    pub fn bytes_to_order(size: u64) u8 {
        const required_pages = (size + PAGE_SIZE - 1) / PAGE_SIZE;
        if (required_pages == 0) return 0;

        var order: u6 = 0;
        while ((@as(usize, 1) << order) < required_pages) {
            order += 1;
        }

        return order;
    }

    fn alloc(ctx: *anyopaque, len: usize, ptr_align: u8, ret_addr: usize) ?[*]u8 {
        _ = ctx;
        _ = ptr_align;
        _ = ret_addr;

        const order = bytes_to_order(len);
        const phys_addr = Buddy.alloc_pages(order) orelse return null;
        const virt_addr = phys_to_virt(phys_addr);
        return @ptrFromInt(virt_addr);
    }

    fn free(ctx: *anyopaque, buf: []u8, buf_align: u8, ret_addr: usize) void {
        _ = ctx;
        _ = buf_align;
        _ = ret_addr;

        const order = bytes_to_order(buf.len);

        const virt_addr = @intFromPtr(buf.ptr);
        const phys_addr = virt_to_phys(virt_addr);

        Buddy.free_pages(phys_addr, order);
    }

    fn resize(ctx: *anyopaque, buf: []u8, buf_align: u8, new_len: usize, ret_addr: usize) bool {
        _ = ctx;
        _ = buf;
        _ = buf_align;
        _ = new_len;
        _ = ret_addr;
        return false;
    }

    pub fn allocator() std.mem.Allocator {
        return .{
            .vtable = &.{
                .alloc = alloc,
                .resize = resize,
                .free = free,
            },
        };
    }
};

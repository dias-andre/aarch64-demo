const std = @import("std");
const uart = @import("./uart.zig");
const dt = @import("./device_tree.zig");
const paging = @import("./paging.zig");
const common = @import("./common.zig");

extern const _kernel_vma_start: u8;
extern const _kernel_vma_end: u8;

pub const PAGE_SIZE: u64 = 4096;
pub const KERNEL_OFFSET: usize = 0xFFFFFFFF80000000;
pub const HF_OFFSET: usize = 0xFFFF800000000000;

var memory_start: u64 = undefined;
var memory_size: u64 = undefined;

var v_kernel_start: usize = undefined;
var v_kernel_end: usize = undefined;
var p_kernel_start: u64 = undefined;
var p_kernel_end: u64 = undefined;

var global_l0: u64 = undefined;
var heap_state: HeapAllocator = undefined;

pub inline fn alignUp(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return (addr + alignment - 1) & ~(alignment - 1);
}

pub inline fn alignDown(addr: usize, alignment: usize) usize {
    std.debug.assert((alignment & (alignment - 1)) == 0);
    return addr & ~(alignment - 1);
}

pub inline fn page_dir() u64 {
    return global_l0;
}

pub inline fn physToVirt(addr: u64) usize {
    return addr + HF_OFFSET;
}

pub inline fn virtToPhys(addr: usize) u64 {
    return addr - HF_OFFSET;
}

pub inline fn heapAllocator() std.mem.Allocator {
    return heap_state.allocator();
}

/// Asks the MMU to translate an address. The isb makes sure the answer
/// is ready in PAR_EL1 before we read it.
pub fn translateV(vaddr: usize) u64 {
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
    p_kernel_start = translateV(v_kernel_start);
    p_kernel_end = p_kernel_start + size;
    StaticLowMemoryZones.registerZone(.{ .base = p_kernel_start, .size = size });
    uart.printf(" Kernel physical range: 0x{x} -> 0x{x}\n", .{ p_kernel_start, p_kernel_end });
    uart.printf(" Kernel virtual range: 0x{x} -> 0x{x}\n", .{ v_kernel_start, v_kernel_end });
    uart.printf(" Kernel size: {d}KB\n", .{size / 1024});
    uart.write(" Initializing kernel Buddy allocator...\n");

    Buddy.init(memory_start, memory_size);
    uart.write(" Kernel buddy initialized!\n");
    enablePaging();
    initHeap();
    uart.write("Kernel memory initialized!\n");
}

fn initHeap() void {
    uart.write("Initializing kernel heap...\n");
    const heap_start = alignUp(v_kernel_end, PAGE_SIZE) + PAGE_SIZE;
    heap_state = HeapAllocator.init(heap_start, PAGE_SIZE, global_l0, paging.Flags.PAGE_KERNEL_CODE) catch @panic("Failed to initialize kernel heap.");
    const allocator = heap_state.allocator();
    uart.write(" Testing heap allocator...\n");
    const block = allocator.alloc(u8, 128) catch @panic("Heap allocation failed!");
    block[0] = 'A';
    block[1] = 'B';
    uart.printf(" 0x{x} = {s}\n", .{ @as(u64, @intFromPtr(block.ptr)), block[0..2] });
    allocator.free(block);
    uart.write("Heap initialized!\n");
}

pub fn updatePointers() void {
    const old_dtb = dt.Fdt.get_ptr();
    dt.Fdt.update_header(physToVirt(old_dtb));
    uart.write("All pointers updated! Using virtual addresses...\n");
}

fn enablePaging() void {
    uart.write("Enabling kernel paging...\n");
    const page_l0 = Buddy.allocPages(0) orelse @panic("OOM: Failed to allocate L0!");
    paging.initPageDirectory(page_l0);
    global_l0 = page_l0;
    uart.printf(" Global page directory (L0) initialized at: 0x{x}\n", .{global_l0});
    {
        const ram_end = memory_start + memory_size;
        var current_addr = memory_start;
        uart.printf(" Starting Linear RAM Mapping up to: 0x{x}\n", .{ram_end});
        while (current_addr < ram_end) : (current_addr += 0x200000) {
            paging.map2MbRegion(global_l0, physToVirt(current_addr), current_addr, paging.Flags.PAGE_KERNEL_CODE) catch @panic("Out of memory while mapping machine memory!");
        }
        uart.write(" Linear mapping complete\n");
    }
    {
        uart.write(" Start mapping kernel code...\n");
        const aligned_limit = alignUp(v_kernel_end, PAGE_SIZE);
        var offset: usize = 0;
        while ((v_kernel_start + offset) < aligned_limit) : (offset += 4096) {
            paging.mapPage(global_l0, v_kernel_start + offset, p_kernel_start + offset, paging.Flags.PAGE_KERNEL_CODE) catch @panic("OOM while mapping kernel code...");
        }
        uart.write(" Kernel code mapped!\n");
    }

    paging.mapPage(global_l0, uart.UART_VIRT, alignDown(uart.UART_PHYS, PAGE_SIZE), paging.Flags.PAGE_MMIO) catch @panic("Failed to map UART to virtual address");
    uart.printf(" Translate UART address: 0x{x} to 0x{x}\n", .{ uart.UART_PHYS, uart.UART_VIRT });
    uart.write(" Loading kernel page directory...\n");
    paging.enable(global_l0);
    paging.setVmapOffset(HF_OFFSET);
    uart.setBase(uart.UART_VIRT);
    uart.write(" Ok!\n");
    uart.write("Kernel paging enabled!\n");
}

pub const StaticLowMemoryZones = struct {
    const Zone = struct { base: usize, size: usize };
    var registered_zones: [100]Zone = undefined;
    var zone_count: usize = 0;

    pub fn registerZone(new_zone: Zone) void {
        if (zone_count >= 100) @panic("Low memory zones reached limit!");
        registered_zones[zone_count] = new_zone;
        zone_count += 1;
    }

    pub fn hasZoneInRange(addr: usize) bool {
        for (0..zone_count) |idx| {
            const zone = &registered_zones[idx];
            if (addr < zone.base + zone.size and addr + PAGE_SIZE > zone.base) return true;
        }
        return false;
    }
    // pub fn hasZoneInRange(addr: usize) bool {
    //     for (0..zone_count) |idx| {
    //         const zone = &registered_zones[idx];
    //         if (addr >= zone.base and addr < (zone.base + zone.size)) return true;
    //     }
    //     return false;
    // }
};

pub const Buddy = struct {
    const FreeBlock = extern struct {
        next: ?*FreeBlock,
    };

    const MAX_ORDER: u64 = 11;
    var block_list: [MAX_ORDER]?*FreeBlock = .{null} ** MAX_ORDER;

    fn init(ram_base: u64, ram_size: u64) void {
        const code_end_addr = p_kernel_end;

        const max_block_size = PAGE_SIZE * (1 << (MAX_ORDER - 1));
        var current_addr = alignUp(code_end_addr, max_block_size);
        const ram_end = ram_base + ram_size;

        while (current_addr < ram_end) : (current_addr += PAGE_SIZE) {
            if (StaticLowMemoryZones.hasZoneInRange(current_addr)) {
                continue;
            }
            freePages(current_addr, 0);
        }
    }

    pub fn allocPages(order: usize) ?usize {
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

    pub fn freePages(address: usize, order: usize) void {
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

    pub fn allocPool(order: usize) ?usize {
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
                const size_in_bytes = PAGE_SIZE * (@as(usize, 1) << @intCast(order));
                const virt_addr = physToVirt(block_addr);
                const ptr = @as([*]u8, @ptrFromInt(virt_addr));
                return ptr[0..size_in_bytes];
            }
            current_order += 1;
        }
        return null;
    }

    pub fn freePool(slice: []u8) void {
        const order = bytesToOrder(slice.len);
        const slice_addr = @intFromPtr(slice.ptr);
        const address = virtToPhys(slice_addr);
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

    fn reservePage(target_page: u64) void {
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
            reservePage(current_page);
        }
    }

    pub fn bytesToOrder(size: u64) u8 {
        const required_pages = (size + PAGE_SIZE - 1) / PAGE_SIZE;
        if (required_pages == 0) return 0;

        var order: u6 = 0;
        while ((@as(usize, 1) << order) < required_pages) {
            order += 1;
        }

        return order;
    }

    fn alloc(ctx: *anyopaque, len: usize, ptr_align: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        _ = ctx;
        _ = ptr_align;
        _ = ret_addr;

        const order = bytesToOrder(len);
        const phys_addr = Buddy.allocPages(order) orelse return null;
        const virt_addr = physToVirt(phys_addr);
        return @ptrFromInt(virt_addr);
    }

    fn free(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, ret_addr: usize) void {
        _ = ctx;
        _ = buf_align;
        _ = ret_addr;

        const order = bytesToOrder(buf.len);

        const virt_addr = @intFromPtr(buf.ptr);
        const phys_addr = virtToPhys(virt_addr);

        Buddy.freePages(phys_addr, order);
    }

    fn resize(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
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

const HeapAllocator = struct {
    const BlockHeader = packed struct {
        size: usize,
        next: u64,
        has_next: bool,
        free: bool,
        magic: u32,
    };

    const BlockMagic: u64 = 0xc0ffee;
    const HEADER_SIZE = alignUp(@sizeOf(BlockHeader), 16);

    head: *BlockHeader,
    page_dir: u64,
    end_addr: usize,
    lock: common.Atomic.Spinlock,

    pub fn init(v_start: usize, initial_size: usize, page_table: u64, flags: usize) !HeapAllocator {
        var current_v = v_start;
        const env_virt = v_start + initial_size;
        if (initial_size < PAGE_SIZE or (initial_size % PAGE_SIZE) != 0) @panic("Invalid heap initial size. The heap size must be aligned with the PAGE_SIZE");
        while (current_v < env_virt) : (current_v += PAGE_SIZE) {
            const p_addr = Buddy.allocPages(0) orelse return error.OutOfMemory;
            try paging.mapPage(page_table, current_v, p_addr, flags);
        }

        const first_block: *BlockHeader = @ptrFromInt(v_start);
        first_block.size = initial_size - alignUp(@sizeOf(BlockHeader), 16);
        first_block.next = 0;
        first_block.has_next = false;
        first_block.free = true;
        first_block.magic = BlockMagic;

        return HeapAllocator{
            .head = first_block,
            .page_dir = page_table,
            .end_addr = env_virt,
            .lock = .{},
        };
    }

    fn allocAligned(self: *HeapAllocator, size: usize, alignment: usize) ![*]u8 {
        self.lock.acquire();
        defer self.lock.release();
        if (alignment == 0 or (alignment & (alignment - 1)) != 0) {
            return error.InvalidAlignment;
        }

        var current = self.head;

        while (true) {
            if (current.magic != BlockMagic) return error.InvalidHeapMagic;

            if (current.free) {
                const data_start = @intFromPtr(current) + @sizeOf(BlockHeader);
                const aligned_data = alignUp(data_start, alignment);
                const padding = aligned_data - data_start;
                const total_requested = padding + size;
                const total_size = alignUp(total_requested, 16);

                if (current.size >= total_size) {
                    const space_needed_for_split = total_size + HEADER_SIZE + 16;
                    if (current.size >= space_needed_for_split) {
                        const new_block_addr = @intFromPtr(current) + HEADER_SIZE + total_size;
                        const new_block: *BlockHeader = @ptrFromInt(new_block_addr);
                        new_block.size = current.size - total_size - HEADER_SIZE;
                        new_block.free = true;
                        new_block.next = current.next;
                        new_block.has_next = current.has_next;
                        new_block.magic = BlockMagic;

                        current.size = total_size;
                        current.next = new_block_addr;
                        current.has_next = true;
                    }
                    current.free = false;
                    return @ptrFromInt(aligned_data);
                }
            }

            if (current.has_next) {
                current = @ptrFromInt(current.next);
            } else {
                const new_block = try self.expand();
                current.next = @intFromPtr(new_block);
                current.has_next = true;
                current = new_block;
            }
        }
    }

    fn alloc(self: *HeapAllocator, size: usize) ![*]u8 {
        return try self.allocAligned(size, 16);
    }

    fn free(self: *HeapAllocator, ptr: [*]u8) !void {
        self.lock.acquire();
        defer self.lock.release();
        const addr = @intFromPtr(ptr);
        var search_addr = alignDown(addr - @sizeOf(BlockHeader), 16);
        const min_addr = search_addr -| 64;

        while (search_addr >= min_addr) : (search_addr -= 16) {
            const potential_header: *BlockHeader = @ptrFromInt(search_addr);
            if (potential_header.magic == 0xc0ffee) {
                const header_data_start = search_addr + @sizeOf(BlockHeader);
                const header_data_end = header_data_start + potential_header.size;

                if (addr >= header_data_start and addr < header_data_end) {
                    if (potential_header.free) {
                        return error.DoubleFree;
                    }
                    if (potential_header.has_next) {
                        const next_block: *BlockHeader = @ptrFromInt(potential_header.next);
                        if (next_block.free) {
                            potential_header.size += next_block.size + HEADER_SIZE;
                            potential_header.next = next_block.next;
                            potential_header.has_next = next_block.has_next;
                        }
                    }

                    potential_header.free = true;
                    return;
                }
            }
        }
        return error.InvalidPointer;
    }

    fn expand(self: *HeapAllocator) !*BlockHeader {
        const new_phys = Buddy.allocPages(0) orelse return error.OutOfMemory;
        const new_virt = self.end_addr;

        paging.mapPage(
            self.page_dir,
            new_virt,
            new_phys,
            paging.Flags.PAGE_KERNEL_CODE,
        ) catch return error.OutOfMemory;

        self.end_addr += PAGE_SIZE;
        const new_block: *BlockHeader = @ptrFromInt(new_virt);
        new_block.size = PAGE_SIZE - HEADER_SIZE;
        new_block.next = 0;
        new_block.has_next = false;
        new_block.free = true;
        new_block.magic = BlockMagic;

        return new_block;
    }

    fn implAlloc(ctx: *anyopaque, len: usize, ptr_align: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        var self: *HeapAllocator = @ptrCast(@alignCast(ctx));
        _ = ret_addr;
        return self.allocAligned(len, ptr_align.toByteUnits()) catch null;
    }

    fn implResize(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        _ = ctx;
        _ = buf;
        _ = buf_align;
        _ = new_len;
        _ = ret_addr;
        return false;
    }

    fn implFree(ctx: *anyopaque, buf: []u8, buf_align: std.mem.Alignment, ret_addr: usize) void {
        var self: *HeapAllocator = @ptrCast(@alignCast(ctx));
        _ = buf_align;
        _ = ret_addr;

        self.free(buf.ptr) catch @panic("Heap allocator free error!");
    }

    fn implRemap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        _ = ret_addr;
        const self: *HeapAllocator = @ptrCast(@alignCast(ctx));
        // self.lock.acquire();
        // defer self.lock.release();
        const ptr = self.allocAligned(new_len, alignment.toByteUnits()) catch return null;
        const copy_len = @min(memory.len, new_len);
        @memcpy(ptr[0..copy_len], memory[0..copy_len]);
        self.free(memory.ptr) catch return null;
        return ptr;
    }

    pub fn allocator(self: *HeapAllocator) std.mem.Allocator {
        return std.mem.Allocator{
            .ptr = self,
            .vtable = &.{
                .alloc = implAlloc,
                .resize = implResize,
                .remap = implRemap,
                .free = implFree,
            },
        };
    }
};

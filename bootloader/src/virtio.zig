const std = @import("std");
const uart = @import("./uart.zig");
const paging = @import("./paging.zig");
const mem = @import("./memory.zig");
const disk = @import("./disk.zig");

const MAX_VIRTIO_SLOTS: usize = 32;

const VirtIO = struct {
    base: u64,
    size: u64,
};

pub const Reg = struct {
    pub const MagicValue: usize = 0x000;
    pub const Version: usize = 0x004;
    pub const DeviceID: usize = 0x008;
    pub const DeviceFeatures: usize = 0x010;
    pub const DeviceFeaturesSel: usize = 0x014;
    pub const DriverFeatures: usize = 0x020;
    pub const DriverFeaturesSel: usize = 0x024;
    pub const QueueSel: usize = 0x030;
    pub const QueueNumMax: usize = 0x034;
    pub const QueueNum: usize = 0x038;
    pub const QueueReady: usize = 0x044;
    pub const QueueNotify: usize = 0x050;
    pub const Status: usize = 0x070;
    pub const QueueDescLow: usize = 0x080;
    pub const QueueDescHigh: usize = 0x084;
    pub const QueueAvailLow: usize = 0x090;
    pub const QueueAvailHigh: usize = 0x094;
    pub const QueueUsedLow: usize = 0x0A0;
    pub const QueueUsedHigh: usize = 0x0A4;
};

inline fn read_reg(base: usize, offset: usize) u32 {
    const ptr = @as(*volatile u32, @ptrFromInt(base + offset));
    return ptr.*;
}

inline fn write_reg(base: usize, offset: usize, value: u32) void {
    const ptr = @as(*volatile u32, @ptrFromInt(base + offset));
    ptr.* = value;
}

const MAGIC: u32 = 0x74726976;

var mmio_bases: [MAX_VIRTIO_SLOTS]VirtIO = undefined;
var slot_count: usize = 0;
var global_disk: *const VirtIO = undefined;

pub fn register_slot(base_addr: u64, size: u64) void {
    if (slot_count < MAX_VIRTIO_SLOTS) {
        mmio_bases[slot_count] = .{ .base = base_addr, .size = size };
        slot_count += 1;
    }
}

pub fn init() void {
    uart.write("Initializing VirtIO slots...\n");
    uart.write(" Paging must be enabled!\n");
    var i: usize = 0;
    uart.printf(" Mapping {d} VirtIO devices to virtual memory...\n", .{slot_count});
    while (i < slot_count) : (i += 1) {
        const slot = mmio_bases[i];
        const aligned_size = mem.align_up(slot.size, mem.PAGE_SIZE);
        var offset: usize = 0;
        while (offset < aligned_size) : (offset += mem.PAGE_SIZE) {
            const addr = slot.base + offset;
            paging.map_page(mem.page_dir(), addr, addr, paging.Flags.PAGE_MMIO);
        }
    }
    uart.write("Map complete!\n");
    search_disk();
}

fn search_disk() void {
    uart.write("Scanning VirtIo devices to found a VirtIo Block (Hard Disk)\n");
    var i: usize = 0;
    while (i < slot_count) : (i += 1) {
        const slot = &mmio_bases[i];
        const magic = read_reg(slot.base, Reg.MagicValue);
        const device_id = read_reg(slot.base, Reg.DeviceID);
        if (magic == MAGIC and device_id == 2) {
            const version = read_reg(slot.base, Reg.Version);
            uart.printf(" Disk device found, index: {d}, version: {d}, base address: 0x{x}!\n", .{ i, version, slot.base });
            uart.write("Scam complete!\n");
            global_disk = slot;
            break;
        }
    }
    VirtIO_Block.prepare(global_disk) catch @panic("Failed to prepare VirtIO Block.");
    // test_virtio_block(global_disk.*);
    disk.set_root_disk(.{
        .context = undefined,
        .interface = .{
            .read_sectors_fn = &v_read_sectors,
            .write_sectors_fn = &v_write_sectors,
        },
        .metadata = .{
            .sector_size = 512,
        },
    });
}

pub const VirtIO_Block = struct {
    pub const Request = enum(u32) {
        Input = 0,
        Output = 1,
        Flush = 4,
        Get_Id = 8,
        Get_Lifetime = 10,
        Discard = 11,
        Write_Zeroes = 13,
        Secure_Erase = 14,
    };

    pub const Header = extern struct {
        type: u32,
        reserved: u32 = 0,
        sector: u64,
    };

    pub const Status = struct {
        pub const OK: u8 = 0;
        pub const IOERR: u8 = 1;
        pub const UNSUPP: u8 = 2;
    };

    pub const DescFlags = struct {
        pub const NEXT: u16 = 1;
        pub const WRITE: u16 = 2;
    };

    pub const VirtqDesc = extern struct {
        addr: u64,
        len: u32,
        flags: u16,
        next: u16,
    };

    const QUEUE_SIZE: usize = 256;

    pub const VirtqAvail = extern struct {
        flags: u16,
        idx: u16,
        ring: [QUEUE_SIZE]u16,
    };

    pub const VirtqUsedElem = extern struct {
        id: u32,
        len: u32,
    };

    pub const VirtqUsed = extern struct {
        flags: u16,
        idx: u16,
        ring: [QUEUE_SIZE]VirtqUsedElem,
    };

    var desc_table: [*]VirtqDesc = undefined;
    var avail_ring: *VirtqAvail = undefined;
    var used_ring: *VirtqUsed = undefined;

    var last_used_idx: u16 = 0;
    var free_head: u16 = 0;

    pub fn init_queue(desc: [*]VirtqDesc, avail: *VirtqAvail, used: *VirtqUsed) void {
        desc_table = desc;
        avail_ring = avail;
        used_ring = used;
    }

    pub fn prepare(device: *const VirtIO) !void {
        uart.printf("Starting handshake for device 0x{x}\n", .{device.base});

        const queue_mem = mem.Buddy.alloc_pages(1) orelse return error.OOM;
        const mem_slice = @as([*]u8, @ptrFromInt(queue_mem))[0..8192];
        @memset(mem_slice, 0);
        const desc_ptr: [*]VirtIO_Block.VirtqDesc = @ptrFromInt(queue_mem);
        const avail_ptr: *VirtIO_Block.VirtqAvail = @ptrFromInt(queue_mem + 4096);
        const used_ptr: *VirtIO_Block.VirtqUsed = @ptrFromInt(queue_mem + 4096 + 520);
        init_queue(desc_ptr, avail_ptr, used_ptr);

        // Select bits 32-63
        write_reg(device.base, Reg.DriverFeaturesSel, 1);
        write_reg(device.base, Reg.DriverFeatures, 1); // 1 = Bit 32 set (VIRTIO_F_VERSION_1)
        write_reg(device.base, Reg.Status, 1 | 2 | 8); // Features Ok.
        const status_check = read_reg(device.base, Reg.Status);
        if ((status_check & 8) == 0) {
            uart.printf("Status check for device 0x{x} failed.\nBoot aborted!", .{device.base});
            while (true) {
                asm volatile ("wfi");
            }
        }

        // set queue 0
        write_reg(device.base, Reg.QueueSel, 0);
        write_reg(device.base, Reg.QueueNum, VirtIO_Block.QUEUE_SIZE);

        // write physical address
        const desc_addr = @as(u64, @intFromPtr(desc_table));
        write_reg(device.base, Reg.QueueDescLow, @as(u32, @truncate(desc_addr)));
        write_reg(device.base, Reg.QueueDescHigh, @as(u32, @truncate(desc_addr >> 32)));

        const avail_addr = @as(u64, @intFromPtr(avail_ring));
        write_reg(device.base, Reg.QueueAvailLow, @as(u32, @truncate(avail_addr)));
        write_reg(device.base, Reg.QueueAvailHigh, @as(u32, @truncate(avail_addr >> 32)));

        const used_addr = @as(u64, @intFromPtr(used_ring));
        write_reg(device.base, Reg.QueueUsedLow, @as(u32, @truncate(used_addr)));
        write_reg(device.base, Reg.QueueUsedHigh, @as(u32, @truncate(used_addr >> 32)));

        write_reg(device.base, Reg.QueueReady, 1);
        write_reg(device.base, Reg.Status, 1 | 2 | 8 | 4);
        uart.write("Handshake complete!\n");
    }

    /// The dmb barriers keep the order the device sees: first the request,
    /// then the new avail.idx, and only then the doorbell.
    pub inline fn read_sectors(mmio_base: usize, sector_num: u64, sector_count: u32, dest_buffer: []u8) bool {
        if (sector_count == 0) return false;

        var req_header = Header{
            .type = @intFromEnum(Request.Input),
            .sector = sector_num,
        };
        var req_status: u8 = 0xFF;

        desc_table[0] = .{
            .addr = @intFromPtr(&req_header),
            .len = @sizeOf(Header),
            .flags = DescFlags.NEXT,
            .next = 1,
        };
        desc_table[1] = .{
            .addr = @intFromPtr(dest_buffer.ptr),
            .len = 512 * sector_count,
            .flags = DescFlags.NEXT | DescFlags.WRITE,
            .next = 2,
        };
        desc_table[2] = .{
            .addr = @intFromPtr(&req_status),
            .len = 1,
            .flags = DescFlags.WRITE,
            .next = 0,
        };

        const avail_slot = avail_ring.idx % 256;
        avail_ring.ring[avail_slot] = 0;
        asm volatile ("dmb sy" ::: .{ .memory = true });
        avail_ring.idx += 1;
        asm volatile ("dmb sy" ::: .{ .memory = true });

        write_reg(mmio_base, Reg.QueueNotify, 0);
        const volatile_used_idx = @as(*volatile u16, @ptrCast(&used_ring.idx));
        while (volatile_used_idx.* == last_used_idx) {}
        last_used_idx = used_ring.idx;
        if (req_status == Status.OK) return true;

        return false;
    }

    /// Same as read_sectors: dmb makes sure the request is in memory
    /// before the device is told about it.
    pub inline fn write_sectors(mmio_base: usize, sector_num: u64, sector_count: u32, src_buffer: []const u8) bool {
        if (sector_count == 0) return false;
        var req_header = Header{
            .type = @intFromEnum(Request.Output),
            .sector = sector_num,
        };
        var req_status: u8 = 0xFF;

        desc_table[0] = .{
            .addr = @intFromPtr(&req_header),
            .len = @sizeOf(Header),
            .flags = DescFlags.NEXT,
            .next = 1,
        };
        desc_table[1] = .{
            .addr = @intFromPtr(src_buffer.ptr),
            .len = @intCast(src_buffer.len),
            .flags = DescFlags.NEXT,
            .next = 2,
        };
        desc_table[2] = .{
            .addr = @intFromPtr(&req_status),
            .len = 1,
            .flags = DescFlags.WRITE,
            .next = 0,
        };
        const avail_slot = avail_ring.idx % QUEUE_SIZE;
        avail_ring.ring[avail_slot] = 0;
        asm volatile ("dmb sy" ::: .{ .memory = true });
        avail_ring.idx += 1;
        asm volatile ("dmb sy" ::: .{ .memory = true });
        write_reg(mmio_base, Reg.QueueNotify, 0);
        const volatile_used_idx = @as(*volatile u16, @ptrCast(&used_ring.idx));
        while (volatile_used_idx.* == last_used_idx) {}
        last_used_idx = used_ring.idx;
        if (req_status == Status.OK) return true;
        return false;
    }
};

pub fn v_read_sectors(_: *anyopaque, sector_num: u64, sector_count: u32, buff: []u8) bool {
    return VirtIO_Block.read_sectors(global_disk.base, sector_num, sector_count, buff);
}

pub fn v_write_sectors(_: *anyopaque, sector_num: u64, sector_count: u32, buff: []const u8) bool {
    return VirtIO_Block.write_sectors(global_disk.base, sector_num, sector_count, buff);
}

pub fn test_virtio_block(device: VirtIO) void {
    uart.write("Testing VirtioBlock...\n");
    var buffer: [512]u8 = undefined;
    @memset(&buffer, 0);
    buffer[0] = 12;
    buffer[1] = 1;
    uart.write(" Writing 12 and 1 to sector 0...\n");
    const write_result = VirtIO_Block.write_sectors(device.base, 0, 1, &buffer);
    if (!write_result) @panic("Failed to write sector 0");
    uart.write(" Writing complete! Cleaning buffer...\n");
    @memset(&buffer, 0);
    uart.write(" Buffer clean! Reading from sector 0...\n");
    const read_result = VirtIO_Block.read_sectors(device.base, 0, 1, &buffer);
    if (!read_result) @panic("Failed to read from sector 0");
    if (buffer[0] == 12 and buffer[1] == 1) {
        uart.printf("Test complete! Buffer: [{d}, {d}, {d}]\n", .{ buffer[0], buffer[1], buffer[2] });
        const msg = "Hello disk!\n";
        @memcpy(buffer[0..msg.len], msg);
        _ = VirtIO_Block.write_sectors(device.base, 0, 1, &buffer);
        return;
    }
    uart.write("TEST FAILED!\n");
}

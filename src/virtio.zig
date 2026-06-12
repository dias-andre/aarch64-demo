const uart = @import("./uart.zig");
const paging = @import("./paging.zig");
const mem = @import("./memory.zig");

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
var virtio_disk: *const VirtIO = undefined;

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
            uart.printf(" Disk device found, index: {d}, base address: 0x{x}!\n", .{ i, slot.base });
            uart.write("Scam complete!\n");
            virtio_disk = slot;
            break;
        }
    }
}

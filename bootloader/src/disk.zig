pub const Disk = struct {
    context: *anyopaque,
    interface: struct {
        read_sectors_fn: *const fn (ctx: *anyopaque, lba: u64, count: u32, buf: []u8) bool,
        write_sectors_fn: *const fn (ctx: *anyopaque, lba: u64, count: u32, buf: []u8) bool,
    },
    metadata: struct {
        sector_size: usize,
    },

    pub fn read_sectors(self: Disk, lba: u64, count: u32, buf: []u8) bool {
        return self.interface.read_sectors_fn(self.context, lba, count, buf);
    }

    pub fn write_sectors(self: Disk, lba: u64, count: u32, buf: []u8) bool {
        return self.interface.write_sectors_fn(self.context, lba, count, buf);
    }
};

var root_disk: Disk = undefined;

pub fn set_root_disk(target: Disk) void {
    root_disk = target;
}

pub inline fn get() Disk {
    return root_disk;
}

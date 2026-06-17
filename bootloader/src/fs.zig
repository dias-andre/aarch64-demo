const std = @import("std");
const uart = @import("./uart.zig");
const mem = @import("./memory.zig");
const disk = @import("./disk.zig");

pub const Ext2 = struct {
    const Superblock = extern struct {
        inodes_count: u32,
        block_count: u32,
        superuser_blocks: u32,
        unallocated_blocks: u32,
        unallocated_inodes: u32,
        superuser_block_num: u32,
        block_size: u32,
        fragment_size: u32,
        blks_in_block_group: u32,
        frags_in_block_group: u32,
        inodes_in_block_group: u32,
        last_mount_time: u32,
        last_written_time: u32,
        reserved: u16,
        _reserved: u16,
        signature: u16, // 0xef53
        file_system_state: u16,
        err: u16,
        minor_version_portion: u16,
        last_consistency_check: u32,
        interval_between_consistency_checks: u32,
        os_id: u32,
        major_version_portion: u16,
        user_id: u16,
        group_id: u16,
    };

    const GroupDesc = extern struct {
        bg_block_bitmap: u32,
        bg_inode_bitmap: u32,
        bg_inode_table: u32,
        bg_free_blocks_count: u16,
        bg_free_inodes_count: u16,
        bg_used_dirs_count: u16,
        bg_pad: u16,
        bg_reserved: [12]u8,
    };

    const InodeType = enum(u4) {
        FIFO = 0x1,
        Character = 0x2,
        Directory = 0x4,
        BlockDevice = 0x6,
        RegularFile = 0x8,
        SymbolicLink = 0xA,
        UnixSocket = 0xC,
    };

    const InodeMode = packed struct(u16) {
        permissions: u12,
        type: InodeType,
    };

    const Inode = extern struct {
        mode: InodeMode,
        user_id: u16,
        size: u32,
        last_access_time: u32,
        creation_time: u32,
        last_modified_time: u32,
        deletion_time: u32,
        group_id: u16,
        hard_links_count: u16,
        count_disk_sectors: u32,
        flags: u32,
        os_value: u32,
        blocks: [15]u32,
        generation: u32,
        file_acl: u32,
        dir_acl: u32,
        frag_block: u32,
        os_value_2: [12]u8,
    };

    const DirEntry = extern struct {
        inode: u32,
        rec_len: u16,
        name_len: u8,
        file_type: u8,
    };

    var BLOCK_SIZE: u32 = undefined;
    var SECTOR_SIZE: u32 = undefined;
    var INODE_SIZE: u32 = 128;
    var BGDT_START_BLOCK: u32 = undefined;
    var INODES_TABLE_LBA: u32 = undefined;
    var cached_superblock: Ext2.Superblock = undefined;

    inline fn block_to_lba(number: u32, block_size: u32) u64 {
        const offset = @as(u64, number) * block_size;
        return offset / SECTOR_SIZE;
    }

    inline fn get_block_group(inode_num: u32) u32 {
        return (inode_num - 1) / cached_superblock.inodes_in_block_group;
    }

    inline fn get_local_inode_index(inode: u32) u32 {
        return (inode - 1) % cached_superblock.inodes_in_block_group;
    }

    pub fn fetch_group_descriptor(group_id: u32, scratchpad: []u8) Ext2.GroupDesc {
        if (scratchpad.len < Ext2.SECTOR_SIZE) @panic("Scratchpad too small");

        const desc_byte_offset = group_id * @sizeOf(GroupDesc);
        const blocks_to_skip = desc_byte_offset / Ext2.BLOCK_SIZE;
        const target_block = Ext2.BGDT_START_BLOCK + blocks_to_skip;
        var target_lba = Ext2.block_to_lba(target_block, Ext2.BLOCK_SIZE);

        const byte_offset_inside_block = desc_byte_offset % Ext2.BLOCK_SIZE;
        const sectors_to_skip = byte_offset_inside_block / Ext2.SECTOR_SIZE;

        target_lba += sectors_to_skip;

        const offset_inside_sector = byte_offset_inside_block % Ext2.SECTOR_SIZE;

        const root_disk = disk.get();
        if (!root_disk.read_sectors(target_lba, 1, scratchpad)) {
            @panic("Failed to read BGDT sector from disk");
        }

        const desc_ptr: *const Ext2.GroupDesc = @ptrCast(@alignCast(&scratchpad[offset_inside_sector]));

        return desc_ptr.*;
    }

    fn get_inode_lba(inode_num: u32, buffer: []u8) !u64 {
        const group_id = get_block_group(inode_num);
        const local_index = get_local_inode_index(inode_num);

        const group_desc = fetch_group_descriptor(group_id, buffer);
        const table_start_block = group_desc.bg_inode_table;

        const byte_offset = local_index * Ext2.INODE_SIZE;
        const block_offset = byte_offset / Ext2.BLOCK_SIZE;

        const absolute_block = table_start_block + block_offset;
        return block_to_lba(absolute_block, Ext2.BLOCK_SIZE);
    }

    fn fetch_inode_symbol(symbol_name: []const u8, dir_block_lba: u32, buf: []u8) VfsError!?DirEntry {
        if (buf.len < BLOCK_SIZE) return null;
        @memset(buf, 0);
        const root_disk = disk.get();
        const dir_sectors = BLOCK_SIZE / SECTOR_SIZE;
        if (!root_disk.read_sectors(dir_block_lba, dir_sectors, buf)) return VfsError.DiskReadError;

        var offset: u32 = 0;
        while (offset < BLOCK_SIZE) {
            const entry: *const DirEntry = @ptrCast(@alignCast(&buf[offset]));
            if (entry.rec_len == 0) break;
            if (entry.inode == 0) {
                offset += entry.rec_len;
                continue;
            }
            const name_ptr: [*]const u8 = @ptrCast(&buf[offset + @sizeOf(DirEntry)]);
            const file_name = name_ptr[0..entry.name_len];
            if (std.mem.eql(u8, file_name, symbol_name)) {
                return @constCast(entry).*;
            }

            offset += entry.rec_len;
        }

        return null;
    }

    fn get_inode(inode_num: u32, buf: []u8, allocator: std.mem.Allocator) !*Inode {
        const group_id = get_block_group(inode_num);
        const local_index = get_local_inode_index(inode_num);

        const group_desc = fetch_group_descriptor(group_id, buf);
        const table_start_block = group_desc.bg_inode_table;

        const byte_offset = local_index * INODE_SIZE;
        const block_offset = byte_offset / BLOCK_SIZE;

        const target_block = table_start_block + block_offset;
        const target_lba = block_to_lba(target_block, BLOCK_SIZE);

        @memset(buf, 0);
        const root_disk = disk.get();
        const sectors_to_read = BLOCK_SIZE / SECTOR_SIZE;

        if (!root_disk.read_sectors(target_lba, sectors_to_read, buf[0..BLOCK_SIZE])) {
            return VfsError.DiskReadError;
        }

        const offset_inside_block = byte_offset % BLOCK_SIZE;
        const inode_ptr: *const Inode = @ptrCast(@alignCast(&buf[offset_inside_block]));

        const heap_inode = try allocator.create(Inode);
        heap_inode.* = inode_ptr.*;

        return heap_inode;
    }

    fn get_inode_by_path(filename: []const u8, allocator: std.mem.Allocator) VfsError!?*Inode {
        const page_addr = mem.Buddy.alloc_pages(0) orelse return VfsError.OutOfMemory;
        defer mem.Buddy.free_pages(page_addr, 0);
        const page: [*]u8 = @ptrFromInt(page_addr);
        const workspace: []u8 = page[0..mem.PAGE_SIZE];
        @memset(workspace, 0);

        var current_inode_num: u32 = 2;
        var current_inode: *Inode = try get_inode(current_inode_num, workspace, allocator);

        var iterator = std.mem.splitSequence(u8, filename, "/");
        while (iterator.next()) |symbol_name| {
            if (symbol_name.len == 0) continue;

            const dir_block_lba: u32 = @intCast(block_to_lba(current_inode.blocks[0], BLOCK_SIZE));
            const symbol = try fetch_inode_symbol(symbol_name, dir_block_lba, workspace) orelse {
                fs_allocator.destroy(current_inode);
                return null;
            };

            current_inode_num = symbol.inode;

            fs_allocator.destroy(current_inode);
            current_inode = try get_inode(current_inode_num, workspace, allocator);
        }
        return current_inode;
    }

    fn load_inode_file(inode: *const Inode, file_buffer: []u8) VfsError!usize {
        if (inode.mode.type != .RegularFile) return VfsError.IsNotRegularFile;
        if (inode.size == 0) return 0;

        const num_blocks = (inode.size + Ext2.BLOCK_SIZE - 1) / Ext2.BLOCK_SIZE;
        const scratch_addr = mem.Buddy.alloc_pages(0) orelse return VfsError.OutOfMemory;
        defer mem.Buddy.free_pages(scratch_addr, 0);
        const scratchpad: [*]u8 = @ptrFromInt(scratch_addr);
        const block_buffer = scratchpad[0..Ext2.BLOCK_SIZE];
        const indirect_buffer = scratchpad[BLOCK_SIZE .. BLOCK_SIZE * 2];

        const root_disk = disk.get();
        const sectors_per_block = Ext2.BLOCK_SIZE / Ext2.SECTOR_SIZE;

        const pointers_per_block = BLOCK_SIZE / @sizeOf(u32);

        var bytes_read: usize = 0;
        var block_idx: usize = 0;
        var indirec_loaded = false;

        while (block_idx < num_blocks) : (block_idx += 1) {
            var physical_block: u32 = 0;
            if (block_idx < 12) {
                // direct blocks
                physical_block = inode.blocks[block_idx];
            } else if (block_idx < 12 + pointers_per_block) {
                if (!indirec_loaded) {
                    const indirect_lba = block_to_lba(inode.blocks[12], BLOCK_SIZE);
                    if (!root_disk.read_sectors(indirect_lba, sectors_per_block, indirect_buffer)) return error.DiskReadError;
                    indirec_loaded = true;
                }
                const indirect_pointers = std.mem.bytesAsSlice(u32, indirect_buffer);
                physical_block = indirect_pointers[block_idx - 12];
            } else return VfsError.FileTooLarge;

            if (physical_block == 0) {
                @memset(block_buffer, 0);
            } else {
                const lba = Ext2.block_to_lba(physical_block, Ext2.BLOCK_SIZE);
                if (!root_disk.read_sectors(lba, sectors_per_block, block_buffer)) return VfsError.DiskReadError;
            }
            const bytes_left_to_read = inode.size - bytes_read;
            const bytes_to_copy = @min(Ext2.BLOCK_SIZE, bytes_left_to_read);
            @memcpy(file_buffer[bytes_read .. bytes_read + bytes_to_copy], block_buffer[0..bytes_to_copy]);
            bytes_read += bytes_to_copy;
        }
        return bytes_read;
    }

    fn load_from_file_descriptor(ctx: *anyopaque, buf: []u8) VfsError!usize {
        const inode: *Inode = @ptrCast(@alignCast(ctx));
        return try load_inode_file(inode, buf);
    }

    fn close_file_descriptor(ctx: *anyopaque) void {
        const inode: *Inode = @ptrCast(@alignCast(ctx));
        fs_allocator.destroy(inode);
    }

    fn get_file_descriptor(filename: []const u8) VfsError!*FileDescriptor {
        const inode = try get_inode_by_path(filename, fs_allocator) orelse return VfsError.FileNotFound;
        if (inode.mode.type != .RegularFile) return VfsError.IsNotRegularFile;
        const fd = try fs_allocator.create(FileDescriptor);
        fd.* = .{
            .context = @ptrCast(@alignCast(inode)),
            .size = inode.size,
            .vtable = &.{
                .load_fn = &load_from_file_descriptor,
                .close_fn = &close_file_descriptor,
            },
        };
        return fd;
    }

    fn init() bool {
        const buf_addr = mem.Buddy.alloc_pages(1) orelse @panic("Failed to allocate 8KB FS workspace.");
        defer mem.Buddy.free_pages(buf_addr, 1);
        const workspace: [*]u8 = @ptrFromInt(buf_addr);
        const root_disk = disk.get();
        Ext2.SECTOR_SIZE = @intCast(root_disk.metadata.sector_size);

        if (!root_disk.read_sectors(0, 3, workspace[0 .. 3 * Ext2.SECTOR_SIZE])) @panic("Failed to read sectors 0..2");
        const superblock: *Ext2.Superblock = @ptrCast(@alignCast(&workspace[1024]));

        if (superblock.signature != 0xef53) return false;
        uart.write(" Found EXT2 signature!\n");
        if (superblock.file_system_state == 2) return false;

        const real_block_size = @as(u32, 1024) << @as(u5, @truncate(superblock.block_size));
        Ext2.BLOCK_SIZE = real_block_size;
        Ext2.cached_superblock = superblock.*;

        Ext2.BGDT_START_BLOCK = if (Ext2.BLOCK_SIZE == 1024) @as(u32, 2) else @as(u32, 1);
        fs_impl = .{
            .vtable = &.{
                .fetch_file = &get_file_descriptor,
            },
        };
        return true;
    }
};

pub const VfsError = error{
    FileNotFound,
    AccessDenied,
    FileTooLarge,
    DiskReadError,
    OutOfMemory,
    IsNotRegularFile,
};

pub const FileDescriptor = struct {
    context: *anyopaque,
    size: u64,
    vtable: *const VTable,

    pub const VTable = struct {
        load_fn: *const fn (ctx: *anyopaque, buf: []u8) VfsError!usize,
        close_fn: *const fn (ctx: *anyopaque) void,
    };

    pub fn load(self: *FileDescriptor, buf: []u8) VfsError!usize {
        return self.vtable.load_fn(self.context, buf);
    }

    pub fn close(self: *FileDescriptor) void {
        self.vtable.close_fn(self.context);
        fs_allocator.destroy(self);
    }
};

const VfsImpl = struct {
    const VTable = struct {
        fetch_file: *const fn ([]const u8) VfsError!*FileDescriptor,
    };

    vtable: *const VTable,

    pub inline fn fetch_file(self: *VfsImpl, filename: []const u8) VfsError!*FileDescriptor {
        return try self.vtable.fetch_file(filename);
    }
};

var fba_state: std.heap.FixedBufferAllocator = undefined;
var fs_allocator: std.mem.Allocator = undefined;
var fs_impl: VfsImpl = undefined;

pub fn fetch_file(filename: []const u8) VfsError!*FileDescriptor {
    return try fs_impl.fetch_file(filename);
}

pub fn init() void {
    uart.write("Initializing Filesystem...\n");

    const fba_buf_addr = mem.Buddy.alloc_pages(4) orelse @panic("Failed to allocate 64Kb to FixedBufferAllocator.");
    const ptr: [*]u8 = @ptrFromInt(fba_buf_addr);
    const buf: []u8 = ptr[0..65536];
    fba_state = std.heap.FixedBufferAllocator.init(buf);
    fs_allocator = fba_state.allocator();

    _ = Ext2.init();

    const hello_fd = fetch_file("/hello.txt") catch @panic("Failed to get hello.txt");
    const file_buf = fs_allocator.alloc(u8, hello_fd.size) catch @panic("Failed to allocate buffer to hello FileDescriptor");
    const bytes_read = hello_fd.load(file_buf) catch @panic("Failed to read /hello.txt");
    uart.printf("Read {d} bytes from /hello.txt:\n {s}\n", .{ bytes_read, file_buf });
}

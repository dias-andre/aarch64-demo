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

        // Where does the descriptor start in bytes relative to the START of the BGDT?
        // E.g., Group 5 descriptor starts at byte 160 (5 * 32 bytes).
        const desc_byte_offset = group_id * @sizeOf(GroupDesc);

        // How many full blocks do we need to skip to reach it?
        const blocks_to_skip = desc_byte_offset / Ext2.BLOCK_SIZE;

        // What is the exact physical Ext2 block that contains our descriptor?
        const target_block = Ext2.BGDT_START_BLOCK + blocks_to_skip;

        // Now convert that Ext2 block to a physical Disk Sector (LBA)
        var target_lba = Ext2.block_to_lba(target_block, Ext2.BLOCK_SIZE);

        // FINE-TUNING: Because Ext2 Blocks (e.g., 4KB) are larger than Disk Sectors (512B),
        // the descriptor might be in the middle of the Ext2 block.
        // We calculate exactly which 512-byte sector inside the block has our data.
        const byte_offset_inside_block = desc_byte_offset % Ext2.BLOCK_SIZE;
        const sectors_to_skip = byte_offset_inside_block / Ext2.SECTOR_SIZE;

        target_lba += sectors_to_skip;

        // Finally, where does the 32-byte struct start INSIDE the 512-byte sector we just found?
        const offset_inside_sector = byte_offset_inside_block % Ext2.SECTOR_SIZE;

        // Read the single sector from the disk into our scratchpad
        const root_disk = disk.get();
        if (!root_disk.read_sectors(target_lba, 1, scratchpad)) {
            @panic("Failed to read BGDT sector from disk");
        }

        // Cast the specific 32-byte chunk to our struct and return a copy!
        const desc_ptr: *const Ext2.GroupDesc = @ptrCast(@alignCast(&scratchpad[offset_inside_sector]));

        return desc_ptr.*; // Return by value to keep it safe when scratchpad is reused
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

    fn fetch_inode_symbol(symbol_name: []const u8, dir_block_lba: u32, buf: []u8) !?DirEntry {
        if (buf.len < BLOCK_SIZE) return null;
        @memset(buf, 0);
        const root_disk = disk.get();
        const dir_sectors = BLOCK_SIZE / SECTOR_SIZE;
        if (!root_disk.read_sectors(dir_block_lba, dir_sectors, buf)) return error.ReadFailed;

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

    pub fn get_inode(inode_num: u32, buf: []u8) !Inode {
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
            return error.FailedToRead;
        }

        const offset_inside_block = byte_offset % BLOCK_SIZE;
        const inode_ptr: *const Inode = @ptrCast(@alignCast(&buf[offset_inside_block]));

        return inode_ptr.*;
    }

    fn get_inode_by_path(filename: []const u8) !?Inode {
        const page_addr = mem.Buddy.alloc_pages(0) orelse return error.BuddyOOM;
        defer mem.Buddy.free_pages(page_addr, 0);
        const page: [*]u8 = @ptrFromInt(page_addr);
        const workspace: []u8 = page[0..mem.PAGE_SIZE];
        @memset(workspace, 0);
        var current_inode_num: u32 = 2;
        var current_inode: Inode = try get_inode(current_inode_num, workspace);
        var iterator = std.mem.splitSequence(u8, filename, "/");
        while (iterator.next()) |symbol_name| {
            if (symbol_name.len == 0) continue;
            const dir_block_lba: u32 = @intCast(block_to_lba(current_inode.blocks[0], BLOCK_SIZE));
            const symbol = try fetch_inode_symbol(symbol_name, dir_block_lba, workspace) orelse return null;
            current_inode_num = symbol.inode;
            current_inode = try get_inode(current_inode_num, workspace);
        }
        return current_inode;
    }
};

pub fn init() void {
    uart.write("Initializing Filesystem...\n");

    // Allocate 8KB (2 pages) for the entire FS workspace.
    // Memory map:
    // 0x0000 - 0x05FF: Superblock (Sectors 0-2)
    // 0x0800 - 0x09FF: BGDT (Sector 4)
    // 0x0C00 - 0x0DFF: Inode Table (1 sector)
    // 0x1000 - 0x13FF: Directory Data (1 block / 2 sectors)
    const buf_addr = mem.Buddy.alloc_pages(1) orelse @panic("Failed to allocate 8KB FS workspace.");
    defer mem.Buddy.free_pages(buf_addr, 1);
    const workspace: [*]u8 = @ptrFromInt(buf_addr);
    const root_disk = disk.get();

    // --- 1. Superblock ---
    if (!root_disk.read_sectors(0, 3, workspace[0 .. 3 * mem.PAGE_SIZE])) @panic("Failed to read sectors 0..2");
    const superblock: *Ext2.Superblock = @ptrCast(@alignCast(&workspace[1024]));

    if (superblock.signature != 0xef53) @panic("Invalid EXT2 signature!");
    uart.write(" Found EXT2 signature!\n");
    if (superblock.file_system_state == 2) @panic("Root filesystem (EXT2) has errors!");

    // Extract data from Ext2 Superblock
    const real_block_size = @as(u32, 1024) << @as(u5, @truncate(superblock.block_size));
    Ext2.BLOCK_SIZE = real_block_size;
    Ext2.SECTOR_SIZE = @intCast(root_disk.metadata.sector_size);
    Ext2.cached_superblock = superblock.*;
    uart.write("Filesystem information:\n");
    uart.printf(" Total number of inodes: {d}\n", .{superblock.inodes_count});
    uart.printf(" Total number of blocks: {d}\n", .{superblock.block_count});
    uart.printf(" Block size: {d} bytes\n", .{real_block_size});
    uart.printf(" Inodes per block group: {d}\n", .{superblock.inodes_in_block_group});

    Ext2.BGDT_START_BLOCK = if (Ext2.BLOCK_SIZE == 1024) @as(u32, 2) else @as(u32, 1);

    // Block Group Descriptor Table (BGDT)
    const bgdt_offset = 2048;
    if (!root_disk.read_sectors(4, 1, workspace[bgdt_offset .. bgdt_offset + Ext2.SECTOR_SIZE])) @panic("Failed to read BGDT");
    const group0_desc: *const Ext2.GroupDesc = @ptrCast(@alignCast(&workspace[bgdt_offset]));

    // Inode Table
    const inode_table_lba = Ext2.block_to_lba(group0_desc.bg_inode_table, real_block_size);
    const inode_offset = 3072;
    if (!root_disk.read_sectors(inode_table_lba, 1, workspace[inode_offset .. inode_offset + Ext2.SECTOR_SIZE])) @panic("Failed to read Inode Table");

    const inodes: [*]const Ext2.Inode = @ptrCast(@alignCast(&workspace[inode_offset]));
    const root_inode = &inodes[1];

    print_inode(root_inode);

    // Root Directory Data
    const dir_block_lba = Ext2.block_to_lba(root_inode.blocks[0], real_block_size);
    const dir_offset = 4096;

    @memset(workspace[dir_offset .. dir_offset + real_block_size], 0);

    // Read the exact amount of sectors needed for one block
    const dir_sectors = real_block_size / Ext2.SECTOR_SIZE;
    if (!root_disk.read_sectors(dir_block_lba, dir_sectors, workspace[dir_offset .. dir_offset + real_block_size])) {
        @panic("Failed to read Root Directory data block");
    }

    // Directory Parsing
    uart.write("\nFiles from root directory:\n");
    var offset: u32 = 0;

    while (offset < root_inode.size and offset < real_block_size) {
        // [FIXED]: Added 'offset' to properly advance the memory pointer
        const entry: *const Ext2.DirEntry = @ptrCast(@alignCast(&workspace[dir_offset + offset]));

        // Failsafe against infinite loops caused by corrupted FS data
        if (entry.rec_len == 0) break;

        if (entry.inode == 0) {
            offset += entry.rec_len;
            continue;
        }

        const name_ptr: [*]const u8 = @ptrCast(&workspace[dir_offset + offset + @sizeOf(Ext2.DirEntry)]);
        const file_name = name_ptr[0..entry.name_len];

        uart.printf(" - {s} (Inode: {d})\n", .{ file_name, entry.inode });

        offset += entry.rec_len;
    }
    uart.write("Searching by /boot/kernel\n");
    const inode_search = Ext2.get_inode_by_path("/boot/kernel") catch @panic("Failed to get kernel inode...");
    if (inode_search) |target_inode| {
        uart.printf(" Found /boot/kernel!\n Inode Type: 0x{x}\n", .{target_inode.mode.type});
        return;
    }
    uart.write("Inode not found!\n");
}

inline fn print_inode(inode: *const Ext2.Inode) void {
    uart.write("Inode info:\n");
    uart.printf(" Mode (Permissions): 0x{x}\n", .{inode.mode.type});
    uart.printf(" Size: {d} bytes\n", .{inode.size});
    uart.printf(" Direct pointer 0 (Data Block): {d}\n", .{inode.blocks[0]});
}

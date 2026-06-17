const std = @import("std");
const uart = @import("./uart.zig");
const traps = @import("./traps.zig");
const dt = @import("./device_tree.zig");
const mem = @import("./memory.zig");
const virtio = @import("./virtio.zig");
const fs = @import("./fs.zig");
const elf = std.elf;

export fn bootmain(dtb: u64) callconv(.c) noreturn {
    uart.write("Boot main!\n");
    traps.load_vbar();
    uart.write("Exception Table loaded!\n");
    if (dtb == 0) @panic("Device Tree pointer is null! (0)");
    uart.printf("Device Tree Address: 0x{x}\n", .{dtb});
    dt.Fdt.init(dtb);
    const machine_memory = dt.Fdt.get_memory_info();
    uart.printf("Machine Memory: Start 0x{x}, Size: {d} bytes\n", .{ machine_memory.base, machine_memory.size });
    mem.init(machine_memory.base, machine_memory.size);
    virtio.init();
    fs.init();
    main(dtb);
    while (true) {}
}

pub fn panic(msg: []const u8, _: ?*std.builtin.StackTrace, _: ?usize) noreturn {
    uart.write("[PANIC]: ");
    uart.write(msg);
    uart.write("\n");
    while (true) {}
}

comptime {
    _ = traps;
}

const KernelEntry = *const fn (u64) callconv(.c) noreturn;

fn load_elf(kernel_data: []u8) !usize {
    uart.write("Parsing ELF...\n");
    if (kernel_data.len < @sizeOf(elf.Elf64_Ehdr)) return error.TooSmall;

    const raw_ehdr = @as(*const elf.Elf64_Ehdr, @ptrCast(@alignCast(kernel_data.ptr)));

    if (!std.mem.eql(u8, raw_ehdr.e_ident[0..4], elf.MAGIC)) return error.InvalidMagic;

    const is_64 = raw_ehdr.e_ident[elf.EI_CLASS] == elf.ELFCLASS64;
    const endian: std.builtin.Endian = switch (raw_ehdr.e_ident[elf.EI_DATA]) {
        elf.ELFDATA2LSB => .little,
        elf.ELFDATA2MSB => .big,
        else => return error.InvalidEndian,
    };

    const header = elf.Header{
        .endian = endian,
        .is_64 = is_64,
        .entry = raw_ehdr.e_entry,
        .phoff = raw_ehdr.e_phoff,
        .shoff = raw_ehdr.e_shoff,
        .phentsize = raw_ehdr.e_phentsize,
        .phnum = raw_ehdr.e_phnum,
        .shentsize = raw_ehdr.e_shentsize,
        .shnum = raw_ehdr.e_shnum,
        .shstrndx = raw_ehdr.e_shstrndx,
        .abi_version = raw_ehdr.e_ident[elf.EI_ABIVERSION],
        .type = raw_ehdr.e_type,
        .machine = raw_ehdr.e_machine,
        .os_abi = @enumFromInt(raw_ehdr.e_ident[elf.EI_OSABI]),
    };

    var virt_min: u64 = std.math.maxInt(u64);
    var virt_max: u64 = 0;

    {
        var ph_iter = header.iterateProgramHeadersBuffer(kernel_data);
        while (try ph_iter.next()) |phdr| {
            if (phdr.p_type != elf.PT_LOAD) continue;
            if (phdr.p_memsz == 0) continue;

            const seg_end = phdr.p_vaddr + phdr.p_memsz;
            if (phdr.p_vaddr < virt_min) virt_min = phdr.p_vaddr;
            if (seg_end > virt_max) virt_max = seg_end;
        }
    }

    const size = virt_max - virt_min;
    const pages_order = size_to_order(size);
    const phys_start = mem.Buddy.alloc_pages(pages_order) orelse return error.OutOfMemory;
    const buffer: []u8 = @as([*]u8, @ptrFromInt(phys_start))[0..size];
    @memset(buffer, 0);
    {
        var it = header.iterateProgramHeadersBuffer(kernel_data);
        while (try it.next()) |phdr| {
            if (phdr.p_type != elf.PT_LOAD) continue;
            if (phdr.p_memsz == 0) continue;
            const phys_addr = phys_start + (phdr.p_vaddr - virt_min);
            if (phdr.p_filesz > 0) {
                const src = kernel_data[phdr.p_offset..][0..phdr.p_filesz];
                const dst: [*]u8 = @ptrFromInt(phys_addr);
                @memcpy(dst[0..phdr.p_filesz], src);
            }
        }
    }
    uart.write("Mapping virtual address...\n");
    var page_offset: usize = 0;
    while (page_offset < size) : (page_offset += mem.PAGE_SIZE) {
        mem.map_page(virt_min + page_offset, phys_start + page_offset);
    }
    uart.printf("virt_min=0x{x} virt_max=0x{x} size={d}\n", .{ virt_min, virt_max, size });
    uart.printf("Parsing finished! Kernel entry 0x{x}\n", .{header.entry});
    return header.entry;
}

fn main(dtb: u64) void {
    uart.write("Scanning filesystem for kernel file (/boot/kernel)\n");
    const kernel_file = fs.fetch_file("/boot/kernel") catch |err| {
        switch (err) {
            error.FileNotFound => die("Kernel file not found!"),
            error.OutOfMemory => die("Out of Memory! Failed to load kernel..."),
            else => die("An unknown error appear!"),
        }
    };
    uart.write("Scam complete!\n");
    uart.printf("Kernel file found with Size: {d} kb\n", .{kernel_file.size / 1024});
    const pages_order = size_to_order(kernel_file.size);
    const elf_pages = mem.Buddy.alloc_pages(pages_order) orelse die("Out of memory! Failed to allocate pages to kernel file...");
    const elf_buf: []u8 = @as([*]u8, @ptrFromInt(elf_pages))[0..kernel_file.size];

    uart.printf("Require pages with order {d}\n", .{pages_order});
    uart.printf("Buffer location 0x{x}\n", .{elf_pages});
    uart.write("Loading file...\n");
    const bytes_read = kernel_file.load(elf_buf) catch |err| {
        switch (err) {
            error.FileTooLarge => die("Kernel file too large!"),
            error.OutOfMemory => die("Out of memory..."),
            error.DiskReadError => die("Disk read error, failed to load file to RAM memory."),
            else => die("Unknown error appear!"),
        }
    };
    uart.printf("Kernel loaded, {d} bytes read\n", .{bytes_read});
    kernel_file.close();
    const entry_addr = load_elf(elf_buf) catch die("Failed to load elf file...");
    const entry: KernelEntry = @ptrFromInt(entry_addr);
    uart.write("Jumping to kernel...\n");
    entry(dtb);
    die("Jump failed!");
}

inline fn size_to_order(size: u64) u8 {
    const required_pages = (size + mem.PAGE_SIZE - 1) / mem.PAGE_SIZE;
    if (required_pages == 0) return 0;

    var order: u6 = 0;
    while ((@as(usize, 1) << order) < required_pages) {
        order += 1;
    }

    return order;
}

fn die(msg: []const u8) noreturn {
    uart.write("\n");
    uart.write(msg);
    uart.write("\nAborting...\n");
    while (true) {
        asm volatile ("wfi");
    }
}

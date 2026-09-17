# Bootloader walkthrough

This is a code tour of how the bootloader gets from "QEMU turned the CPU on" to
"kernel is running". Everything lives in `bootloader/src/`, and this document
follows that boot path while quoting the actual code, so you can read it next
to the source.

It's not a full manual for ARM64 or ext2 — just a map of *my* bootloader, with
the important bits explained in plain words.

## The big picture

```text
QEMU (virt machine)
  └─ loads boot.bin at 0x40080000
       └─ start.S                      (assembly, the very first bytes)
            ├─ park secondary cores
            ├─ set up stack + FP/SIMD
            ├─ clear .bss
            └─ jump to bootmain
                 ├─ exception table      (trapasm.S + traps.zig)
                 ├─ device tree          (device_tree.zig)
                 ├─ buddy allocator      (memory.zig)
                 ├─ paging + MMU         (paging.zig + start.S)
                 ├─ VirtIO block device  (virtio.zig)
                 ├─ ext2 filesystem      (fs.zig)
                 ├─ read /boot/kernel
                 └─ parse ELF and jump to the kernel
```

## 1. First instructions: `start.S`

Every boot starts at `_start`. The linker script
(`bootloader/linker.ld`) places it at `0x40080000`, which is exactly where
QEMU's `virt` machine loads a raw binary passed with `-kernel`.

QEMU's `-kernel` entry point starts the CPU at EL1 with a flat memory view,
which is all we need — the code below uses EL1 system registers directly. One
very important detail: on AArch64 the entry receives the **device tree pointer
in register `x0`**. We don't know yet how important that is, so we just park it
somewhere safe.

```asm
_start:
  // save the device tree pointer
  mov x19, x0
  // read cpu id, stop slave cores
  mrs x1, mpidr_el1
  and x1, x1, #3
  cbz x1, boot

1: wfe
  b 1b
```

`mpidr_el1` tells us which CPU (affinity level 0) we are. On the `virt` machine
bit 0 tells us the core number, so `and x1, x1, #3` masks it. Core 0 continues
to `boot`; every other core parks in an endless `wfe` loop. One CPU is all we
can handle for now.

Next we need a working stack before calling any function. The stack lives at
the end of a 64 KB `.bss` area (`stack: .space 65536`). We also flip bit 20 of
`cpacr_el1` so the FP/SIMD instructions are enabled for EL1/EL0 — important
because Zig code expects `float` support to just work:

```asm
boot:
  // set top of stack
  ldr x0, =stack_top
  mov sp, x0

  mrs x0, cpacr_el1
  orr x0, x0, #(3 << 20)
  msr cpacr_el1, x0
```

Before jumping to Zig we clear `.bss` (the linker gives us `__bss_start` and
`__bss_end` for the range), print a first "Hello World" over the UART — you can
see it on the serial console — and call `bootmain` with the device tree pointer
in `x0`:

```asm
clear_bss:
  ldr x1, =__bss_start
  ldr x2, =__bss_end
  mov x3, #0
check:
  cmp x1, x2
  b.ge jump
  str x3, [x1], #8
  b check

jump:
  mov x0, x19
  bl bootmain
```

## 2. `bootmain`: the Zig entry point

`bootmain` is the conductor of the whole show. It sets up each subsystem in
order and only then starts looking for the kernel:

```zig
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
```

The order is not random:

1. **Traps first.** If something explodes later, we want a nice message, not a
   silent hang.
2. **Device tree.** We need to know how much RAM exists before we can write a
   memory allocator.
3. **Memory + paging.** RAM management and the MMU must be online because the
   VirtIO registers live at addresses we map ourselves.
4. **VirtIO → disk → filesystem.** Then we can finally fetch the kernel.

## 3. Traps: an exception table that prints

`trapasm.S` installs the vector table (`load_vbar` sets `vbar_el1`) with 128-byte
aligned entries, as AArch64 demands. On an exception the CPU jumps to a stub
that saves all registers, calls a Zig handler, restores, and returns with
`eret`.

```asm
handle_sync_el1:
  savereg
  mov x0, sp
  bl exception_handler
  restorereg
  eret
```

`exception_handler` in `traps.zig` reads `esr_el1` + `far_el1` and tries to
decode the exception class — translation faults, permission faults, alignment,
SVC, and so on. For a bootloader this is mostly a debugging aid, but it saved
my sanity more than once while I was getting paging right.

## 4. Device tree: "how much RAM do we have?"

QEMU passes us a flattened device tree (FDT) — a compact binary description of
the machine. `device_tree.zig` parses two things we care about: **physical
memory** and **VirtIO MMIO slots**.

First the header is validated. The FDT magic is `0xd00dfeed` (big-endian), which
is hard to miss:

```zig
header = @as(*const FdtHeader, @ptrFromInt(address));
const magic = @byteSwap(header.magic);
if (magic != 0xd00dfeed) @panic("Invalid Device Tree magic!");
```

Then the tree is walked token by token. The structure block is a stream of
`BeginNode`, `EndNode`, `Prop`, `Nop` and `StructEnd` tokens:

```zig
switch (token) {
    .BeginNode => {
        // read node name, then:
        if (std.mem.startsWith(u8, name_slice, "memory@")) {
            ptr = parse_memoy_node(header, align4(ptr + len + 1));
            continue;
        }
        if (std.mem.startsWith(u8, name_slice, "virtio_mmio@")) {
            ptr = parse_virtio_node(header, align4(ptr + len + 1));
            continue;
        }
        ...
    },
    ...
}
```

`parse_memoy_node` (yes, the typo in the name is mine) reads the `reg`
property of the `memory@...` node. `reg` is a list of (address, size) pairs.
How many 32-bit cells each field takes is given by the root node's
`#address-cells` and `#size-cells` properties, which we collected while parsing
the root node.

```zig
if (std.mem.eql(u8, prop_name, "reg")) {
    ...
    const base_addr = read_cells(reg_data, word_index, Fdt.root.address_cells);
    word_index += Fdt.root.address_cells;
    const size = read_cells(reg_data, word_index, Fdt.root.size_cells);
    ...
    Fdt.machine_memory = .{ .base = base_addr, .size = size };
}
```

On QEMU's default `virt` machine we get RAM at `0x40000000`, 128 MB — enough
for a hobby.

## 5. Memory: the buddy allocator and the MMU

`mem.init` builds a buddy allocator out of all free physical RAM. The buddy
system only tracks *free* memory: the code, stack, and the device tree buffer
are excluded up front by `init_buddy`, and then the device tree pages are
explicitly reserved after a quick self-test.

```zig
pub fn init(ram_base: u64, ram_limit: u64) void {
    memory_start = ram_base;
    memory_size = ram_limit;
    const dtb_start = dt.Fdt.get_ptr();
    const dtb_size = dt.Fdt.get_size();
    Buddy.init_buddy(memory_start, memory_size, dtb_start, dtb_size);
    uart.write("Reserving Device Tree memory...\n");
    Buddy.reserve(dtb_start, dtb_size);
    ...
    enable_paging(memory_start, memory_size);
}
```

`enable_paging` is where life gets interesting. A root page table (level 0) is
allocated, and every 2 MB of RAM is mapped with a block entry at the same
virtual address as its physical address (an identity map):

```zig
var current_addr = ram_base;
while (current_addr < ram_end) : (current_addr += 0x200000) {
    paging.map_2mb_region(global_l0, current_addr, current_addr, paging.Flags.PAGE_KERNEL_CODE);
}
paging.map_page(global_l0, align_down(uart.UART_BASE, PAGE_SIZE), align_down(uart.UART_BASE, PAGE_SIZE), paging.Flags.PAGE_MMIO);
...
enable_mmu(global_l0);
```

`enable_mmu` in `start.S` programs the MAIR (memory attributes), the TCR
(translation control), sets both `ttbr0_el1` and `ttbr1_el1` to our table, and
flips the M bit of `sctlr_el1`:

```asm
enable_mmu:
  ldr x1, =0xFF00
  msr mair_el1, x1

  ldr x1, =0x290101010
  msr tcr_el1, x1

  msr ttbr0_el1, x0
  msr ttbr1_el1, x0
  isb

  mrs x0, sctlr_el1
  orr x0, x0, #1
  msr sctlr_el1, x0
  isb
  ret
```

From this point on, every address the bootloader uses goes through the page
tables. Since the mapping is identity, the code keeps running happily — but the
MMU is genuinely on.

## 6. VirtIO: finding the hard disk

The device tree parser registered every `virtio_mmio@...` node it found
(`virtio.register_slot`). `virtio.init` maps each device's MMIO region into the
page tables and then looks for a block device:

```zig
fn search_disk() void {
    var i: usize = 0;
    while (i < slot_count) : (i += 1) {
        const slot = &mmio_bases[i];
        const magic = read_reg(slot.base, Reg.MagicValue);
        const device_id = read_reg(slot.base, Reg.DeviceID);
        if (magic == MAGIC and device_id == 2) {
            ...
            global_disk = slot;
            break;
        }
    }
    VirtIO_Block.prepare(global_disk) catch @panic("Failed to prepare VirtIO Block.");
    ...
}
```

The magic value `0x74726976` ("virt") tells us a real VirtIO device lives
there, and `DeviceID == 2` means it's a **block** device. `VirtIO_Block.prepare`
then performs the standard handshake: negotiate features (we claim
`VIRTIO_F_VERSION_1`), write `ACKNOWLEDGE | DRIVER | FEATURES_OK`, and wait for
the device to confirm:

```zig
write_reg(device.base, Reg.DriverFeaturesSel, 1);
write_reg(device.base, Reg.DriverFeatures, 1); // 1 = Bit 32 set (VIRTIO_F_VERSION_1)
write_reg(device.base, Reg.Status, 1 | 2 | 8); // Features Ok.
const status_check = read_reg(device.base, Reg.Status);
if ((status_check & 8) == 0) { /* boot aborted */ }
```

Then queue 0 is configured: a descriptor table, an available ring, and a used
ring, all in RAM we allocated. The physical addresses are written into the
device registers and `QueueReady` is set, followed by `DRIVER_OK`:

```zig
write_reg(device.base, Reg.QueueSel, 0);
write_reg(device.base, Reg.QueueNum, VirtIO_Block.QUEUE_SIZE);
write_reg(device.base, Reg.QueueDescLow, @as(u32, @truncate(desc_addr)));
...
write_reg(device.base, Reg.QueueReady, 1);
write_reg(device.base, Reg.Status, 1 | 2 | 8 | 4);
```

Finally, the disk driver is registered behind a tiny `disk.zig` abstraction
(`read_sectors` / `write_sectors` vtable), so the filesystem code doesn't care
that the disk is actually a VirtIO device.

## 7. The ext2 filesystem

Now for the fun part — reading a real filesystem. `fs.init` reads the first
sectors of the disk and finds the superblock at byte 1024. The magic number
`0xef53` is how ext2 says "yes, I'm ext2":

```zig
const root_disk = disk.get();
Ext2.SECTOR_SIZE = @intCast(root_disk.metadata.sector_size);

if (!root_disk.read_sectors(0, 3, workspace[0 .. 3 * Ext2.SECTOR_SIZE])) @panic("Failed to read sectors 0..2");
const superblock: *Ext2.Superblock = @ptrCast(@alignCast(&workspace[1024]));

if (superblock.signature != 0xef53) return false;
uart.write(" Found EXT2 signature!\n");
if (superblock.file_system_state == 2) return false;

const real_block_size = @as(u32, 1024) << @as(u5, @truncate(superblock.block_size));
Ext2.BLOCK_SIZE = real_block_size;
```

The superblock stores the block size as a log2 value, so a block size of 4096
bytes is stored as `3` (1024 << 3). The "block group descriptor table" starts at
block 2 when the block size is 1024 bytes, otherwise block 1.

To find a file we walk the inode tree. Inode 2 is always the root directory.
`get_inode_by_path` splits the path on `/` and, for each component, reads that
directory's first data block and scans its **directory entries**:

```zig
const DirEntry = extern struct {
    inode: u32,
    rec_len: u16,
    name_len: u8,
    file_type: u8,
};
```

Each directory entry is: the inode number, a record length, the name length,
and the file type. `fetch_inode_symbol` compares entry names against the path
component we're looking for:

```zig
var current_inode_num: u32 = 2;   // inode 2 = root directory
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
```

So `/boot/kernel` becomes: look for `boot` in the root directory, then look
for `kernel` in the `boot` directory. Each inode also carries its file
**size** and an array of 15 block pointers.

## 8. Reading the file contents

`load_inode_file` turns an inode into bytes. ext2 block pointers work in tiers:
the first 12 entries point directly at data blocks, and `blocks[12]` points at
a block containing 1-level indirect pointers:

```zig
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
```

Every data block is read into a scratch buffer and copied into the caller's
buffer, up to the file size. That "FileTooLarge" is my way of saying "I haven't
implemented double-indirect blocks yet" — a kernel ELF fits comfortably in the
direct + single-indirect range, so it works out.

The file is exposed through a tiny VFS layer (`FileDescriptor` with a vtable),
which keeps the rest of the code honest and makes swapping the underlying
filesystem possible later.

## 9. Parsing the kernel ELF

Back in `main()` (in `main.zig`) the plan is:

```zig
const kernel_file = fs.fetch_file("/boot/kernel") catch |err| { ... };
const elf_buf: []u8 = @as([*]u8, @ptrFromInt(elf_pages))[0..kernel_file.size];
const bytes_read = kernel_file.load(elf_buf) catch |err| { ... };
kernel_file.close();
```

The bytes of `/boot/kernel` are now in RAM. `load_elf` validates the ELF magic
(`0x7F 'E' 'L' 'F'`), reads the ELF class and endianness, then scans the
program headers for `PT_LOAD` segments to learn the virtual address range the
binary wants to live at:

```zig
if (!std.mem.eql(u8, raw_ehdr.e_ident[0..4], elf.MAGIC)) return error.InvalidMagic;
...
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
```

A contiguous chunk of physical memory is allocated for the kernel image, and
each segment is copied at its correct offset:

```zig
const phys_start = mem.Buddy.alloc_pages(pages_order) orelse return error.OutOfMemory;
const buffer: []u8 = @as([*]u8, @ptrFromInt(phys_start))[0..size];
@memset(buffer, 0);
...
const phys_addr = phys_start + (phdr.p_vaddr - virt_min);
if (phdr.p_filesz > 0) {
    const src = kernel_data[phdr.p_offset..][0..phdr.p_filesz];
    const dst: [*]u8 = @ptrFromInt(phys_addr);
    @memcpy(dst[0..phdr.p_filesz], src);
}
```

Almost done. The kernel is linked at a **higher-half virtual address**
(`0xFFFFFFFF80000000`), so before jumping we have to map that virtual range to
the physical pages we just filled. One 4 KB page at a time:

```zig
var page_offset: usize = 0;
while (page_offset < size) : (page_offset += mem.PAGE_SIZE) {
    mem.map_page(virt_min + page_offset, phys_start + page_offset);
}
...
return header.entry;
```

## 10. The jump

Back in `main()`, the ELF entry point becomes a function pointer and we call it
with the device tree pointer, exactly like the CPU gave it to us at `_start`:

```zig
const entry_addr = load_elf(elf_buf) catch die("Failed to load elf file...");
const entry: KernelEntry = @ptrFromInt(entry_addr);
uart.write("Jumping to kernel...\n");
entry(dtb);
die("Jump failed!");
```

The bootloader's work is done. From here the kernel's own `entry.S` takes
over: it parks secondary cores, sets up its own stack, and calls `kernelmain`,
which installs its own trap handlers, builds a higher-half mapping, and (for
now) goes to sleep in an idle loop.

## Putting it all together

If you run `make run`, you should see the whole journey on the serial console.
Roughly, in order:

```text
Hello World from ARM64 hardware!     <- start.S
Boot main!                           <- bootmain
Exception Table loaded!              <- traps
Device Tree Address: 0x44000000      <- QEMU gave us the FDT in x0
Reading Device Tree...               <- device_tree.zig
Machine Memory: Start 0x40000000...  <- RAM discovered
Initializing Buddy Allocator...      <- memory.zig
Enabling paging... / MMU enabled!    <- identity map + sctlr_el1.M
Initializing VirtIO slots...         <- virtio.zig
Disk device found, index: 31...      <- the block device
Found EXT2 signature!                <- fs.zig (superblock magic 0xef53)
Scanning filesystem for kernel...    <- fetching /boot/kernel
Jumping to kernel...                 <- the handoff
=== Reached kernel main! ===         <- kernel/src/main.zig
```

## Known limits (so you don't get surprised)

- The ext2 driver reads files made of direct + single-indirect blocks only.
  Double/triple indirect would be needed for bigger files.
- The bootloader assumes the kernel is a 64-bit, little-endian ELF.
- Secondary CPU cores are parked and never used — by the bootloader *or* by the
  kernel.
- Everything assumes QEMU's `virt` machine. YMMV on real hardware.
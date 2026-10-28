# ARM64 Handoff

Hi! This is my hobby project: a tiny bootloader (and the very beginning of a
kernel) for ARM64, written mostly in Zig with a bit of assembly. It's nothing
official, nothing production-ready — just me learning how a bare-metal ARM64
machine actually boots, one step at a time.

This is also the first time I've built a boot process of my own from scratch.
No GRUB, no ready-made bootloader to hide behind: the "CPU turned on" to "my
code is running" handoff is entirely mine. I tried similar things on x86
before, but there only the kernel was really mine — everything that came
before it belonged to someone else, and I didn't have much control over it.
Here I get to own the whole chain, which is exactly what I wanted.

One more thing about me: I'm just an enthusiast who likes hardware and
low-level stuff. This repo is me learning out loud, not a serious product —
so please don't expect polished engineering.

## The honest summary

There is **no real operating system here yet**. What exists is a bootloader
that:

1. boots on QEMU's ARM64 `virt` machine,
2. parses the device tree QEMU hands us,
3. turns on the MMU and sets up page tables,
4. finds a hard disk hanging off a VirtIO block device,
5. reads an **ext2** filesystem from that disk,
6. finds a kernel ELF file at `/boot/kernel`,
7. loads it into RAM and jumps into it.

The kernel on the other side is still very young: it initializes its own memory
layout, a heap, and exception handling — and then pretty much idles. No
processes, no scheduler, no user space, no glory.

## How booting works (the short version)

- QEMU starts the machine and loads `boot.bin` at `0x40080000`.
- `bootloader/src/start.S` saves the device tree pointer, parks the secondary
  CPU cores, sets up a stack, and jumps into Zig (`bootmain`).
- `bootmain` installs the exception vector table, then reads the device tree to
  discover the physical RAM layout.
- The buddy allocator takes over RAM management, and the MMU is switched on with
  a simple linear (identity) mapping of all memory.
- The device tree is also used to find the VirtIO MMIO devices. We scan them,
  find the block device, and complete the VirtIO handshake.
- With a disk in hand, the bootloader initializes the **ext2** filesystem
  (superblock at byte 1024, magic `0xef53`).
- It walks `/boot/kernel` inode by inode, reads the file into RAM, and parses
  the ELF headers.
- The ELF's loadable segments are copied to freshly allocated pages, the
  kernel's virtual address range is mapped, and we jump to its entry point.

For the line-by-line version with code snippets, see
[`docs/bootloader-walkthrough.md`](docs/bootloader-walkthrough.md).

## What's inside

```text
bootloader/             the bootloader (Zig + assembly)
  src/start.S           the very first instructions
  src/main.zig          bootmain: orchestrates the boot
  src/device_tree.zig   device tree parser
  src/memory.zig        buddy allocator + paging setup
  src/paging.zig        AArch64 4-level page tables
  src/virtio.zig        VirtIO block driver
  src/fs.zig            ext2 filesystem driver
  src/uart.zig          serial output (PL011)

kernel/                 the early kernel (traps, memory, heap, GIC)
filesystem-model/       this folder becomes the ext2 disk image
filesystem.img          the generated disk image (make creates it)
Makefile                everything is driven from here
```

(There's also a small `bootloader/disk-model/` used by the bootloader's own
Makefile — it's the ancestor of the top-level one.)

## Building and running

You need:

- Zig (I use 0.15, nearby versions should be fine)
- `qemu-system-aarch64`
- `e2fsprogs` (for `mke2fs` and `debugfs`)

Then:

```sh
make          # build bootloader + kernel, create the ext2 disk, inject the kernel
make run      # boot it in QEMU
```

The serial console prints the bootloader's progress ("Hello World from ARM64
hardware!" onward) and finally the kernel's own messages, before it settles
into its idle loop.

## What works and what doesn't

**Working:**

- Device tree parsing (memory layout, VirtIO MMIO slots)
- Buddy allocator for physical pages
- AArch64 paging + MMU enable, linear mapping of RAM
- UART output (PL011)
- VirtIO block device (read/write sectors)
- ext2 filesystem driver (path walking, inode lookup, direct + single-indirect
  block pointers)
- ELF loader for the kernel (64-bit, little-endian)
- Basic kernel bits: exception vectors, higher-half paging, heap, early GIC setup

**Not yet:**

- No scheduling, no processes, no user mode
- Secondary CPU cores are parked forever (`wfe`)
- The ext2 driver doesn't handle double/triple-indirect blocks — big files
  will just fail to load
- No real hardware beyond what QEMU gives us

## Known quirks

- You'll see **"Scam complete!"** in the logs. I meant "Scan complete!". I was
  tired, it's now part of the boot sequence's personality, and I refuse to fix
  it.
- The kernel is a *higher-half* binary (it links at `0xFFFFFFFF80000000`),
  which makes the jump from the bootloader's low mapping a little dramatic.
  The kernel remaps memory itself right after the handoff.
- Everything is tuned for QEMU's `virt` machine. On real hardware it would need
  real drivers and a real bootstrap.

## Why all this?

I got curious about what happens between "power on" and "kernel starts". The
best way to learn was to write it myself. If you're poking around, I hope it's
useful — feel free to steal ideas, fix my typos, or say hi.

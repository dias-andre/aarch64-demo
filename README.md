# AArch64 Demo

![Zig](https://img.shields.io/badge/Zig-0.15.2-F7A41D?logo=zig&logoColor=white)
![AArch64](https://img.shields.io/badge/arch-AArch64-0091BD?logo=arm&logoColor=white)
![QEMU](https://img.shields.io/badge/QEMU-virt-FF6600?logo=qemu&logoColor=white)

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

## Features

- custom bootloader (no GRUB)
- MMU and paging
- higher-half kernel
- block device: virtio-blk
- file system: ext2
- ELF loader
- Device Tree parsing
- buddy allocator and kernel heap
- exception handling
- UART output

## Building and running

You need:

- Zig 0.15.2 (other versions may not build, since Zig still changes between releases)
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

## Documentation

- [Roadmap](ROADMAP.md)
- [Bootloader walkthrough](docs/bootloader-walkthrough.md)
- [The VirtIO driver, explained from zero](docs/virtio.md)

## Inspiration

I started this project by studying
[k-mrm/xv6-aarch64](https://github.com/k-mrm/xv6-aarch64), an AArch64 port of
MIT's xv6 teaching OS, written in C and released under the MIT license.

## Why all this?

I got curious about what happens between "power on" and "kernel starts". The
best way to learn was to write it myself. If you're poking around, I hope it's
useful — feel free to steal ideas, fix my typos, or say hi.

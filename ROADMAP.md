# Roadmap

Where AArch64 Demo is going. This is a study project: the order may change,
and there are no deadlines.

## Working today

- [x] Bootloader: MMU, VirtIO disk, ext2, ELF loading
- [x] Kernel in the higher half, with its own page tables
- [x] Physical page allocator (buddy) and a first kernel heap
- [x] Exception handlers for kernel faults

## 1. Fix the foundations

- [x] Add the missing SError slot in the exception vector table (`trapasm.S`)
- [x] Add `dsb` / `isb` after changing page tables with the MMU on

## 2. Interrupts and timer

- [ ] Map the GIC registers
- [ ] Initialize the GIC and enable the timer interrupt (INTID 30)
- [ ] Handle the IRQ: acknowledge, re-arm the timer, end of interrupt
- [ ] Fix `clearPending` in `gic.zig` (write only the target bit)

**Done when:** the kernel prints a message on every timer tick.

## 3. A better heap

- [ ] Allocate more than one page at a time
- [ ] Merge free blocks with both neighbours
- [ ] Add a stress test

**Done when:** large allocations and frees work repeatedly.

## 4. Multitasking

- [ ] Task structure and one stack per task
- [ ] Context switch
- [ ] Round-robin scheduler driven by the timer
- [ ] Make locks safe to use with interrupts

**Done when:** two kernel tasks take turns printing.

## 5. Userspace

- [ ] Stop depending on the bootloader's `TTBR0` tables
- [ ] Page permissions (code read-only, data not executable)
- [ ] Run a program in EL0
- [ ] First system call (`svc`)

**Done when:** a user program prints through a system call.

## Later

- [ ] Find devices through the Device Tree (`compatible`) instead of fixed addresses
- [ ] VirtIO driver in the kernel (see [the VirtIO guide](docs/virtio.md))
- [ ] Load kernels larger than 268 KB (ext2 double indirect blocks)
- [ ] `make test`: boot in QEMU and check the log
- [ ] Enable caches
- [ ] Use more than one CPU core
- [ ] Run on real hardware

## Final goal: a simple shell

A tiny shell over the serial console (UART). It comes last because it needs
almost everything above, plus a filesystem.

- [ ] Read characters from the UART (polling first, interrupts later)
- [ ] VirtIO driver and ext2 reading in the kernel
- [ ] System calls for console input/output, files and processes
- [ ] Load and run programs from disk
- [ ] Line editing (echo, backspace, enter) and command parsing
- [ ] A few commands: `help`, `echo`, `ls`, `cat`

**Done when:** you can type `ls` in the QEMU terminal and see the files.

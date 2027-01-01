# VirtIO block driver, explained from zero

This guide explains `virtio.zig`. You do not need to know anything about disks.

## 1. The problem

Your program runs in memory (RAM). RAM is fast, but it forgets everything when
the power goes off. The kernel file lives on a **disk**, which remembers.

The CPU cannot reach into the disk and read it like a variable. It has to **ask**
the disk to copy some data into RAM.

## 2. The restaurant

Think of a restaurant:

| Restaurant | Computer |
|---|---|
| You, the customer | The driver (our code) |
| The kitchen | The device (the disk) |
| The table | RAM, which both can see |
| The order slip | A request |
| Ringing the bell | Writing to `QueueNotify` |

You do not walk into the kitchen. You write an order, leave it on the table,
ring the bell and wait for the food.

VirtIO is a set of rules for how to leave those orders. It is used by virtual
machines: the "disk" is really QEMU pretending to be one.

## 3. Talking to the device: registers

The device has **registers**: special memory addresses that are not really
memory. Writing to one is like pressing a button on the device. This is called
**MMIO** (memory-mapped I/O), and it is why the code uses `volatile`: the
compiler must not skip or reorder those reads and writes.

QEMU's `virt` machine has 32 VirtIO "slots". The driver looks at each one:

- `MagicValue` must be `0x74726976` (the text "virt")
- `DeviceID` must be `2`, which means "block device" (a disk)

## 4. The handshake

Before the first order, both sides agree on the rules (`prepare`):

1. The driver says which features it wants (here: `VERSION_1`, the modern protocol).
2. The driver sets `FEATURES_OK` and reads it back to see if the device agreed.
3. The driver tells the device **where in RAM** the queue lives.
4. The driver sets `DRIVER_OK`. Now orders can be sent.

## 5. Sectors

A disk is a very long row of numbered boxes. Each box holds **512 bytes** and is
called a **sector**. You cannot ask for one byte: you ask for whole boxes.

"Read 2 sectors starting at sector 10" gives you 1024 bytes.

## 6. The three lists of the queue

The table is organised in three areas. Together they are called a **virtqueue**.

| Area | Who writes | Meaning |
|---|---|---|
| Descriptor table (`desc`) | Driver | "Here is a piece of memory" |
| Available ring (`avail`) | Driver | "New order, it starts at descriptor N" |
| Used ring (`used`) | Device | "Order N is done" |

A **ring** is a list that wraps around: after the last position comes the first
one again. `idx` counts how many entries were ever added, and `idx % 256` gives
the position.

### A read request is a chain of 3 descriptors

```
desc[0]  header  "I want to READ, sector 10"   device reads it
   | next
desc[1]  buffer  "put the data here"           device writes it
   | next
desc[2]  status  "tell me if it worked"        device writes it
```

- `NEXT` means "the order continues in another descriptor".
- `WRITE` means "the **device** writes here". It is always from the device's
  point of view. So a disk *read* uses `WRITE` on the data buffer, and a disk
  *write* does not.

## 7. One read, step by step (`read_sectors`)

1. Fill in the 3 descriptors.
2. Put `0` (the first descriptor of the chain) in the available ring.
3. Memory barrier (`dmb`).
4. Increase `avail.idx`.
5. Memory barrier again.
6. Write to `QueueNotify` (ring the bell).
7. Wait until `used.idx` changes.
8. Check the status byte. `0` means success.

**Why the barriers?** A CPU may make memory writes visible in a different order
from the one in your code. Without a barrier, the device could see the new
`avail.idx` before the order itself, like a bell ringing before the slip is on
the table.

**Polling:** step 7 is a loop that keeps looking. It is simple. An operating
system would usually wait for an **interrupt** and do other work meanwhile.

## 8. A bug we had: overlapping areas

With 256 entries the areas need this much space:

| Area | Formula | Size |
|---|---|---|
| `desc` | 16 × 256 | 4096 bytes |
| `avail` | 6 + 2 × 256 | 518 bytes |
| `used` | 6 + 8 × 256 | 2054 bytes |

The old code placed `used` at byte 2048 and `avail` at byte 3072, both **inside**
the descriptor table. Small kernels booted fine, because only descriptors 0 to 2
were in use. On the 128th request, the device's entry in `used` landed on top of
`avail.idx` and reset it to 0. QEMU reported:

```
Guest moved used index from 128 to 1
```

and the driver waited forever. The fixed layout is:

```
0            4096     4616                6670       8192
|--- desc ----|- avail -|------ used ------|-- free --|
```

Lesson: when hardware shares memory with you, **calculate every size and
alignment**. A wrong layout can work for a long time before it fails.

## 9. What this driver does not do yet

- The specification's start-up sequence also resets the device and sets
  `ACKNOWLEDGE` and `DRIVER` first. This code skips those steps.
- It does not check `QueueNumMax` before choosing 256 entries.
- The wait loop has no timeout, so a device error freezes the boot.
- There is no barrier between seeing `used.idx` change and reading the results.
- Only one request can be in flight at a time.

These are good exercises.

## 10. From VirtIO to real hardware

The ideas you learned here come back in real disk controllers:

| Here | Real hardware |
|---|---|
| Registers (MMIO) | The same, often found through PCIe |
| Queue in RAM | NVMe has submission and completion queues |
| `QueueNotify` | "Doorbell" registers |
| Device writes into your buffer | **DMA** (direct memory access) |

Things that become harder on real hardware:

- **Caches:** the device may not see what is in the CPU cache, so you may have to
  clean or invalidate it. This project runs with caches off.
- **Addresses:** the device needs physical addresses (or IOMMU addresses), not
  your virtual ones.
- **Timing and errors:** real devices are slow to start, fail and need timeouts.
- **Documentation:** you live with the datasheet.

A possible path:

1. Finish the items in section 9.
2. Write an NVMe driver on QEMU (`-device nvme`). It is a real standard, and you
   can debug it in a virtual machine.
3. Try an SD card controller on a board such as a Raspberry Pi.

## Reference

[VirtIO 1.2 specification](https://docs.oasis-open.org/virtio/virtio/v1.2/virtio-v1.2.html):
virtqueues are in section 2.7 and block devices in section 5.2.

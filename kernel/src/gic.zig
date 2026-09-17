const kmem = @import("./memory.zig");
const uart = @import("./uart.zig");

const GICD_BASE: usize = kmem.HF_OFFSET + 0x08000000;
const GICC_BASE: usize = kmem.HF_OFFSET + 0x08010000;

const GICC_PMR_PRIO_LOW: u32 = 0xff;
const GICC_BPR_NO_GROUP: u32 = 0x00;

const GICD_IPRIORITY_SIZE: u32 = 4;
const GICD_IPRIORITY_BITS: u32 = 8;
const GICD_ICFGR_SIZE: u32 = 16;
const GICD_ICFGR_BITS: u32 = 2;
const GICD_ISENABLER_SIZE: u32 = 32;

// ============================================================================
// Distributor Registers (GICD) - Global
// ============================================================================
const GICD_CTLR: *volatile u32 = @ptrFromInt(GICD_BASE);
const GICD_ISENABLER: [*]volatile u32 = @ptrFromInt(GICD_BASE + 0x0100);
const GICD_ICEPENDR: [*]volatile u32 = @ptrFromInt(GICD_BASE + 0x0280);
const GICD_ICFGR: [*]volatile u32 = @ptrFromInt(GICD_BASE + 0x0c00);

// ============================================================================
// CPU Interface Registers (GICC)
// ============================================================================
const GICC_CTLR: *volatile u32 = @ptrFromInt(GICC_BASE);
const GICC_PMR: *volatile u32 = @ptrFromInt(GICC_BASE + 0x0004);
const GICC_BPR: *volatile u32 = @ptrFromInt(GICC_BASE + 0x0008);

const GICC_IAR: *volatile u32 = @ptrFromInt(GICC_BASE + 0x000C);
const GICC_EOIR: *volatile u32 = @ptrFromInt(GICC_BASE + 0x0010);

pub fn init() void {
    uart.write("Enable GIC distributor and CPU interface controller...\n");
    GICD_CTLR.* = 1;
    GICC_CTLR.* = 1;
    GICC_PMR.* = GICC_PMR_PRIO_LOW;
    GICC_BPR.* = GICC_BPR_NO_GROUP;
}

pub fn enableInterrupt(interrupt: u32) void {
    const index = interrupt / GICD_ISENABLER_SIZE;
    const bit = interrupt % GICD_ISENABLER_SIZE;
    const shift = @as(u5, @intCast(bit));
    GICD_ISENABLER[index] = GICD_ISENABLER[index] | (@as(u32, 1) << shift);
}

pub fn getInterrupt() u32 {
    return GICC_IAR.*;
}

pub fn sendEOI(interrupt: u32) void {
    GICC_EOIR.* = interrupt;
}

pub fn clearPending(interrupt: u32) void {
    const index = interrupt / 32;
    const bit = interrupt % 32;
    const shift = @as(u5, @intCast(bit));
    GICD_ICEPENDR[index] = GICD_ICEPENDR[index] | (@as(u32, 1) << shift);
}

pub fn setConfig(interrupt: u32, config: u32) void {
    const shift = @as(u5, @intCast((interrupt % GICD_ICFGR_SIZE) * GICD_ICFGR_BITS));
    const index = interrupt / GICD_ICFGR_SIZE;

    var value = GICD_ICFGR[index];

    value &= ~(@as(u32, 0x03) << shift);

    value |= config << shift;

    GICD_ICFGR[index] = value;
}

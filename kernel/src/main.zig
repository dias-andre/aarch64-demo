const uart = @import("./uart.zig");

export fn kernelmain(dtb: u64) linksection(".text") noreturn {
    _ = dtb;
    uart.write("Reached kernel main!");
    while (true) {}
}

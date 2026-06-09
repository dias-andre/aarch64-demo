const std = @import("std");
const UART_BASE: u64 = 0x09000000;
const UART_PTR: *volatile u8 = @ptrFromInt(UART_BASE);

const UartFailed = error{};

pub const UartWriter = struct {
    interface: std.Io.Writer,

    pub fn init() UartWriter {
        return .{
            .interface = .{
                .buffer = &.{},
                .vtable = &.{
                    .drain = &drain,
                },
            },
        };
    }

    fn drain(w: *std.Io.Writer, data: []const []const u8, splat: usize) UartFailed!usize {
        _ = splat;
        _ = w;
        const bytes = data[0];
        for (bytes) |byte| {
            send_char(byte);
        }
        return bytes.len;
    }
};

fn send_char(c: u8) void {
    UART_PTR.* = c;
}

var writer: std.Io.Writer = undefined;

pub fn init() void {
    writer = UartWriter.init().interface;
}

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    writer.print(fmt, args) catch @panic("Failed to print with UART Writer.");
}

pub fn write(str: []const u8) void {
    writer.write(str);
}

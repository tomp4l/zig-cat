const std = @import("std");
const cat = @import("cat");

const BUFFER_SIZE = cat.BUFFER_SIZE;
const BUFFER_ALIGN = cat.BUFFER_ALIGN;

pub fn main() !void {
    var args = std.process.args();
    var gpa = std.heap.GeneralPurposeAllocator(.{}).init;
    defer _ = gpa.deinit();
    defer _ = gpa.detectLeaks();

    const allocator = gpa.allocator();

    var arg_array_list = try std.ArrayList([]const u8).initCapacity(allocator, args.inner.count);
    defer arg_array_list.deinit(allocator);

    _ = args.skip();
    while (args.next()) |arg| {
        try arg_array_list.appendBounded(arg);
    }

    var stdout_buffer: [BUFFER_SIZE]u8 align(BUFFER_ALIGN) = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buffer);
    var stdin_buffer: [BUFFER_SIZE]u8 align(BUFFER_ALIGN) = undefined;
    var stdin_reader = std.fs.File.stdin().reader(&stdin_buffer);
    var stderr_buffer: [BUFFER_SIZE]u8 align(BUFFER_ALIGN) = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buffer);

    const exit = try cat.cat(allocator, arg_array_list.items, &stdin_reader.interface, &stdout_writer.interface, &stderr_writer.interface);

    std.posix.exit(exit);
}

test {
    std.testing.refAllDecls(@This());
}

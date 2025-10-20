const std = @import("std");
const Child = std.process.Child;
const Term = Child.Term;
const ArrayList = std.ArrayList;

const build_options = @import("build_options");
const exe_path = build_options.cli_exe_path;

const allocator = std.testing.allocator;

fn startProcess(N: comptime_int, path: []const u8, args: [N][]const u8) !Child {
    const all_args: [N + 1][]const u8 = .{path} ++ args;
    var process = std.process.Child.init(&all_args, allocator);
    process.stdout_behavior = .Pipe;
    process.stderr_behavior = .Pipe;
    process.stdin_behavior = .Pipe;

    try process.spawn();
    try process.waitForSpawn();

    return process;
}

fn waitForProcess(process: *std.process.Child) !Term {
    const term = try process.wait();
    return term;
}

fn compareProcessesWithStdin(N: comptime_int, args: [N][]const u8, stdin: []const u8) !void {
    var process = try startProcess(N, exe_path, args);
    var reference = try startProcess(N, "cat", args);

    try process.stdin.?.writeAll(stdin);
    process.stdin.?.close();
    process.stdin = null;

    try reference.stdin.?.writeAll(stdin);
    reference.stdin.?.close();
    reference.stdin = null;

    var process_stdout = try ArrayList(u8).initCapacity(allocator, 1024);
    defer process_stdout.deinit(allocator);
    var process_stderr = try ArrayList(u8).initCapacity(allocator, 1024);
    defer process_stderr.deinit(allocator);
    try process.collectOutput(allocator, &process_stdout, &process_stderr, 1024 * 1024);

    var reference_stdout = try ArrayList(u8).initCapacity(allocator, 1024);
    defer reference_stdout.deinit(allocator);
    var reference_stderr = try ArrayList(u8).initCapacity(allocator, 1024);
    defer reference_stderr.deinit(allocator);
    try reference.collectOutput(allocator, &reference_stdout, &reference_stderr, 1024 * 1024);

    const term1 = try waitForProcess(&reference);
    const term2 = try waitForProcess(&process);

    switch (term1) {
        .Exited => |t1| {
            switch (term2) {
                .Exited => |t2| {
                    try std.testing.expectEqual(t1, t2);
                },
                else => return error.ProcessDidNotExitNormally,
            }
        },
        else => return error.ProcessDidNotExitNormally,
    }

    try std.testing.expectEqualStrings(reference_stdout.items, process_stdout.items);
    try std.testing.expectEqualStrings(reference_stderr.items, process_stderr.items);
}

fn compareProcesses(N: comptime_int, args: [N][]const u8) !void {
    return compareProcessesWithStdin(N, args, "");
}

test {
    try compareProcesses(1, .{"./test/example/non-existent.txt"});
    try compareProcesses(1, .{"./test/example/random.txt"});
    try compareProcesses(2, .{ "./test/example/random.txt", "./test/example/random.txt" });
    try compareProcesses(2, .{ "-E", "./test/example/all.txt" });
    try compareProcesses(2, .{ "-A", "./test/example/random.txt" });
    try compareProcesses(2, .{ "-A", "./test/example/all.txt" });
    try compareProcesses(2, .{ "-n", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-b", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-t", "./test/example/random.txt" });
    try compareProcesses(2, .{ "-T", "./test/example/random.txt" });
    try compareProcesses(2, .{ "-v", "./test/example/random.txt" });
    try compareProcesses(2, .{ "-s", "./test/example/lines.txt" });
    try compareProcesses(3, .{ "-s", "./test/example/lines.txt", "-A" });
    try compareProcesses(2, .{ "-sA", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "--squeeze-blank", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "--unknown", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-abc", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-sn", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-sb", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-bn", "./test/example/lines.txt" });
    try compareProcesses(2, .{ "-nb", "./test/example/lines.txt" });
    try compareProcesses(3, .{ "-n", "./test/example/lines.txt", "./test/example/lines.txt" });
    try compareProcesses(1, .{"/tmp/"});
    try compareProcesses(1, .{"/root/.ssh/id_rsa"});
    try compareProcesses(2, .{ "--", "-a" });

    try compareProcessesWithStdin(0, .{}, "test input");
    try compareProcessesWithStdin(2, .{ "./test/example/random.txt", "-" }, "test input");
    try compareProcessesWithStdin(3, .{ "-", "./test/example/lines.txt", "-n" }, "test input");
}

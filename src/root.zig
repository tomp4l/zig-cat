const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Reader = Io.Reader;
const Writer = Io.Writer;
const ArrayList = std.ArrayList;

const ExitCode = u8;
const assert = std.debug.assert;

pub const BUFFER_SIZE: usize = 128 * 1024;
pub const BUFFER_ALIGN: usize = 1 << 12;

const LineState = struct {
    number: usize = 1,
    at_start: bool = true,
    prev_was_blank: bool = false,
};

const TransformWriter =
    struct {
        sink: *Writer,
        options: ParsedArgs,
        writer: Writer = .{
            .buffer = &.{},
            .vtable = &v_table,
        },

        const v_table: Writer.VTable = .{
            .drain = drain,
            .flush = Writer.noopFlush,
        };

        fn drain(w: *Writer, bytes: []const []const u8, splat: usize) Writer.Error!usize {
            var self: *@This() = @fieldParentPtr("writer", w);
            var total_written: usize = 0;

            for (bytes) |b| {
                total_written += try self.writeBytes(b);
            }

            if (splat > 1) {
                const last = bytes[bytes.len - 1];
                for (1..splat) |_| {
                    total_written += try self.writeBytes(last);
                }
            }

            return total_written;
        }

        fn writeBytes(self: *@This(), bytes: []const u8) !usize {
            const options = self.options;
            const dest = self.sink;

            var total_written: usize = 0;
            for (bytes) |b| {
                if (options.show_tabs and b == '\t') {
                    try dest.writeAll("^I");
                } else if (options.show_non_printing) {
                    if (b >= 0 and b <= 31 and b != '\n' and b != '\t') {
                        try dest.writeAll("^");
                        try dest.writeByte(b + 64);
                    } else if (b == 127) {
                        try dest.writeAll("^?");
                    } else if (b >= 128 and b <= 159) {
                        try dest.writeAll("M-^");
                        try dest.writeByte(b - 64);
                    } else if (b >= 160 and b <= 254) {
                        try dest.writeAll("M-");
                        try dest.writeByte(b - 128);
                    } else if (b == 255) {
                        try dest.writeAll("M-^?");
                    } else {
                        try dest.writeByte(b);
                    }
                } else {
                    try dest.writeByte(b);
                }
                total_written += 1;
            }
            return total_written;
        }
    };

fn transformWrite(options: ParsedArgs, source_or_file: anytype, dest: *Writer, state: *LineState) !void {
    const is_file = @TypeOf(source_or_file) == *std.fs.File.Reader;

    if (options.isSimple()) {
        if (is_file) {
            _ = try dest.sendFileAll(source_or_file, .unlimited);
        } else {
            _ = try source_or_file.streamRemaining(dest);
        }
        return;
    }

    const source: *Reader = if (is_file) &source_or_file.interface else source_or_file;

    var tw_rewrite_bytes: TransformWriter = undefined;
    var transformed_writer: *Writer = undefined;

    if (!options.rewritesBytes()) {
        transformed_writer = dest;
    } else {
        tw_rewrite_bytes = TransformWriter{
            .sink = dest,
            .options = options,
        };
        transformed_writer = &tw_rewrite_bytes.writer;
    }

    if (!options.modifiesLines()) {
        while (true) {
            source.fillMore() catch |err|
                if (err == error.EndOfStream) {
                    break;
                } else {
                    return err;
                };
            _ = try transformed_writer.writeAll(source.buffered());
        }
        return;
    }

    while (true) {
        const b = source.peek(1) catch |err|
            if (err == error.EndOfStream) {
                return;
            } else {
                return err;
            };

        const is_blank = b[0] == '\n';

        if (options.squeeze_blank and is_blank and state.prev_was_blank) {
            _ = try source.discardShort(1);
            continue;
        }
        state.prev_was_blank = is_blank;

        if (state.at_start) {
            if ((options.number and !options.number_nonblank) or (options.number_nonblank and !is_blank)) {
                try dest.print("{d: >6}\t", .{state.number});
                state.number += 1;
            }
        }

        state.at_start = false;
        _ = source.streamDelimiter(transformed_writer, '\n') catch |err|
            if (err == error.EndOfStream) {
                return;
            } else {
                return err;
            };
        state.at_start = true;

        _ = try source.discardShort(1);

        if (options.show_ends) {
            try dest.writeAll("$");
        }

        try transformed_writer.writeByte('\n');
    }
}

pub fn cat(allocator: Allocator, args: [][]const u8, stdin: *Reader, stdout: *Writer, stderr: *Writer) !ExitCode {
    defer stdout.flush() catch {};
    defer stderr.flush() catch {};
    var exit_code: ExitCode = 0;

    const parsed_args = parseArgs(allocator, args, stderr, stdout) catch |err| switch (err) {
        error.HelpDisplayed => return 0,
        error.InvalidArg => return 1,
        else => return err,
    };
    defer allocator.free(parsed_args.inputs);
    var buffer: [BUFFER_SIZE]u8 align(BUFFER_ALIGN) = undefined;

    // Line numbering state that persists across files
    var line_state = LineState{};

    for (parsed_args.inputs) |input| {
        switch (input) {
            .stdin => {
                try transformWrite(parsed_args, stdin, stdout, &line_state);
            },
            .file => |file_name| {
                const file = std.fs.cwd().openFile(file_name, .{ .mode = .read_only }) catch |err| {
                    const msg = switch (err) {
                        error.FileNotFound => try notFoundError(allocator, file_name),
                        error.AccessDenied => try std.fmt.allocPrint(allocator, "cat: {s}: Permission denied", .{file_name}),
                        else => try std.fmt.allocPrint(allocator, "cat: {s}: {any}", .{ file_name, err }),
                    };
                    defer allocator.free(msg);
                    try stderr.writeAll(msg);
                    try stderr.writeAll("\n");
                    try stderr.flush();
                    exit_code = 1;
                    continue;
                };
                defer file.close();

                const stat = try file.stat();
                if (stat.kind == .directory) {
                    try stderr.print("cat: {s}: Is a directory\n", .{file_name});
                    exit_code = 1;
                    continue;
                }

                var reader = file.readerStreaming(&buffer);
                try transformWrite(parsed_args, &reader, stdout, &line_state);
            },
        }
        try stdout.flush();
    }

    return exit_code;
}

const Input = union(enum) {
    file: []const u8,
    stdin: void,
};

const ParsedArgs = struct {
    inputs: []Input,
    show_non_printing: bool = false,
    show_ends: bool = false,
    show_tabs: bool = false,
    number_nonblank: bool = false,
    number: bool = false,
    squeeze_blank: bool = false,

    fn isSimple(self: ParsedArgs) bool {
        return !self.modifiesLines() and !self.rewritesBytes();
    }

    fn rewritesBytes(self: ParsedArgs) bool {
        return self.show_non_printing or self.show_tabs;
    }

    fn modifiesLines(self: ParsedArgs) bool {
        return self.show_ends or self.number_nonblank or self.number or self.squeeze_blank;
    }
};

fn setOption(options: *ParsedArgs, arg: u8, allocator: Allocator, stderr: *Writer) !void {
    switch (arg) {
        'A' => {
            options.show_ends = true;
            options.show_non_printing = true;
            options.show_tabs = true;
            return;
        },
        'E' => {
            options.show_ends = true;
            return;
        },
        'n' => {
            options.number = true;
            return;
        },
        'b' => {
            options.number_nonblank = true;
            return;
        },
        't' => {
            options.show_non_printing = true;
            options.show_tabs = true;
            return;
        },
        'T' => {
            options.show_tabs = true;
            return;
        },
        'v' => {
            options.show_non_printing = true;
            return;
        },
        's' => {
            options.squeeze_blank = true;
            return;
        },
        'u' => {
            // -u is ignored; POSIX compatibility
            return;
        },
        else => {
            try outputErrorLineAndFree(allocator, try invalidOptionError(allocator, arg), stderr);
            try suggestHelp(stderr);
            try stderr.flush();
            return error.InvalidArg;
        },
    }
}

fn parseArgs(allocator: Allocator, args: [][]const u8, stderr: *Writer, stdout: *Writer) !ParsedArgs {
    // Initialise with capacity of args.len, will not exceed this (unless empty)
    var inputs = try ArrayList(Input).initCapacity(allocator, args.len);
    errdefer inputs.deinit(allocator);
    var parsed = ParsedArgs{ .inputs = undefined };
    var parse_args = true;
    for (args) |arg| {
        if (arg.len == 0) {
            continue;
        }
        if (std.mem.eql(u8, "-", arg)) {
            // inputs initialised to length of args
            inputs.appendAssumeCapacity(.stdin);
            continue;
        }
        if (std.mem.eql(u8, "--", arg)) {
            // All following args are files
            parse_args = false;
            continue;
        }
        if (arg[0] == '-' and parse_args) {
            // Must be long enough due to stdin check
            if (arg[1] == '-') {
                try parseLongArg(&parsed, arg, allocator, stderr, stdout);
                continue;
            } else {
                for (arg[1..]) |c| {
                    const single_char_arg = c;
                    try setOption(&parsed, single_char_arg, allocator, stderr);
                }
                continue;
            }
        }

        // inputs initialised to length of args
        inputs.appendAssumeCapacity(.{ .file = arg });
    }

    if (inputs.items.len == 0) {
        try inputs.append(allocator, .stdin);
    }

    parsed.inputs = try inputs.toOwnedSlice(allocator);
    return parsed;
}

fn parseLongArg(parsed: *ParsedArgs, arg: []const u8, allocator: Allocator, stderr: *Writer, stdout: *Writer) !void {
    if (std.mem.eql(u8, "--squeeze-blank", arg)) {
        return setOption(parsed, 's', allocator, stderr);
    }
    if (std.mem.eql(u8, "--number", arg)) {
        return setOption(parsed, 'n', allocator, stderr);
    }
    if (std.mem.eql(u8, "--show-all", arg)) {
        return setOption(parsed, 'A', allocator, stderr);
    }
    if (std.mem.eql(u8, "--number-nonblank", arg)) {
        return setOption(parsed, 'b', allocator, stderr);
    }
    if (std.mem.eql(u8, "--show-ends", arg)) {
        return setOption(parsed, 'E', allocator, stderr);
    }
    if (std.mem.eql(u8, "--show-nonprinting", arg)) {
        return setOption(parsed, 'v', allocator, stderr);
    }
    if (std.mem.eql(u8, "--show-tabs", arg)) {
        return setOption(parsed, 'T', allocator, stderr);
    }
    if (std.mem.eql(u8, "--help", arg)) {
        try helpMessage(stdout);
        return error.HelpDisplayed;
    }

    try outputErrorLineAndFree(allocator, try unrecognisedOptionError(allocator, arg), stderr);
    try suggestHelp(stderr);
    try stderr.flush();
    return error.InvalidArg;
}

fn helpMessage(writer: *Writer) !void {
    try writer.writeAll(
        \\Usage: cat [OPTION]... [FILE]...
        \\Concatenate FILE(s) to standard output.
        \\
        \\With no FILE, or when FILE is -, read standard input.
        \\
        \\  -A, --show-all           equivalent to -vET
        \\  -b, --number-nonblank    number nonempty output lines, overrides -n
        \\  -e                       equivalent to -vE
        \\  -E, --show-ends          display $ at end of each line
        \\  -n, --number             number all output lines
        \\  -s, --squeeze-blank      suppress repeated empty output lines
        \\  -t                       equivalent to -vT
        \\  -T, --show-tabs          display TAB characters as ^I
        \\  -u                       (ignored)
        \\  -v, --show-nonprinting   use ^ and M- notation, except for LFD and TAB
        \\      --help     display this help and exit
        \\      --version  output version information and exit
        \\
        \\Examples:
        \\  cat f - g  Output f's contents, then standard input, then g's contents.
        \\  cat        Copy standard input to standard output.
        \\
    );
    try writer.flush();
}

fn notFoundError(allocator: Allocator, path: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "cat: {s}: No such file or directory", .{path});
}

fn invalidOptionError(allocator: Allocator, option: u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "cat: invalid option -- '{c}'", .{option});
}

fn unrecognisedOptionError(allocator: Allocator, option: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "cat: unrecognised option '{s}'", .{option});
}

fn outputErrorLine(err: []const u8, writer: *Writer) !void {
    try writer.writeAll(err);
    try writer.writeAll("\n");
}

fn outputErrorLineAndFree(allocator: Allocator, err: []const u8, writer: *Writer) !void {
    defer allocator.free(err);

    try writer.writeAll(err);
    try writer.writeAll("\n");
}

fn suggestHelp(writer: *Writer) !void {
    try outputErrorLine("Try 'cat --help' for more information.", writer);
}

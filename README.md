# Zig Cat

A POSIX-compliant `cat` command implementation written in Zig.

## Build

```bash
zig build
```

Requires Zig 0.16.0 or later.

## Usage

```bash
./zig-out/bin/cat [OPTION]... [FILE]...
```

Supports all standard `cat` options: `-A`, `-b`, `-e`, `-E`, `-n`, `-s`, `-t`, `-T`, `-u`, `-v`, `--help`.

## Testing

```bash
zig build test
```

Tests compare output against system `cat` for compatibility verification.

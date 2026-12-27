// main.zig
//
// CLI entry point for the stand type-checking kernel.
// Usage: stand <export_file> [<export_file> ...]
//
// Reads Lean textual export files, type-checks each declaration,
// prints OK or error with context, exits 1 on first error.

const std = @import("std");
const env_mod = @import("env.zig");
const Environment = env_mod.Environment;
const check_mod = @import("check.zig");
const TypeChecker = check_mod.TypeChecker;
const import_mod = @import("import.zig");
const Importer = import_mod.Importer;
const name_mod = @import("name.zig");
const Name = name_mod.Name;

fn print(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt, args);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const backing_allocator = gpa.allocator();

    var args = try std.process.argsAlloc(backing_allocator);
    defer std.process.argsFree(backing_allocator, args);

    if (args.len < 2) {
        print("Usage: stand <export_file> [<export_file> ...]\n", .{});
        print("  Reads Lean textual export files and type-checks each declaration.\n", .{});
        std.process.exit(1);
    }

    var env = Environment.init(backing_allocator);
    defer env.deinit();

    var total_decls: u32 = 0;
    var total_checked: u32 = 0;
    var total_errors: u32 = 0;

    for (args[1..]) |file_path| {
        print("Loading: {s}\n", .{file_path});

        const file_content = std.fs.cwd().readFileAlloc(backing_allocator, file_path, 1024 * 1024 * 1024) catch |err| {
            print("Error reading {s}: {any}\n", .{ file_path, err });
            total_errors += 1;
            continue;
        };
        defer backing_allocator.free(file_content);

        var file_arena = std.heap.ArenaAllocator.init(backing_allocator);
        defer file_arena.deinit();
        const file_allocator = file_arena.allocator();

        var importer = Importer.init(file_allocator) catch {
            print("Error initializing importer for {s}\n", .{file_path});
            total_errors += 1;
            continue;
        };
        defer importer.deinit();

        const decl_count = importer.parseExport(file_content, &env) catch |err| {
            print("Error parsing {s}: {any}\n", .{ file_path, err });
            total_errors += 1;
            continue;
        };

        total_decls += decl_count;
        print("  Parsed {d} declarations\n", .{decl_count});

        const start_idx = if (env.declarationCount() >= decl_count)
            env.declarationCount() - decl_count
        else
            0;

        var checked: u32 = 0;
        var errors: u32 = 0;

        for (env.entries.items[start_idx..]) |*entry| {
            var decl_arena = std.heap.ArenaAllocator.init(backing_allocator);
            defer decl_arena.deinit();
            const decl_allocator = decl_arena.allocator();

            var tc = TypeChecker.init(decl_allocator, &env);

            if (entry.decl.is_generated) {
                checked += 1;
                continue;
            }

            tc.checkDeclaration(&entry.decl) catch |err| {
                const name_text = nameToText(entry.decl.name);
                print("  FAIL: {s} -- {any}\n", .{ name_text, err });
                errors += 1;
                continue;
            };

            checked += 1;
        }

        total_checked += checked;
        total_errors += errors;

        if (errors == 0) {
            print("  Checked {d} declarations: all OK\n", .{checked});
        } else {
            print("  Checked {d} declarations: {d} errors\n", .{ checked + errors, errors });
        }
    }

    print("\nSummary: {d} declarations parsed, {d} checked, {d} errors\n", .{ total_decls, total_checked, total_errors });

    if (total_errors > 0) {
        std.process.exit(1);
    }
}

fn nameToText(name: *const Name) []const u8 {
    switch (name.kind) {
        .anonymous => return "<anonymous>",
        .str => return name.text[0..name.text_len],
        .num => return "<num>",
    }
}

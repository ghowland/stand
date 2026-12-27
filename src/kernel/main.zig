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

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const backing_allocator = gpa.allocator();

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = std.fs.File.stdout().writer(&stdout_buf);
    const stdout = &stdout_writer.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;

    // Parse command line arguments
    var args = try std.process.argsAlloc(backing_allocator);
    defer std.process.argsFree(backing_allocator, args);

    if (args.len < 2) {
        try stderr.print("Usage: stand <export_file> [<export_file> ...]\n", .{});
        try stderr.print("  Reads Lean textual export files and type-checks each declaration.\n", .{});
        std.process.exit(1);
    }

    // Create the environment (long-lived, persists across all files)
    var env = Environment.init(backing_allocator);
    defer env.deinit();

    var total_decls: u32 = 0;
    var total_checked: u32 = 0;
    var total_errors: u32 = 0;

    // Process each file
    for (args[1..]) |file_path| {
        try stdout.print("Loading: {s}\n", .{file_path});

        // Read the file
        const file_content = std.fs.cwd().readFileAlloc(backing_allocator, file_path, 1024 * 1024 * 1024) catch |err| {
            try stderr.print("Error reading {s}: {any}\n", .{ file_path, err });
            total_errors += 1;
            continue;
        };
        defer backing_allocator.free(file_content);

        // Create a per-file arena for parsing
        var file_arena = std.heap.ArenaAllocator.init(backing_allocator);
        defer file_arena.deinit();
        const file_allocator = file_arena.allocator();

        // Parse declarations
        var importer = Importer.init(file_allocator) catch {
            try stderr.print("Error initializing importer for {s}\n", .{file_path});
            total_errors += 1;
            continue;
        };
        defer importer.deinit();

        const decl_count = importer.parseExport(file_content, &env) catch |err| {
            try stderr.print("Error parsing {s}: {any}\n", .{ file_path, err });
            total_errors += 1;
            continue;
        };

        total_decls += decl_count;
        try stdout.print("  Parsed {d} declarations\n", .{decl_count});

        // Type-check each declaration added from this file
        // We check all declarations in the environment (some may be from prior files)
        // For efficiency, we only check the newly added ones.
        // Since declarations are appended, the new ones are at the end.
        const start_idx = if (env.declarationCount() >= decl_count)
            env.declarationCount() - decl_count
        else
            0;

        var checked: u32 = 0;
        var errors: u32 = 0;

        for (env.entries.items[start_idx..]) |*entry| {
            // Create a per-declaration arena
            var decl_arena = std.heap.ArenaAllocator.init(backing_allocator);
            defer decl_arena.deinit();
            const decl_allocator = decl_arena.allocator();

            var tc = TypeChecker.init(decl_allocator, &env);

            tc.checkDeclaration(&entry.decl) catch |err| {
                const name_text = nameToText(entry.decl.name);
                try stderr.print("  FAIL: {s} — {any}\n", .{ name_text, err });
                errors += 1;
                continue;
            };

            checked += 1;
        }

        total_checked += checked;
        total_errors += errors;

        if (errors == 0) {
            try stdout.print("  Checked {d} declarations: all OK\n", .{checked});
        } else {
            try stdout.print("  Checked {d} declarations: {d} errors\n", .{ checked + errors, errors });
        }
    }

    // Print summary
    try stdout.print("\nSummary: {d} declarations parsed, {d} checked, {d} errors\n", .{ total_decls, total_checked, total_errors });

    stdout.flush() catch {};

    if (total_errors > 0) {
        std.process.exit(1);
    }
}

// Convert a Name to a human-readable string for error messages.
fn nameToText(name: *const Name) []const u8 {
    // Walk up the name chain and return the leaf text
    switch (name.kind) {
        .anonymous => return "<anonymous>",
        .str => return name.text[0..name.text_len],
        .num => return "<num>",
    }
}

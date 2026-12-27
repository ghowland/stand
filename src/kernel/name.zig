// name.zig
//
// Hierarchical names for the type-checking kernel.
// Lean names are structured as paths: Name.anonymous is the root,
// Name.str appends a string segment, Name.num appends a numeric segment.
//
// Example: `Nat.add` is str(str(anonymous, "Nat"), "add")

const std = @import("std");
const Allocator = std.mem.Allocator;
const bigint_mod = @import("../fraction/bigint.zig");
const BigInt = bigint_mod.BigInt;
const Sign = bigint_mod.Sign;

pub const TEXT_LEN_MAX = 1500;

pub const NameKind = enum(i32) {
    anonymous = 0,
    str = 1,
    num = 2,
};

pub const Name = struct {
    kind: NameKind,
    parent: ?*Name = null,
    text: [TEXT_LEN_MAX]u8 = [_]u8{0} ** TEXT_LEN_MAX,
    text_len: usize = 0,
    num_value: u64 = 0,
    allocator: Allocator,

    // -- Construction --

    pub fn initAnonymous(allocator: Allocator) !*Name {
        const name = try allocator.create(Name);
        name.* = Name{
            .kind = .anonymous,
            .allocator = allocator,
        };
        return name;
    }

    pub fn initStr(allocator: Allocator, parent: *Name, text: []const u8) !*Name {
        var name = try allocator.create(Name);
        name.* = Name{
            .kind = .str,
            .parent = parent,
            .allocator = allocator,
        };
        const copy_len = @min(text.len, TEXT_LEN_MAX);
        @memcpy(name.text[0..copy_len], text[0..copy_len]);
        name.text_len = copy_len;
        return name;
    }

    pub fn initNum(allocator: Allocator, parent: *Name, value: u64) !*Name {
        const name = try allocator.create(Name);
        name.* = Name{
            .kind = .num,
            .parent = parent,
            .num_value = value,
            .allocator = allocator,
        };
        return name;
    }

    pub fn deinit(self: *Name) void {
        self.allocator.destroy(self);
    }

    // Deep deinit: free this name and all parents up to anonymous.
    pub fn deinitDeep(self: *Name) void {
        var current: ?*Name = self;
        while (current) |c| {
            const parent = c.parent;
            c.allocator.destroy(c);
            current = parent;
        }
    }

    // -- Comparison --

    // Structural equality: same kind, same text/num, same parent chain.
    pub fn eql(a: *const Name, b: *const Name) bool {
        if (a.kind != b.kind) return false;

        switch (a.kind) {
            .anonymous => return b.kind == .anonymous,
            .str => {
                if (a.text_len != b.text_len) return false;
                if (!std.mem.eql(u8, a.text[0..a.text_len], b.text[0..b.text_len])) return false;
            },
            .num => {
                if (a.num_value != b.num_value) return false;
            },
        }

        // Compare parents
        if (a.parent == null and b.parent == null) return true;
        if (a.parent == null or b.parent == null) return false;
        return eql(a.parent.?, b.parent.?);
    }

    // Get the text segment of a str name.
    pub fn getText(self: *const Name) []const u8 {
        return self.text[0..self.text_len];
    }

    // Check if this is the anonymous root.
    pub fn isAnonymous(self: *const Name) bool {
        return self.kind == .anonymous;
    }

    // -- Hashing --

    // Hash a Name into a BigInt for use as HashMap key.
    // The hash is computed from the full path.
    // Collisions are resolved by exact structural comparison.
    pub fn hashName(self: *const Name, allocator: Allocator) !BigInt {
        // FNV-1a-like hash but accumulated in BigInt to avoid collisions
        // Start with a large prime basis
        var hash = try BigInt.initFromU64(allocator, 14695981039346656037);
        errdefer hash.deinit();

        try hashNameRecursive(self, &hash, allocator);
        return hash;
    }

    fn hashNameRecursive(name: *const Name, hash: *BigInt, allocator: Allocator) !void {
        // Hash parent first (depth-first)
        if (name.parent) |parent| {
            try hashNameRecursive(parent, hash, allocator);
        }

        // Mix in the kind
        var kind_val = try BigInt.init(allocator, @intFromEnum(name.kind));
        defer kind_val.deinit();
        try mixHash(hash, kind_val, allocator);

        switch (name.kind) {
            .anonymous => {},
            .str => {
                // Mix in each byte of the text
                for (name.text[0..name.text_len]) |byte| {
                    var byte_val = try BigInt.initFromU64(allocator, @as(u64, byte));
                    defer byte_val.deinit();
                    try mixHash(hash, byte_val, allocator);
                }
            },
            .num => {
                var num_val = try BigInt.initFromU64(allocator, name.num_value);
                defer num_val.deinit();
                try mixHash(hash, num_val, allocator);
            },
        }
    }

    fn mixHash(hash: *BigInt, value: BigInt, allocator: Allocator) !void {
        // hash = hash XOR value (simulated via add since BigInt has no XOR)
        // Then hash = hash * 1099511628211 (FNV prime)
        const xored = try BigInt.add(hash.*, value, allocator);
        hash.deinit();
        hash.* = xored;

        var prime = try BigInt.initFromU64(allocator, 1099511628211);
        defer prime.deinit();
        const mixed = try BigInt.mul(hash.*, prime, allocator);
        hash.deinit();
        hash.* = mixed;
    }
};

// Tests

test "Name: anonymous" {
    const allocator = std.testing.allocator;

    var anon = try Name.initAnonymous(allocator);
    defer anon.deinit();

    try std.testing.expect(anon.isAnonymous());
    try std.testing.expect(anon.kind == .anonymous);
}

test "Name: str" {
    const allocator = std.testing.allocator;

    const anon = try Name.initAnonymous(allocator);
    const nat = try Name.initStr(allocator, anon, "Nat");
    var nat_add = try Name.initStr(allocator, nat, "add");
    defer nat_add.deinitDeep();

    try std.testing.expect(nat_add.kind == .str);
    try std.testing.expect(std.mem.eql(u8, nat_add.getText(), "add"));
    try std.testing.expect(std.mem.eql(u8, nat_add.parent.?.getText(), "Nat"));
    try std.testing.expect(nat_add.parent.?.parent.?.isAnonymous());
}

test "Name: num" {
    const allocator = std.testing.allocator;

    const anon = try Name.initAnonymous(allocator);
    var n = try Name.initNum(allocator, anon, 42);
    defer n.deinitDeep();

    try std.testing.expect(n.kind == .num);
    try std.testing.expectEqual(@as(u64, 42), n.num_value);
}

test "Name: equality" {
    const allocator = std.testing.allocator;

    const anon1 = try Name.initAnonymous(allocator);
    const nat1 = try Name.initStr(allocator, anon1, "Nat");
    var add1 = try Name.initStr(allocator, nat1, "add");
    defer add1.deinitDeep();

    const anon2 = try Name.initAnonymous(allocator);
    const nat2 = try Name.initStr(allocator, anon2, "Nat");
    var add2 = try Name.initStr(allocator, nat2, "add");
    defer add2.deinitDeep();

    try std.testing.expect(Name.eql(add1, add2));

    // Different name
    const anon3 = try Name.initAnonymous(allocator);
    const nat3 = try Name.initStr(allocator, anon3, "Nat");
    var sub3 = try Name.initStr(allocator, nat3, "sub");
    defer sub3.deinitDeep();

    try std.testing.expect(!Name.eql(add1, sub3));
}

test "Name: hash deterministic" {
    const allocator = std.testing.allocator;

    const anon1 = try Name.initAnonymous(allocator);
    const nat1 = try Name.initStr(allocator, anon1, "Nat");
    var add1 = try Name.initStr(allocator, nat1, "add");
    defer add1.deinitDeep();

    const anon2 = try Name.initAnonymous(allocator);
    const nat2 = try Name.initStr(allocator, anon2, "Nat");
    var add2 = try Name.initStr(allocator, nat2, "add");
    defer add2.deinitDeep();

    var h1 = try Name.hashName(add1, allocator);
    defer h1.deinit();
    var h2 = try Name.hashName(add2, allocator);
    defer h2.deinit();

    try std.testing.expect(BigInt.eql(h1, h2));
}

test "Name: hash differs for different names" {
    const allocator = std.testing.allocator;

    const anon1 = try Name.initAnonymous(allocator);
    const nat1 = try Name.initStr(allocator, anon1, "Nat");
    var add1 = try Name.initStr(allocator, nat1, "add");
    defer add1.deinitDeep();

    const anon2 = try Name.initAnonymous(allocator);
    const nat2 = try Name.initStr(allocator, anon2, "Nat");
    var sub2 = try Name.initStr(allocator, nat2, "sub");
    defer sub2.deinitDeep();

    var h1 = try Name.hashName(add1, allocator);
    defer h1.deinit();
    var h2 = try Name.hashName(sub2, allocator);
    defer h2.deinit();

    try std.testing.expect(!BigInt.eql(h1, h2));
}

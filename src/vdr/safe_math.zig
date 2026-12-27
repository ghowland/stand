// safe_math.zig
//
// Wrapped arithmetic helpers for VDR internals.
// Every function that had inline casting, overflow, or model
// ambiguity lives here.  Callers pass BigInts and get BigInts back.
// No inline @intCast, no @truncate, no i128/u128 at call sites.

const std = @import("std");

// Multiply-and-subtract for Knuth Algorithm D inner loop.
// Computes u[j..j+n] -= q_hat * v[0..n] in place.
// Returns true if the result went negative (add-back needed).
pub fn mulSubInPlace(
    u_limbs: []u64,
    v_limbs: []const u64,
    q_hat: u128,
    j: usize,
    n: usize,
) bool {
    var mul_carry: u64 = 0;
    var sub_borrow: u64 = 0;

    for (0..n) |i| {
        const prod: u128 = q_hat * @as(u128, v_limbs[i]) + @as(u128, mul_carry);
        const prod_lo: u64 = @truncate(prod);
        mul_carry = @truncate(prod >> 64);

        const u_val: u128 = @as(u128, u_limbs[j + i]);
        const sub_val: u128 = @as(u128, prod_lo) + @as(u128, sub_borrow);
        if (u_val >= sub_val) {
            u_limbs[j + i] = @truncate(u_val - sub_val);
            sub_borrow = 0;
        } else {
            u_limbs[j + i] = @truncate(u_val + ((@as(u128, 1) << 64) - sub_val));
            sub_borrow = 1;
        }
    }

    const final_sub: u128 = @as(u128, mul_carry) + @as(u128, sub_borrow);
    const top_negative: bool = @as(u128, u_limbs[j + n]) < final_sub;
    u_limbs[j + n] -%= @truncate(final_sub);
    return top_negative;
}

// Add-back for Knuth Algorithm D.
// Computes u[j..j+n] += v[0..n] in place.
pub fn addBackInPlace(
    u_limbs: []u64,
    v_limbs: []const u64,
    j: usize,
    n: usize,
) void {
    var carry: u64 = 0;
    for (0..n) |i| {
        const sum: u128 = @as(u128, u_limbs[j + i]) + @as(u128, v_limbs[i]) + @as(u128, carry);
        u_limbs[j + i] = @truncate(sum);
        carry = @truncate(sum >> 64);
    }
    u_limbs[j + n] +%= carry;
}

// Shift a limb array left by bit_count bits into dst.
// dst must have src.len + 1 entries.
// bit_count must be 0..63.
pub fn shiftLimbsLeft(
    dst: []u64,
    src: []const u64,
    bit_count: u6,
) void {
    if (bit_count == 0) {
        @memcpy(dst[0..src.len], src);
        dst[src.len] = 0;
        return;
    }
    const shift_right: u6 = @intCast(@as(u7, 64) - @as(u7, bit_count));
    var carry: u64 = 0;
    for (0..src.len) |i| {
        const limb = src[i];
        dst[i] = (limb << bit_count) | carry;
        carry = limb >> shift_right;
    }
    dst[src.len] = carry;
}

// Shift a limb array right by bit_count bits into dst.
// dst must have src.len entries.
// bit_count must be 0..63.
pub fn shiftLimbsRight(
    dst: []u64,
    src: []const u64,
    bit_count: u6,
) void {
    if (bit_count == 0) {
        @memcpy(dst[0..src.len], src);
        return;
    }
    const shift_left: u6 = @intCast(@as(u7, 64) - @as(u7, bit_count));
    var carry: u64 = 0;
    var i: usize = src.len;
    while (i > 0) {
        i -= 1;
        const limb = src[i];
        dst[i] = (limb >> bit_count) | carry;
        carry = limb << shift_left;
    }
}

// Trial quotient estimation for Knuth Algorithm D.
// Returns (q_hat, r_hat) refined by the second-limb check.
pub fn trialQuotient(
    u_limbs: []const u64,
    v_limbs: []const u64,
    j: usize,
    n: usize,
) struct { q_hat: u128, r_hat: u128 } {
    const v_top: u128 = @as(u128, v_limbs[n - 1]);
    const u_hi: u128 = @as(u128, u_limbs[j + n]);
    const u_lo: u128 = @as(u128, u_limbs[j + n - 1]);
    const dividend: u128 = (u_hi << 64) | u_lo;

    var q_hat: u128 = dividend / v_top;
    var r_hat: u128 = dividend % v_top;

    if (q_hat >= (@as(u128, 1) << 64)) {
        q_hat = (@as(u128, 1) << 64) - 1;
        r_hat = dividend - q_hat * v_top;
    }

    if (n >= 2) {
        while (r_hat < (@as(u128, 1) << 64)) {
            const v_next: u128 = @as(u128, v_limbs[n - 2]);
            const u_next: u128 = @as(u128, u_limbs[j + n - 2]);
            if (q_hat * v_next > (r_hat << 64) + u_next) {
                q_hat -= 1;
                r_hat += v_top;
            } else {
                break;
            }
        }
    }

    return .{ .q_hat = q_hat, .r_hat = r_hat };
}

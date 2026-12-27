// bigint.zig
//
// Arbitrary-precision integer.  Sign + least-significant-first u64 limbs.
// Every arithmetic operation returns a new BigInt through the allocator.
// No wrapping.  No truncation.  No catch.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Sign = enum {
    positive,
    negative,
};

pub const BigIntError = error{
    DivisionByZero,
    Overflow,
    OutOfMemory,
};

pub const BigInt = struct {
    sign: Sign,
    limbs: []u64,
    allocator: Allocator,

    // -- Construction --

    pub fn init(allocator: Allocator, value: i64) BigIntError!BigInt {
        if (value == 0) {
            return initZero(allocator);
        }

        const sign: Sign = if (value < 0) .negative else .positive;
        // Handle min i64 carefully: @abs on min i64 produces u64
        const abs_val: u64 = if (value == std.math.minInt(i64)) (@as(u64, 1) << 63) else @intCast(if (value < 0) -value else value);

        const limbs = try allocator.alloc(u64, 1);
        limbs[0] = abs_val;
        return BigInt{
            .sign = sign,
            .limbs = limbs,
            .allocator = allocator,
        };
    }

    pub fn initFromU64(allocator: Allocator, value: u64) BigIntError!BigInt {
        if (value == 0) {
            return initZero(allocator);
        }
        const limbs = try allocator.alloc(u64, 1);
        limbs[0] = value;
        return BigInt{
            .sign = .positive,
            .limbs = limbs,
            .allocator = allocator,
        };
    }

    pub fn initFromSlice(allocator: Allocator, sign: Sign, source: []const u64) BigIntError!BigInt {
        if (source.len == 0) {
            return initZero(allocator);
        }
        const limbs = try allocator.alloc(u64, source.len);
        @memcpy(limbs, source);

        var result = BigInt{
            .sign = sign,
            .limbs = limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        // Zero is always positive
        if (result.isZero()) {
            result.sign = .positive;
        }
        return result;
    }

    pub fn initZero(allocator: Allocator) BigIntError!BigInt {
        const limbs = try allocator.alloc(u64, 1);
        limbs[0] = 0;
        return BigInt{
            .sign = .positive,
            .limbs = limbs,
            .allocator = allocator,
        };
    }

    pub fn initOne(allocator: Allocator) BigIntError!BigInt {
        const limbs = try allocator.alloc(u64, 1);
        limbs[0] = 1;
        return BigInt{
            .sign = .positive,
            .limbs = limbs,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *BigInt) void {
        self.allocator.free(self.limbs);
        self.limbs = &.{};
    }

    pub fn clone(self: BigInt, allocator: Allocator) BigIntError!BigInt {
        const limbs = try allocator.alloc(u64, self.limbs.len);
        @memcpy(limbs, self.limbs);
        return BigInt{
            .sign = self.sign,
            .limbs = limbs,
            .allocator = allocator,
        };
    }

    // -- Predicates --

    pub fn isZero(self: BigInt) bool {
        for (self.limbs) |limb| {
            if (limb != 0) return false;
        }
        return true;
    }

    pub fn isPositive(self: BigInt) bool {
        return self.sign == .positive and !self.isZero();
    }

    pub fn isNegative(self: BigInt) bool {
        return self.sign == .negative and !self.isZero();
    }

    pub fn limbCount(self: BigInt) usize {
        return self.limbs.len;
    }

    // -- Comparison --

    // Compare two BigInts.  Returns .lt, .eq, or .gt.
    pub fn compare(a: BigInt, b: BigInt) std.math.Order {
        const a_zero = a.isZero();
        const b_zero = b.isZero();

        if (a_zero and b_zero) return .eq;
        if (a_zero) return if (b.sign == .positive) .lt else .gt;
        if (b_zero) return if (a.sign == .positive) .gt else .lt;

        // Different signs
        if (a.sign == .positive and b.sign == .negative) return .gt;
        if (a.sign == .negative and b.sign == .positive) return .lt;

        // Same sign: compare magnitudes
        const mag_order = compareMagnitude(a, b);

        // If both positive, magnitude order is the answer.
        // If both negative, magnitude order is reversed.
        if (a.sign == .positive) {
            return mag_order;
        } else {
            return switch (mag_order) {
                .lt => .gt,
                .gt => .lt,
                .eq => .eq,
            };
        }
    }

    pub fn eql(a: BigInt, b: BigInt) bool {
        return compare(a, b) == .eq;
    }

    // Compare absolute values only.
    pub fn compareMagnitude(a: BigInt, b: BigInt) std.math.Order {
        // Effective lengths (ignoring leading zeros)
        const a_eff = effectiveLen(a.limbs);
        const b_eff = effectiveLen(b.limbs);

        if (a_eff != b_eff) {
            return if (a_eff < b_eff) .lt else .gt;
        }

        // Same effective length: compare from most significant limb down
        if (a_eff == 0) return .eq;

        var i: usize = a_eff;
        while (i > 0) {
            i -= 1;
            if (a.limbs[i] < b.limbs[i]) return .lt;
            if (a.limbs[i] > b.limbs[i]) return .gt;
        }
        return .eq;
    }

    pub fn effectiveLen(limbs: []const u64) usize {
        var i: usize = limbs.len;
        while (i > 0) {
            i -= 1;
            if (limbs[i] != 0) return i + 1;
        }
        return 0;
    }

    // -- Arithmetic --

    pub fn add(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!BigInt {
        // Same sign: add magnitudes, keep sign
        if (a.sign == b.sign) {
            var result = try addMagnitudes(a.limbs, b.limbs, allocator);
            result.sign = a.sign;
            if (result.isZero()) result.sign = .positive;
            return result;
        }

        // Different signs: subtract smaller magnitude from larger
        const mag_order = compareMagnitude(a, b);
        if (mag_order == .eq) {
            return initZero(allocator);
        }

        if (mag_order == .gt) {
            // |a| > |b|, result has sign of a
            var result = try subMagnitudes(a.limbs, b.limbs, allocator);
            result.sign = a.sign;
            if (result.isZero()) result.sign = .positive;
            return result;
        } else {
            // |b| > |a|, result has sign of b
            var result = try subMagnitudes(b.limbs, a.limbs, allocator);
            result.sign = b.sign;
            if (result.isZero()) result.sign = .positive;
            return result;
        }
    }

    pub fn sub(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!BigInt {
        // a - b = a + (-b)
        const neg_sign: Sign = if (b.sign == .positive) .negative else .positive;
        const neg_b = BigInt{
            .sign = if (b.isZero()) .positive else neg_sign,
            .limbs = b.limbs,
            .allocator = b.allocator,
        };
        return add(a, neg_b, allocator);
    }

    pub fn mul(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!BigInt {
        if (a.isZero() or b.isZero()) {
            return initZero(allocator);
        }

        const result_len = a.limbs.len + b.limbs.len;
        const result_limbs = try allocator.alloc(u64, result_len);
        @memset(result_limbs, 0);

        // Schoolbook multiplication with u128 intermediates
        for (a.limbs, 0..) |a_limb, i| {
            var carry: u64 = 0;
            for (b.limbs, 0..) |b_limb, j| {
                const product: u128 = @as(u128, a_limb) * @as(u128, b_limb) + @as(u128, result_limbs[i + j]) + @as(u128, carry);
                result_limbs[i + j] = @truncate(product);
                carry = @truncate(product >> 64);
            }
            result_limbs[i + b.limbs.len] += carry;
        }

        const result_sign: Sign = if (a.sign == b.sign) .positive else .negative;
        var result = BigInt{
            .sign = result_sign,
            .limbs = result_limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        if (result.isZero()) result.sign = .positive;
        return result;
    }

    pub const DivModResult = struct {
        quotient: BigInt,
        remainder: BigInt,
    };

    // Integer division with remainder.  Returns quotient and remainder such that a = quotient * b + remainder.
    // Remainder has the sign of a.  Error on division by zero.
    pub fn divmod(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!DivModResult {
        if (b.isZero()) return BigIntError.DivisionByZero;

        // If |a| < |b|, quotient is 0, remainder is a
        const mag_order = compareMagnitude(a, b);
        if (mag_order == .lt) {
            return DivModResult{
                .quotient = try initZero(allocator),
                .remainder = try a.clone(allocator),
            };
        }
        if (mag_order == .eq) {
            // |a| == |b|, quotient is +/- 1, remainder is 0
            const q_sign: Sign = if (a.sign == b.sign) .positive else .negative;
            var q = try initOne(allocator);
            q.sign = q_sign;
            return DivModResult{
                .quotient = q,
                .remainder = try initZero(allocator),
            };
        }

        // Single-limb divisor: use fast path
        if (b.limbs.len == 1 or (b.limbs.len > 1 and effectiveLen(b.limbs) == 1)) {
            return divmodSingleLimb(a, b.limbs[0], b.sign, allocator);
        }

        // Multi-limb division: schoolbook long division
        return divmodMultiLimb(a, b, allocator);
    }

    fn divmodSingleLimb(a: BigInt, divisor_limb: u64, divisor_sign: Sign, allocator: Allocator) BigIntError!DivModResult {
        const q_limbs = try allocator.alloc(u64, a.limbs.len);
        @memset(q_limbs, 0);

        var remainder: u64 = 0;
        var i: usize = a.limbs.len;
        while (i > 0) {
            i -= 1;
            const dividend: u128 = (@as(u128, remainder) << 64) | @as(u128, a.limbs[i]);
            q_limbs[i] = @truncate(dividend / @as(u128, divisor_limb));
            remainder = @truncate(dividend % @as(u128, divisor_limb));
        }

        const q_sign: Sign = if (a.sign == divisor_sign) .positive else .negative;
        var q = BigInt{
            .sign = q_sign,
            .limbs = q_limbs,
            .allocator = allocator,
        };
        q.trimZeroLimbs();
        if (q.isZero()) q.sign = .positive;

        var r = try initFromU64(allocator, remainder);
        r.sign = a.sign;
        if (r.isZero()) r.sign = .positive;

        return DivModResult{
            .quotient = q,
            .remainder = r,
        };
    }

    fn divmodMultiLimb(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!DivModResult {
        // Knuth Algorithm D (simplified schoolbook trial division)
        // Work with magnitudes, apply signs at the end
        const n = effectiveLen(b.limbs);
        const m = effectiveLen(a.limbs);

        if (n == 0) return BigIntError.DivisionByZero;
        if (m < n) {
            return DivModResult{
                .quotient = try initZero(allocator),
                .remainder = try a.clone(allocator),
            };
        }

        // Normalize: shift so that the top bit of divisor's highest limb is set
        const shift = @clz(b.limbs[n - 1]);

        // Create shifted copies
        var u_limbs = try allocator.alloc(u64, m + 1);
        defer allocator.free(u_limbs);

        var v_limbs = try allocator.alloc(u64, n);
        defer allocator.free(v_limbs);

        // Shift a left by shift bits into u_limbs (m+1 limbs)
        if (shift > 0) {
            const shift_left: u6 = @intCast(shift);
            const shift_right: u6 = @intCast(@as(u7, 64) - @as(u7, shift));
            var carry: u64 = 0;
            for (0..m) |i| {
                const limb = a.limbs[i];
                u_limbs[i] = (limb << shift_left) | carry;
                carry = limb >> shift_right;
            }
            u_limbs[m] = carry;

            // Shift b left by shift bits into v_limbs
            carry = 0;
            for (0..n) |i| {
                const limb = b.limbs[i];
                v_limbs[i] = (limb << shift_left) | carry;
                carry = limb >> shift_right;
            }
        } else {
            @memcpy(u_limbs[0..m], a.limbs[0..m]);
            u_limbs[m] = 0;
            @memcpy(v_limbs[0..n], b.limbs[0..n]);
        }

        const q_len = m - n + 1;
        const q_limbs = try allocator.alloc(u64, q_len);
        @memset(q_limbs, 0);

        const v_top: u128 = @as(u128, v_limbs[n - 1]);

        // Main division loop
        var j_plus: usize = q_len;
        while (j_plus > 0) {
            j_plus -= 1;
            const j = j_plus;

            // Trial quotient: estimate q_hat from top two limbs of u divided by top limb of v
            const u_hi: u128 = @as(u128, u_limbs[j + n]);
            const u_lo: u128 = @as(u128, u_limbs[j + n - 1]);
            const dividend: u128 = (u_hi << 64) | u_lo;

            var q_hat: u128 = dividend / v_top;
            var r_hat: u128 = dividend % v_top;

            // Refine q_hat: ensure q_hat * v[n-2] <= (r_hat << 64) + u[j+n-2]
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

            // Multiply and subtract: u[j..j+n] -= q_hat * v[0..n]
            // Work in u128 with explicit borrow tracking to avoid i128 overflow
            var mul_carry: u64 = 0;
            var sub_borrow: u64 = 0;
            for (0..n) |i| {
                // q_hat * v[i] + mul_carry
                const prod: u128 = q_hat * @as(u128, v_limbs[i]) + @as(u128, mul_carry);
                const prod_lo: u64 = @truncate(prod);
                mul_carry = @truncate(prod >> 64);

                // u[j+i] - prod_lo - sub_borrow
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
            // Apply remaining carry and borrow to u[j+n]
            const final_sub: u128 = @as(u128, mul_carry) + @as(u128, sub_borrow);
            const top_negative: bool = @as(u128, u_limbs[j + n]) < final_sub;
            u_limbs[j + n] -%= @truncate(final_sub);

            q_limbs[j] = @truncate(q_hat);

            // If we subtracted too much, add back
            if (top_negative) {
                q_limbs[j] -= 1;
                var carry: u64 = 0;
                for (0..n) |i| {
                    const sum: u128 = @as(u128, u_limbs[j + i]) + @as(u128, v_limbs[i]) + @as(u128, carry);
                    u_limbs[j + i] = @truncate(sum);
                    carry = @truncate(sum >> 64);
                }
                u_limbs[j + n] +%= carry;
            }
        }

        // Remainder: un-shift u_limbs[0..n]
        const r_limbs = try allocator.alloc(u64, n);
        if (shift > 0) {
            const shift_right: u6 = @intCast(shift);
            const shift_left: u6 = @intCast(@as(u7, 64) - @as(u7, shift));
            var carry: u64 = 0;
            var i: usize = n;
            while (i > 0) {
                i -= 1;
                const limb = u_limbs[i];
                r_limbs[i] = (limb >> shift_right) | carry;
                carry = limb << shift_left;
            }
        } else {
            @memcpy(r_limbs[0..n], u_limbs[0..n]);
        }

        const q_sign: Sign = if (a.sign == b.sign) .positive else .negative;
        var q = BigInt{
            .sign = q_sign,
            .limbs = q_limbs,
            .allocator = allocator,
        };
        q.trimZeroLimbs();
        if (q.isZero()) q.sign = .positive;

        var r = BigInt{
            .sign = a.sign,
            .limbs = r_limbs,
            .allocator = allocator,
        };
        r.trimZeroLimbs();
        if (r.isZero()) r.sign = .positive;

        return DivModResult{
            .quotient = q,
            .remainder = r,
        };
    }

    pub fn negate(self: BigInt, allocator: Allocator) BigIntError!BigInt {
        var result = try self.clone(allocator);
        if (!result.isZero()) {
            result.sign = if (self.sign == .positive) .negative else .positive;
        }
        return result;
    }

    pub fn absValue(self: BigInt, allocator: Allocator) BigIntError!BigInt {
        var result = try self.clone(allocator);
        result.sign = .positive;
        return result;
    }

    // -- Bit operations --

    pub fn shl(self: BigInt, shift_amount: u32, allocator: Allocator) BigIntError!BigInt {
        if (self.isZero() or shift_amount == 0) {
            return self.clone(allocator);
        }

        const limb_shift = shift_amount / 64;
        const bit_shift: u6 = @intCast(shift_amount % 64);
        const new_len = self.limbs.len + limb_shift + 1;
        const result_limbs = try allocator.alloc(u64, new_len);
        @memset(result_limbs, 0);

        if (bit_shift == 0) {
            @memcpy(result_limbs[limb_shift .. limb_shift + self.limbs.len], self.limbs);
        } else {
            var carry: u64 = 0;
            for (self.limbs, 0..) |limb, i| {
                result_limbs[i + limb_shift] = (limb << bit_shift) | carry;
                carry = limb >> @intCast(@as(u7, 64) - @as(u7, bit_shift));
            }
            result_limbs[self.limbs.len + limb_shift] = carry;
        }

        var result = BigInt{
            .sign = self.sign,
            .limbs = result_limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        return result;
    }

    pub fn shr(self: BigInt, shift_amount: u32, allocator: Allocator) BigIntError!BigInt {
        if (self.isZero() or shift_amount == 0) {
            return self.clone(allocator);
        }

        const limb_shift = shift_amount / 64;
        const bit_shift: u6 = @intCast(shift_amount % 64);

        if (limb_shift >= self.limbs.len) {
            return initZero(allocator);
        }

        const new_len = self.limbs.len - limb_shift;
        const result_limbs = try allocator.alloc(u64, new_len);

        if (bit_shift == 0) {
            @memcpy(result_limbs, self.limbs[limb_shift .. limb_shift + new_len]);
        } else {
            for (0..new_len) |i| {
                const src_idx = i + limb_shift;
                const lo = self.limbs[src_idx] >> bit_shift;
                const hi: u64 = if (src_idx + 1 < self.limbs.len)
                    self.limbs[src_idx + 1] << @intCast(@as(u7, 64) - @as(u7, bit_shift))
                else
                    0;
                result_limbs[i] = lo | hi;
            }
        }

        var result = BigInt{
            .sign = self.sign,
            .limbs = result_limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        if (result.isZero()) result.sign = .positive;
        return result;
    }

    // -- Number theory --

    // Euclidean GCD.  Result is always positive.
    pub fn gcd(a: BigInt, b: BigInt, allocator: Allocator) BigIntError!BigInt {
        var x = try a.absValue(allocator);
        defer x.deinit();

        var y = try b.absValue(allocator);
        defer y.deinit();

        while (!y.isZero()) {
            const dm = try divmod(x, y, allocator);
            var q = dm.quotient;
            defer q.deinit();
            const r = dm.remainder;

            x.deinit();
            x = try y.clone(allocator);
            y.deinit();
            y = r;
        }

        // x is the GCD, ensure positive
        var result = try x.clone(allocator);
        result.sign = .positive;
        return result;
    }

    // -- Conversion --

    pub fn toI64(self: BigInt) BigIntError!i64 {
        if (self.isZero()) return 0;

        const eff = effectiveLen(self.limbs);
        if (eff > 1) return BigIntError.Overflow;

        const val = self.limbs[0];

        if (self.sign == .positive) {
            if (val > @as(u64, @intCast(std.math.maxInt(i64)))) return BigIntError.Overflow;
            return @intCast(val);
        } else {
            // Handle min i64: its absolute value is 2^63 which is not representable as positive i64
            if (val == (@as(u64, 1) << 63)) return std.math.minInt(i64);
            if (val > @as(u64, @intCast(std.math.maxInt(i64)))) return BigIntError.Overflow;
            return -@as(i64, @intCast(val));
        }
    }

    pub fn toU64(self: BigInt) BigIntError!u64 {
        if (self.isZero()) return 0;
        if (self.sign == .negative) return BigIntError.Overflow;

        const eff = effectiveLen(self.limbs);
        if (eff > 1) return BigIntError.Overflow;
        return self.limbs[0];
    }

    // -- Internal helpers --

    // Add two magnitude slices (unsigned), return BigInt with positive sign.
    fn addMagnitudes(a_limbs: []const u64, b_limbs: []const u64, allocator: Allocator) BigIntError!BigInt {
        const max_len = @max(a_limbs.len, b_limbs.len);
        const result_limbs = try allocator.alloc(u64, max_len + 1);

        var carry: u64 = 0;
        for (0..max_len) |i| {
            const a_val: u128 = if (i < a_limbs.len) @as(u128, a_limbs[i]) else 0;
            const b_val: u128 = if (i < b_limbs.len) @as(u128, b_limbs[i]) else 0;
            const sum: u128 = a_val + b_val + @as(u128, carry);
            result_limbs[i] = @truncate(sum);
            carry = @truncate(sum >> 64);
        }
        result_limbs[max_len] = carry;

        var result = BigInt{
            .sign = .positive,
            .limbs = result_limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        return result;
    }

    // Subtract magnitude of b from magnitude of a.  Caller must ensure |a| >= |b|.
    fn subMagnitudes(a_limbs: []const u64, b_limbs: []const u64, allocator: Allocator) BigIntError!BigInt {
        const result_limbs = try allocator.alloc(u64, a_limbs.len);

        var borrow: u64 = 0;
        for (0..a_limbs.len) |i| {
            const a_val: u128 = @as(u128, a_limbs[i]);
            const b_val: u128 = if (i < b_limbs.len) @as(u128, b_limbs[i]) else 0;
            const sub_val: u128 = b_val + @as(u128, borrow);

            if (a_val >= sub_val) {
                result_limbs[i] = @truncate(a_val - sub_val);
                borrow = 0;
            } else {
                // Borrow from next limb
                result_limbs[i] = @truncate(a_val + ((@as(u128, 1) << 64) - sub_val));
                borrow = 1;
            }
        }

        var result = BigInt{
            .sign = .positive,
            .limbs = result_limbs,
            .allocator = allocator,
        };
        result.trimZeroLimbs();
        return result;
    }

    // Remove trailing zero limbs, but always keep at least one limb.
    // Reallocates to the trimmed size so that free gets the correct length.
    fn trimZeroLimbs(self: *BigInt) void {
        var new_len = self.limbs.len;
        while (new_len > 1 and self.limbs[new_len - 1] == 0) {
            new_len -= 1;
        }
        if (new_len == self.limbs.len) return;

        const new_limbs = self.allocator.alloc(u64, new_len) catch return;
        @memcpy(new_limbs, self.limbs[0..new_len]);
        self.allocator.free(self.limbs);
        self.limbs = new_limbs;
    }
};

// Tests

test "BigInt: init from i64 values" {
    const allocator = std.testing.allocator;

    // Zero
    var zero = try BigInt.init(allocator, 0);
    defer zero.deinit();
    try std.testing.expect(zero.isZero());
    try std.testing.expect(zero.sign == .positive);

    // Positive
    var pos = try BigInt.init(allocator, 42);
    defer pos.deinit();
    try std.testing.expectEqual(@as(i64, 42), try pos.toI64());

    // Negative
    var neg = try BigInt.init(allocator, -99);
    defer neg.deinit();
    try std.testing.expectEqual(@as(i64, -99), try neg.toI64());

    // Max i64
    var max_val = try BigInt.init(allocator, std.math.maxInt(i64));
    defer max_val.deinit();
    try std.testing.expectEqual(std.math.maxInt(i64), try max_val.toI64());

    // Min i64
    var min_val = try BigInt.init(allocator, std.math.minInt(i64));
    defer min_val.deinit();
    try std.testing.expectEqual(std.math.minInt(i64), try min_val.toI64());
}

test "BigInt: addition" {
    const allocator = std.testing.allocator;

    // 3 + 4 = 7
    var a = try BigInt.init(allocator, 3);
    defer a.deinit();
    var b = try BigInt.init(allocator, 4);
    defer b.deinit();
    var c = try BigInt.add(a, b, allocator);
    defer c.deinit();
    try std.testing.expectEqual(@as(i64, 7), try c.toI64());

    // 3 + (-4) = -1
    var d = try BigInt.init(allocator, -4);
    defer d.deinit();
    var e = try BigInt.add(a, d, allocator);
    defer e.deinit();
    try std.testing.expectEqual(@as(i64, -1), try e.toI64());

    // (-3) + (-4) = -7
    var f = try BigInt.init(allocator, -3);
    defer f.deinit();
    var g = try BigInt.add(f, d, allocator);
    defer g.deinit();
    try std.testing.expectEqual(@as(i64, -7), try g.toI64());

    // 0 + 0 = 0
    var z1 = try BigInt.initZero(allocator);
    defer z1.deinit();
    var z2 = try BigInt.initZero(allocator);
    defer z2.deinit();
    var z3 = try BigInt.add(z1, z2, allocator);
    defer z3.deinit();
    try std.testing.expect(z3.isZero());
}

test "BigInt: subtraction" {
    const allocator = std.testing.allocator;

    var a = try BigInt.init(allocator, 10);
    defer a.deinit();
    var b = try BigInt.init(allocator, 3);
    defer b.deinit();
    var c = try BigInt.sub(a, b, allocator);
    defer c.deinit();
    try std.testing.expectEqual(@as(i64, 7), try c.toI64());

    // 3 - 10 = -7
    var d = try BigInt.sub(b, a, allocator);
    defer d.deinit();
    try std.testing.expectEqual(@as(i64, -7), try d.toI64());

    // a - a = 0
    var e = try BigInt.sub(a, a, allocator);
    defer e.deinit();
    try std.testing.expect(e.isZero());
}

test "BigInt: multiplication" {
    const allocator = std.testing.allocator;

    // 6 * 7 = 42
    var a = try BigInt.init(allocator, 6);
    defer a.deinit();
    var b = try BigInt.init(allocator, 7);
    defer b.deinit();
    var c = try BigInt.mul(a, b, allocator);
    defer c.deinit();
    try std.testing.expectEqual(@as(i64, 42), try c.toI64());

    // 6 * (-7) = -42
    var d = try BigInt.init(allocator, -7);
    defer d.deinit();
    var e = try BigInt.mul(a, d, allocator);
    defer e.deinit();
    try std.testing.expectEqual(@as(i64, -42), try e.toI64());

    // 0 * anything = 0
    var z = try BigInt.initZero(allocator);
    defer z.deinit();
    var f = try BigInt.mul(z, a, allocator);
    defer f.deinit();
    try std.testing.expect(f.isZero());
}

test "BigInt: multiplication multi-limb" {
    const allocator = std.testing.allocator;

    // (2^63) * 2 = 2^64, which requires 2 limbs
    var a = try BigInt.initFromU64(allocator, @as(u64, 1) << 63);
    defer a.deinit();
    var two = try BigInt.init(allocator, 2);
    defer two.deinit();
    var c = try BigInt.mul(a, two, allocator);
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 2), c.limbCount());
    try std.testing.expectEqual(@as(u64, 0), c.limbs[0]);
    try std.testing.expectEqual(@as(u64, 1), c.limbs[1]);

    // (2^64) * (2^64) = 2^128
    var d = try BigInt.initFromSlice(allocator, .positive, &[_]u64{ 0, 1 });
    defer d.deinit();
    var e = try BigInt.mul(d, d, allocator);
    defer e.deinit();
    try std.testing.expectEqual(@as(usize, 3), e.limbCount());
    try std.testing.expectEqual(@as(u64, 0), e.limbs[0]);
    try std.testing.expectEqual(@as(u64, 0), e.limbs[1]);
    try std.testing.expectEqual(@as(u64, 1), e.limbs[2]);
}

test "BigInt: divmod" {
    const allocator = std.testing.allocator;

    // 42 / 7 = 6 remainder 0
    var a = try BigInt.init(allocator, 42);
    defer a.deinit();
    var b = try BigInt.init(allocator, 7);
    defer b.deinit();
    var dm = try BigInt.divmod(a, b, allocator);
    defer dm.quotient.deinit();
    defer dm.remainder.deinit();
    try std.testing.expectEqual(@as(i64, 6), try dm.quotient.toI64());
    try std.testing.expect(dm.remainder.isZero());

    // 10 / 3 = 3 remainder 1
    var c = try BigInt.init(allocator, 10);
    defer c.deinit();
    var d = try BigInt.init(allocator, 3);
    defer d.deinit();
    var dm2 = try BigInt.divmod(c, d, allocator);
    defer dm2.quotient.deinit();
    defer dm2.remainder.deinit();
    try std.testing.expectEqual(@as(i64, 3), try dm2.quotient.toI64());
    try std.testing.expectEqual(@as(i64, 1), try dm2.remainder.toI64());

    // -10 / 3 = -3 remainder -1
    var e = try BigInt.init(allocator, -10);
    defer e.deinit();
    var dm3 = try BigInt.divmod(e, d, allocator);
    defer dm3.quotient.deinit();
    defer dm3.remainder.deinit();
    try std.testing.expectEqual(@as(i64, -3), try dm3.quotient.toI64());
    try std.testing.expectEqual(@as(i64, -1), try dm3.remainder.toI64());

    // Division by zero
    var z = try BigInt.initZero(allocator);
    defer z.deinit();
    const result = BigInt.divmod(a, z, allocator);
    try std.testing.expectError(BigIntError.DivisionByZero, result);

    // 1 / 2 = 0 remainder 1
    var one = try BigInt.initOne(allocator);
    defer one.deinit();
    var two = try BigInt.init(allocator, 2);
    defer two.deinit();
    var dm4 = try BigInt.divmod(one, two, allocator);
    defer dm4.quotient.deinit();
    defer dm4.remainder.deinit();
    try std.testing.expect(dm4.quotient.isZero());
    try std.testing.expectEqual(@as(i64, 1), try dm4.remainder.toI64());
}

test "BigInt: divmod multi-limb" {
    const allocator = std.testing.allocator;

    // 2^128 / 2^64 = 2^64 remainder 0
    var a = try BigInt.initFromSlice(allocator, .positive, &[_]u64{ 0, 0, 1 });
    defer a.deinit();
    var b = try BigInt.initFromSlice(allocator, .positive, &[_]u64{ 0, 1 });
    defer b.deinit();
    var dm = try BigInt.divmod(a, b, allocator);
    defer dm.quotient.deinit();
    defer dm.remainder.deinit();
    // Quotient should be 2^64
    try std.testing.expectEqual(@as(usize, 2), dm.quotient.limbCount());
    try std.testing.expectEqual(@as(u64, 0), dm.quotient.limbs[0]);
    try std.testing.expectEqual(@as(u64, 1), dm.quotient.limbs[1]);
    try std.testing.expect(dm.remainder.isZero());

    // (2^128 + 5) / (2^64 + 1) — verify a = q*b + r
    var five = try BigInt.init(allocator, 5);
    defer five.deinit();
    var a2 = try BigInt.add(a, five, allocator);
    defer a2.deinit();
    var one_hi = try BigInt.initFromSlice(allocator, .positive, &[_]u64{ 1, 1 });
    defer one_hi.deinit();
    var dm2 = try BigInt.divmod(a2, one_hi, allocator);
    defer dm2.quotient.deinit();
    defer dm2.remainder.deinit();
    // Verify: q * b + r == a2
    var qb = try BigInt.mul(dm2.quotient, one_hi, allocator);
    defer qb.deinit();
    var check = try BigInt.add(qb, dm2.remainder, allocator);
    defer check.deinit();
    try std.testing.expect(BigInt.eql(check, a2));
}

test "BigInt: gcd" {
    const allocator = std.testing.allocator;

    // gcd(12, 8) = 4
    var a = try BigInt.init(allocator, 12);
    defer a.deinit();
    var b = try BigInt.init(allocator, 8);
    defer b.deinit();
    var g = try BigInt.gcd(a, b, allocator);
    defer g.deinit();
    try std.testing.expectEqual(@as(i64, 4), try g.toI64());

    // gcd(17, 13) = 1
    var c = try BigInt.init(allocator, 17);
    defer c.deinit();
    var d = try BigInt.init(allocator, 13);
    defer d.deinit();
    var g2 = try BigInt.gcd(c, d, allocator);
    defer g2.deinit();
    try std.testing.expectEqual(@as(i64, 1), try g2.toI64());

    // gcd(0, 5) = 5
    var z = try BigInt.initZero(allocator);
    defer z.deinit();
    var five = try BigInt.init(allocator, 5);
    defer five.deinit();
    var g3 = try BigInt.gcd(z, five, allocator);
    defer g3.deinit();
    try std.testing.expectEqual(@as(i64, 5), try g3.toI64());

    // gcd(-12, 8) = 4
    var neg_a = try BigInt.init(allocator, -12);
    defer neg_a.deinit();
    var g4 = try BigInt.gcd(neg_a, b, allocator);
    defer g4.deinit();
    try std.testing.expectEqual(@as(i64, 4), try g4.toI64());
    try std.testing.expect(g4.sign == .positive);
}

test "BigInt: shift operations" {
    const allocator = std.testing.allocator;

    // 1 << 64 = 2^64
    var one = try BigInt.initOne(allocator);
    defer one.deinit();
    var shifted = try one.shl(64, allocator);
    defer shifted.deinit();
    try std.testing.expectEqual(@as(usize, 2), shifted.limbCount());
    try std.testing.expectEqual(@as(u64, 0), shifted.limbs[0]);
    try std.testing.expectEqual(@as(u64, 1), shifted.limbs[1]);

    // 2^64 >> 64 = 1
    var back = try shifted.shr(64, allocator);
    defer back.deinit();
    try std.testing.expectEqual(@as(i64, 1), try back.toI64());

    // 1 << 1 = 2
    var two = try one.shl(1, allocator);
    defer two.deinit();
    try std.testing.expectEqual(@as(i64, 2), try two.toI64());

    // 5 >> 1 = 2
    var five = try BigInt.init(allocator, 5);
    defer five.deinit();
    var half = try five.shr(1, allocator);
    defer half.deinit();
    try std.testing.expectEqual(@as(i64, 2), try half.toI64());

    // Large shift: 1 << 335
    var big = try one.shl(335, allocator);
    defer big.deinit();
    try std.testing.expect(big.limbCount() > 1);
    // Shift back
    var back2 = try big.shr(335, allocator);
    defer back2.deinit();
    try std.testing.expectEqual(@as(i64, 1), try back2.toI64());
}

test "BigInt: comparison" {
    const allocator = std.testing.allocator;

    var a = try BigInt.init(allocator, 5);
    defer a.deinit();
    var b = try BigInt.init(allocator, 10);
    defer b.deinit();
    var c = try BigInt.init(allocator, 5);
    defer c.deinit();
    var d = try BigInt.init(allocator, -3);
    defer d.deinit();

    try std.testing.expectEqual(std.math.Order.lt, BigInt.compare(a, b));
    try std.testing.expectEqual(std.math.Order.gt, BigInt.compare(b, a));
    try std.testing.expectEqual(std.math.Order.eq, BigInt.compare(a, c));
    try std.testing.expect(BigInt.eql(a, c));
    try std.testing.expectEqual(std.math.Order.gt, BigInt.compare(a, d));
    try std.testing.expectEqual(std.math.Order.lt, BigInt.compare(d, a));
}

test "BigInt: negate and absValue" {
    const allocator = std.testing.allocator;

    var a = try BigInt.init(allocator, 42);
    defer a.deinit();
    var neg = try a.negate(allocator);
    defer neg.deinit();
    try std.testing.expectEqual(@as(i64, -42), try neg.toI64());

    var abs_neg = try neg.absValue(allocator);
    defer abs_neg.deinit();
    try std.testing.expectEqual(@as(i64, 42), try abs_neg.toI64());

    // Negate zero stays positive
    var z = try BigInt.initZero(allocator);
    defer z.deinit();
    var neg_z = try z.negate(allocator);
    defer neg_z.deinit();
    try std.testing.expect(neg_z.sign == .positive);
}

test "BigInt: clone independence" {
    const allocator = std.testing.allocator;

    var a = try BigInt.init(allocator, 42);
    defer a.deinit();
    var b = try a.clone(allocator);
    defer b.deinit();

    try std.testing.expect(BigInt.eql(a, b));
    // Modifying b should not affect a (they have independent limb slices)
    try std.testing.expect(a.limbs.ptr != b.limbs.ptr);
}

test "BigInt: 10+ limb numbers" {
    const allocator = std.testing.allocator;

    // Build a 10-limb number: 1 followed by 9 zeros (value = 2^576)
    var limbs_data = [_]u64{0} ** 10;
    limbs_data[9] = 1;
    var big = try BigInt.initFromSlice(allocator, .positive, &limbs_data);
    defer big.deinit();
    try std.testing.expectEqual(@as(usize, 10), big.limbCount());

    // big * 2 should give 11 limbs with top at index 9 doubled
    var two = try BigInt.init(allocator, 2);
    defer two.deinit();
    var doubled = try BigInt.mul(big, two, allocator);
    defer doubled.deinit();
    try std.testing.expectEqual(@as(usize, 10), doubled.limbCount());
    try std.testing.expectEqual(@as(u64, 2), doubled.limbs[9]);

    // big + big = 2 * big
    var sum = try BigInt.add(big, big, allocator);
    defer sum.deinit();
    try std.testing.expect(BigInt.eql(sum, doubled));

    // big - big = 0
    var diff = try BigInt.sub(big, big, allocator);
    defer diff.deinit();
    try std.testing.expect(diff.isZero());
}

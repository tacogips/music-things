package rt

import "base:intrinsics"
import "core:math"

// Shared helpers. Nothing here allocates; the sort runs in caller storage and is
// only used during preparation.

// Limits chosen from the host block budget; hosts may lower them per instance.
DEFAULT_MAX_BLOCK_FRAMES :: 1 << 20
ABSOLUTE_MAX_BLOCK_FRAMES :: 1 << 30

// 2^53: the largest frame count f64 can distinguish exactly.
F64_EXACT_LIMIT :: f64(9007199254740992.0)
// 2^64 as f64.
F64_TWO_POW_64 :: f64(18446744073709551616.0)

is_finite :: proc "contextless" (x: f64) -> bool {
    // NaN fails x == x; infinities fail x - x == 0.
    return x == x && x - x == 0
}

// Positive, finite speed whose conversions to and from samples stay finite and
// positive at `sample_rate`.
speed_is_valid :: proc "contextless" (sample_rate: f64, speed: f64) -> bool {
    if !is_finite(speed) || !(speed > 0) {
        return false
    }
    a := speed / sample_rate
    b := sample_rate / speed
    return is_finite(a) && a > 0 && is_finite(b) && b > 0
}

// Nearest integer, halves rounded up, clamped into u64. NaN, negatives and
// zero give 0; anything >= 2^64 saturates (never wraps into an early event).
round_half_up_u64 :: proc "contextless" (x: f64) -> u64 {
    if !(x > 0) {
        return 0
    }
    if x >= F64_TWO_POW_64 {
        return max(u64)
    }
    f := math.floor(x)
    r := u64(f)
    if x - f >= 0.5 && r != max(u64) {
        r += 1
    }
    return r
}

// Strict ordering key shared by every timeline type: (sample | tick, order).
// Items with a `sample` field order by (sample, order); items with a `tick`
// field order by (tick, order) where `order` is optional. Equal keys compare
// equal, so a stable sort keeps the original input index as the last key.
sort_key_less :: proc(a, b: ^$T) -> bool {
    when intrinsics.type_has_field(T, "sample") {
        if a.sample != b.sample {
            return a.sample < b.sample
        }
        return a.order < b.order
    } else {
        if a.tick != b.tick {
            return a.tick < b.tick
        }
        when intrinsics.type_has_field(T, "order") {
            return a.order < b.order
        } else {
            return false
        }
    }
}

// Stable bottom-up merge sort of `data` using `scratch` (len(scratch) >= len(data)).
// Preparation-time only; never called from a realtime path.
stable_sort :: proc(data: []$T, scratch: []T) {
    n := len(data)
    if n < 2 {
        return
    }
    src := data
    dst := scratch[:n]
    width := 1
    for width < n {
        i := 0
        for i < n {
            mid := min(i + width, n)
            hi := min(i + 2 * width, n)
            l, r, k := i, mid, i
            for l < mid && r < hi {
                if sort_key_less(&src[r], &src[l]) {
                    dst[k] = src[r]
                    r += 1
                } else {
                    dst[k] = src[l]
                    l += 1
                }
                k += 1
            }
            for l < mid {
                dst[k] = src[l]
                l += 1
                k += 1
            }
            for r < hi {
                dst[k] = src[r]
                r += 1
                k += 1
            }
            i = hi
        }
        src, dst = dst, src
        width *= 2
    }
    if raw_data(src) != raw_data(data) {
        copy(data, src)
    }
}

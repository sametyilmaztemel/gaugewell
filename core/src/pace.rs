// From OpenUsage (https://github.com/robinebers/openusage), MIT License, Copyright (c) 2026 Robin Ebers.
// Changed: translated to Rust, and only the verdict "too fast" is kept. See THIRD_PARTY.md.

/// Whether a limit runs out before it resets when use goes on like this. Times are in seconds.
pub fn is_fast(used: f64, resets_at: f64, duration: f64, now: f64) -> bool {
    if used <= 0.0 || duration <= 0.0 || now >= resets_at { return false; }
    let elapsed = now - (resets_at - duration);
    // Too early to tell until a minute and 1% of the window have passed.
    if elapsed < (duration * 0.01).max(60.0) { return false; }
    used >= 100.0 || used / (elapsed / duration) > 100.0
}

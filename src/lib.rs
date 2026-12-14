//! music-things - Reusable Rust synth and effect DSP crates
//!
//! This crate provides the core functionality for the music-things project.

/// A placeholder function that returns a greeting message.
///
/// # Examples
///
/// ```
/// use music-things::hello;
/// assert_eq!(hello(), "Hello from music-things!");
/// ```
pub fn hello() -> &'static str {
    "Hello from music-things!"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_hello() {
        assert_eq!(hello(), "Hello from music-things!");
    }
}

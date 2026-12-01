//! Fixture crate for the wrkhse-check end-to-end test.

/// Renders `n` in decimal through the `itoa` dependency.
#[must_use]
pub fn render(n: u64) -> String {
    let mut buffer = itoa::Buffer::new();
    buffer.format(n).to_owned()
}

#[cfg(test)]
mod tests {
    use super::render;
    use std::net::{SocketAddr, TcpStream};
    use std::path::Path;
    use std::time::Duration;

    #[test]
    fn renders_decimal() {
        assert_eq!(render(42), "42");
    }

    #[test]
    fn network_is_absent() {
        let addr = SocketAddr::from(([1, 1, 1, 1], 53));
        let timeout = Duration::from_secs(2);

        assert!(TcpStream::connect_timeout(&addr, timeout).is_err());
    }

    /// EROFS on Linux: the write hit a read-only mount, not a missing path.
    const EROFS: i32 = 30;

    #[test]
    fn repo_is_read_only() {
        let err = std::fs::write("probe", b"x").unwrap_err();

        assert_eq!(err.raw_os_error(), Some(EROFS), "repo: {err}");
    }

    #[test]
    fn caches_are_read_only() {
        let home = std::env::var("CARGO_HOME").unwrap_or_else(|_| "/usr/local/cargo".into());

        for sub in ["registry", "git"] {
            let cache = Path::new(&home).join(sub);
            assert!(cache.is_dir(), "{sub} cache is not mounted");

            let err = std::fs::write(cache.join("wrkhse-probe"), b"x").unwrap_err();

            assert_eq!(err.raw_os_error(), Some(EROFS), "{sub}: {err}");
        }
    }
}

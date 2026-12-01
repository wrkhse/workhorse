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

    #[test]
    fn repo_is_read_only() {
        assert!(std::fs::write("probe", b"x").is_err());
    }
}

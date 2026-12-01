//! Slow fixture for the wrkhse-check e2e's interrupt, attach-loss and
//! timeout cases: its one test outlasts every limit they set.

#[cfg(test)]
mod tests {
    use std::thread::sleep;
    use std::time::Duration;

    #[test]
    fn sleeps() {
        sleep(Duration::from_secs(300));
    }
}

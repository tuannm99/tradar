//! Kafka helpers `tradar-server` shares: ephemeral consumer-group ids for tailing.
//! The server owns the connection logic; this crate has no UI and no `QueryDriver`.

pub mod tail;

pub use tail::*;

#[cfg(test)]
mod tests;

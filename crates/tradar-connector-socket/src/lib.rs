//! Socket helpers `tradar-server` shares: the hex/text preview of received bytes.
//! The server owns the connection logic; this crate has no UI and no `QueryDriver`.

pub mod preview;

pub use preview::*;

//! HTTP helpers `tradar-server` shares: URL resolution, header parsing, `?insecure=1`.
//! The server owns the connection logic; this crate has no UI and no `QueryDriver`.

pub mod request;

pub use request::*;

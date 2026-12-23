//! RabbitMQ Management API: target parsing and the queue/exchange types `tradar-server` shares.
//! The server owns the connection logic; this crate has no UI and no `QueryDriver`.

pub mod api;

pub use api::*;

#[cfg(test)]
mod tests;

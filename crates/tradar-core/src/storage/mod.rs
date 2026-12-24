//! Saved connections (`connections.toml`), found via the `directories`
//! crate's platform-appropriate config path.

mod connections;

pub use connections::*;

#[cfg(test)]
mod tests;

//! NdiToken v2: minimal fixture contract used to test the upgrade path.
//!
//! Exposes the same persistent storage layout as v1 so tests can confirm
//! that storage survives an in-place WASM upgrade.  Only adds a `version`
//! getter that returns `2u32`.
#![no_std]

mod contract;
pub use contract::{NdiTokenV2, NdiTokenV2Client};

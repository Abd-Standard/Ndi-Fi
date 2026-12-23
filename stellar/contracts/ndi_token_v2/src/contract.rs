use soroban_sdk::{contract, contractimpl, Env};

/// Minimal v2 fixture for upgrade-path tests.
/// Only adds a `version()` getter; all v1 storage is left intact.
#[contract]
pub struct NdiTokenV2;

#[contractimpl]
impl NdiTokenV2 {
    /// Returns the fixture version number so tests can confirm the upgrade
    /// actually replaced the WASM.
    pub fn version(_e: &Env) -> u32 {
        2
    }
}

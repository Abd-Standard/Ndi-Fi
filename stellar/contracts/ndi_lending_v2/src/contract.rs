use soroban_sdk::{contract, contractimpl, Env};

/// Minimal v2 fixture for upgrade-path tests.
#[contract]
pub struct NdiLendingV2;

#[contractimpl]
impl NdiLendingV2 {
    pub fn version(_e: &Env) -> u32 {
        2
    }
}

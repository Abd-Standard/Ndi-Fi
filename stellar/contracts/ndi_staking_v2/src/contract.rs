use soroban_sdk::{contract, contractimpl, Env};

/// Minimal v2 fixture for upgrade-path tests.
#[contract]
pub struct NdiStakingV2;

#[contractimpl]
impl NdiStakingV2 {
    pub fn version(_e: &Env) -> u32 {
        2
    }
}

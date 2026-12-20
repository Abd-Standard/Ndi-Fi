//! Deploys NdiToken, NdiLending and NdiStaking side by side and runs the main
//! user journeys end to end:
//!
//! 1. deposit -> borrower draws and accrues interest -> repay -> withdraw with yield
//! 2. stake LP -> time passes -> claim NDI -> request unstake -> cooldown -> unstake

use ndi_lending::{interest::SECONDS_PER_YEAR, NdiLending, NdiLendingClient};
use ndi_staking::{accrued_rewards, NdiStaking, NdiStakingClient};
use ndi_token::{NdiToken, NdiTokenClient, INITIAL_SUPPLY};
use soroban_sdk::{
    testutils::{Address as _, Events as _, Ledger as _},
    token::{StellarAssetClient, TokenClient},
    Address, Env, IntoVal, String, Symbol, Val, Vec,
};

/// Minimal v2 fixture contracts used to exercise the upgrade path. Each one
/// exposes the same storage layout as its v1 counterpart plus a `version`
/// getter, so tests can prove state survives an upgrade.
mod v2_fixtures {
    use soroban_sdk::{contract, contractimpl, Address, Env, String};

    #[contract]
    pub struct NdiTokenV2;

    #[contractimpl]
    impl NdiTokenV2 {
        pub fn version(_e: Env) -> u32 {
            2
        }
    }

    #[contract]
    pub struct NdiLendingV2;

    #[contractimpl]
    impl NdiLendingV2 {
        pub fn version(_e: Env) -> u32 {
            2
        }
    }

    #[contract]
    pub struct NdiStakingV2;

    #[contractimpl]
    impl NdiStakingV2 {
        pub fn version(_e: Env) -> u32 {
            2
        }
    }

    // Keep unused imports referenced so the fixture module compiles cleanly
    // regardless of which contract impls are generated.
    #[allow(dead_code)]
    fn _type_anchors(_a: Address, _s: String) {}
}

const UNIT: i128 = 10_000_000;
const COOLDOWN: u64 = 21 * 24 * 60 * 60;

struct Protocol<'a> {
    e: Env,
    owner: Address,
    usdc: TokenClient<'a>,
    usdc_admin: StellarAssetClient<'a>,
    lp: TokenClient<'a>,
    lp_admin: StellarAssetClient<'a>,
    ndi: NdiTokenClient<'a>,
    lending: NdiLendingClient<'a>,
    staking: NdiStakingClient<'a>,
}

fn deploy<'a>() -> Protocol<'a> {
    let e = Env::default();
    e.mock_all_auths();
    e.ledger().set_timestamp(1_700_000_000);
    let owner = Address::generate(&e);

    // Stand-ins for USDC (via the Stellar Asset Contract) and a Soroswap LP token.
    let usdc_sac = e.register_stellar_asset_contract_v2(owner.clone());
    let lp_sac = e.register_stellar_asset_contract_v2(owner.clone());

    let ndi_id = e.register(NdiToken, (owner.clone(),));
    let lending_id = e.register(
        NdiLending,
        (
            owner.clone(),
            usdc_sac.address(),
            String::from_str(&e, "Ndi USDC Vault"),
            String::from_str(&e, "nUSDC"),
            1_000_000 * UNIT,
            500_000_i128, // 5% APR
        ),
    );
    let staking_id = e.register(
        NdiStaking,
        (
            owner.clone(),
            lp_sac.address(),
            ndi_id.clone(),
            2_000_000_i128, // 20% APR in NDI
            UNIT,
            1_000_000 * UNIT,
            COOLDOWN,
        ),
    );

    Protocol {
        usdc: TokenClient::new(&e, &usdc_sac.address()),
        usdc_admin: StellarAssetClient::new(&e, &usdc_sac.address()),
        lp: TokenClient::new(&e, &lp_sac.address()),
        lp_admin: StellarAssetClient::new(&e, &lp_sac.address()),
        ndi: NdiTokenClient::new(&e, &ndi_id),
        lending: NdiLendingClient::new(&e, &lending_id),
        staking: NdiStakingClient::new(&e, &staking_id),
        e,
        owner,
    }
}

fn advance(e: &Env, seconds: u64) {
    let now = e.ledger().timestamp();
    e.ledger().set_timestamp(now + seconds);
}

#[test]
fn deposit_accrue_withdraw() {
    let p = deploy();
    let alice = Address::generate(&p.e);
    let desk = Address::generate(&p.e);
    p.usdc_admin.mint(&alice, &(10_000 * UNIT));
    p.usdc_admin.mint(&desk, &(1_000 * UNIT));

    let shares = p.lending.deposit(&(10_000 * UNIT), &alice, &alice, &alice);
    assert_eq!(shares, 10_000 * UNIT);

    p.lending.set_borrower(&Some(desk.clone()));
    p.lending.borrow(&(4_000 * UNIT));
    assert_eq!(p.usdc.balance(&desk), 5_000 * UNIT);

    advance(&p.e, SECONDS_PER_YEAR);
    // 5% on 4,000 for a year.
    assert_eq!(p.lending.total_debt(), 4_200 * UNIT);
    p.lending.repay(&desk, &(4_200 * UNIT));
    assert_eq!(p.lending.total_debt(), 0);

    let assets = p.lending.redeem(&shares, &alice, &alice, &alice);
    assert!((10_200 * UNIT - 1..=10_200 * UNIT).contains(&assets));
    assert_eq!(p.usdc.balance(&alice), assets);
    assert_eq!(p.lending.total_supply(), 0);
}

#[test]
fn stake_claim_unstake_with_ndi_rewards() {
    let p = deploy();
    let bob = Address::generate(&p.e);
    p.lp_admin.mint(&bob, &(1_000 * UNIT));

    // The owner seeds the NDI reward pool from the initial supply.
    p.staking.fund_rewards(&p.owner, &(100_000 * UNIT));
    assert_eq!(p.ndi.balance(&p.owner), INITIAL_SUPPLY - 100_000 * UNIT);

    p.staking.stake(&bob, &(1_000 * UNIT));
    advance(&p.e, SECONDS_PER_YEAR / 2);

    let claimed = p.staking.claim(&bob);
    assert_eq!(claimed, 100 * UNIT); // 20% APR for half a year on 1,000
    assert_eq!(p.ndi.balance(&bob), 100 * UNIT);

    p.staking.request_unstake(&bob);
    advance(&p.e, COOLDOWN);
    let (amount, reward) = p.staking.unstake(&bob);

    let total_earned = accrued_rewards(1_000 * UNIT, 2_000_000, SECONDS_PER_YEAR / 2 + COOLDOWN)
        .expect("no overflow");
    assert_eq!(amount, 1_000 * UNIT);
    assert_eq!(reward, total_earned - claimed);
    assert_eq!(p.lp.balance(&bob), 1_000 * UNIT);
    assert_eq!(p.ndi.balance(&bob), total_earned);
    assert_eq!(p.staking.total_staked(), 0);
}

#[test]
fn ndi_pause_blocks_staking_rewards() {
    let p = deploy();
    let bob = Address::generate(&p.e);
    p.lp_admin.mint(&bob, &(1_000 * UNIT));
    p.staking.fund_rewards(&p.owner, &(1_000 * UNIT));
    p.staking.stake(&bob, &(1_000 * UNIT));
    advance(&p.e, SECONDS_PER_YEAR);

    // Pausing NDI freezes transfers, so reward payouts fail...
    p.ndi.pause(&p.owner);
    assert!(p.staking.try_claim(&bob).is_err());
    // ...but emergency withdraw only moves LP tokens and still works.
    assert_eq!(p.staking.emergency_withdraw(&bob), 1_000 * UNIT);
    assert_eq!(p.lp.balance(&bob), 1_000 * UNIT);
}

/// Returns true if the most recent events emitted by `contract` include one
/// whose topics start with `topic0` (and optionally `topic1`).
fn has_event(e: &Env, contract: &Address, topic0: &Symbol, topic1: Option<&Symbol>) -> bool {
    let events = e.events().all();
    for i in 0..events.len() {
        let (addr, topics, _data) = events.get(i).unwrap();
        if &addr != contract {
            continue;
        }
        let t0: Val = topics.get(0).unwrap();
        let expected0: Val = topic0.clone().into_val(e);
        if t0.get_payload() != expected0.get_payload() {
            continue;
        }
        match topic1 {
            None => return true,
            Some(t1) => {
                if topics.len() < 2 {
                    continue;
                }
                let actual1: Val = topics.get(1).unwrap();
                let expected1: Val = t1.clone().into_val(e);
                if actual1.get_payload() == expected1.get_payload() {
                    return true;
                }
            }
        }
    }
    false
}

#[test]
fn two_step_admin_transfer_and_upgrade_across_contracts() {
    let p = deploy();
    let new_admin = Address::generate(&p.e);
    let stranger = Address::generate(&p.e);

    // --- NdiToken: propose + accept, unauthorized rejection, events ---
    p.ndi.propose_admin(&p.owner, &new_admin);
    assert!(has_event(
        &p.e,
        &p.ndi.address,
        &Symbol::new(&p.e, "admin_proposed"),
        None
    ));
    // A stranger cannot accept the pending transfer.
    assert!(p.ndi.try_accept_admin(&stranger).is_err());
    p.ndi.accept_admin(&new_admin);
    assert!(has_event(
        &p.e,
        &p.ndi.address,
        &Symbol::new(&p.e, "admin_changed"),
        None
    ));
    // Old admin can no longer propose.
    assert!(p.ndi.try_propose_admin(&p.owner, &stranger).is_err());

    // --- NdiLending: propose + accept, unauthorized rejection, events ---
    p.lending.propose_admin(&p.owner, &new_admin);
    assert!(has_event(
        &p.e,
        &p.lending.address,
        &Symbol::new(&p.e, "admin_proposed"),
        None
    ));
    assert!(p.lending.try_accept_admin(&stranger).is_err());
    p.lending.accept_admin(&new_admin);
    assert!(has_event(
        &p.e,
        &p.lending.address,
        &Symbol::new(&p.e, "admin_changed"),
        None
    ));
    assert!(p.lending.try_propose_admin(&p.owner, &stranger).is_err());

    // --- NdiStaking: propose + accept, unauthorized rejection, events ---
    p.staking.propose_admin(&p.owner, &new_admin);
    assert!(has_event(
        &p.e,
        &p.staking.address,
        &Symbol::new(&p.e, "admin_proposed"),
        None
    ));
    assert!(p.staking.try_accept_admin(&stranger).is_err());
    p.staking.accept_admin(&new_admin);
    assert!(has_event(
        &p.e,
        &p.staking.address,
        &Symbol::new(&p.e, "admin_changed"),
        None
    ));
    assert!(p.staking.try_propose_admin(&p.owner, &stranger).is_err());

    // --- Upgrade: restricted to admin and emits an event ---
    let new_wasm_hash = [7u8; 32];
    // A non-admin cannot upgrade.
    assert!(p.lending.try_upgrade(&stranger, &new_wasm_hash).is_err());
    // The current admin can upgrade and an event is emitted.
    p.lending.upgrade(&new_admin, &new_wasm_hash);
    assert!(has_event(
        &p.e,
        &p.lending.address,
        &Symbol::new(&p.e, "upgraded"),
        None
    ));
}

/// Bounded adversarial loop asserting share/asset accounting parity for the
/// lending vault: total assets must always cover the sum of redeemable shares
/// and no account may ever hold a negative share balance.
#[test]
fn lending_share_asset_parity_invariant_loop() {
    let p = deploy();
    let alice = Address::generate(&p.e);
    let bob = Address::generate(&p.e);
    let desk = Address::generate(&p.e);

    p.usdc_admin.mint(&alice, &(50_000 * UNIT));
    p.usdc_admin.mint(&bob, &(50_000 * UNIT));
    p.usdc_admin.mint(&desk, &(20_000 * UNIT));
    p.lending.set_borrower(&Some(desk.clone()));

    let mut alice_shares: i128 = 0;
    let mut bob_shares: i128 = 0;

    // Deterministic pseudo-random sequence, bounded to keep the test fast.
    let mut seed: u64 = 0x9E37_79B9_7F4A_7C15;
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        seed
    };

    for _ in 0..64 {
        let op = next() % 4;
        match op {
            0 => {
                // Deposit from a random user.
                let amount = ((next() % 5_000) + 1) as i128 * UNIT;
                if next() % 2 == 0 {
                    let shares = p.lending.deposit(&amount, &alice, &alice, &alice);
                    alice_shares += shares;
                } else {
                    let shares = p.lending.deposit(&amount, &bob, &bob, &bob);
                    bob_shares += shares;
                }
            }
            1 => {
                // Borrower draws against the vault.
                let amount = ((next() % 2_000) + 1) as i128 * UNIT;
                let _ = p.lending.try_borrow(&amount);
            }
            2 => {
                // Borrower repays part of the debt.
                let debt = p.lending.total_debt();
                if debt > 0 {
                    let amount = (debt / 2).max(UNIT);
                    let _ = p.lending.try_repay(&desk, &amount);
                }
            }
            _ => {
                // A random user redeems part of their shares.
                let redeem_alice = next() % 2 == 0;
                let (shares, user) = if redeem_alice {
                    (alice_shares, &alice)
                } else {
                    (bob_shares, &bob)
                };
                if shares > 0 {
                    let to_redeem = (shares / 2).max(1);
                    let assets = p.lending.redeem(&to_redeem, user, user, user);
                    assert!(assets >= 0);
                    if redeem_alice {
                        alice_shares -= to_redeem;
                    } else {
                        bob_shares -= to_redeem;
                    }
                }
            }
        }

        // Invariant 1: shares are non-negative.
        assert!(alice_shares >= 0);
        assert!(bob_shares >= 0);
        assert!(p.lending.total_supply() >= 0);

        // Invariant 2: total assets cover the sum of redeemable shares.
        let total_assets = p.lending.total_assets();
        let sum_redeemable = alice_shares + bob_shares;
        assert!(
            total_assets >= sum_redeemable,
            "total_assets {} < sum_redeemable {}",
            total_assets,
            sum_redeemable
        );

        // Advance time so interest accrues between operations.
        advance(&p.e, 3_600);
    }

    // Final sanity: the vault's accounting still balances.
    assert!(p.lending.total_assets() >= alice_shares + bob_shares);
}

/// Uploads a v2 fixture WASM and returns its hash.
fn upload_v2(e: &Env, wasm: &[u8]) -> soroban_sdk::BytesN<32> {
    e.deployer().upload_contract_wasm(wasm)
}

#[test]
fn upgrade_token_preserves_state() {
    let p = deploy();
    let alice = Address::generate(&p.e);
    p.ndi.transfer(&p.owner, &alice, &(1_000 * UNIT));
    let before_owner = p.ndi.balance(&p.owner);
    let before_alice = p.ndi.balance(&alice);

    let wasm = include_bytes!("fixtures/ndi_token_v2.wasm");
    let hash = upload_v2(&p.e, wasm);

    // Non-owner upgrade fails.
    let stranger = Address::generate(&p.e);
    assert!(p.ndi.try_upgrade(&stranger, &hash).is_err());

    // Owner upgrade succeeds and emits the Upgraded event.
    p.ndi.upgrade(&p.owner, &hash);
    assert!(has_event(
        &p.e,
        &p.ndi.address,
        &Symbol::new(&p.e, "upgraded"),
        None
    ));

    // Balances and config remain readable after upgrade.
    assert_eq!(p.ndi.balance(&p.owner), before_owner);
    assert_eq!(p.ndi.balance(&alice), before_alice);
    assert_eq!(p.ndi.total_supply(), INITIAL_SUPPLY);
    assert_eq!(p.ndi.admin(), p.owner);
}

#[test]
fn upgrade_lending_preserves_state() {
    let p = deploy();
    let alice = Address::generate(&p.e);
    let desk = Address::generate(&p.e);
    p.usdc_admin.mint(&alice, &(10_000 * UNIT));
    p.usdc_admin.mint(&desk, &(1_000 * UNIT));

    let shares = p.lending.deposit(&(10_000 * UNIT), &alice, &alice, &alice);
    p.lending.set_borrower(&Some(desk.clone()));
    p.lending.borrow(&(4_000 * UNIT));
    let debt_before = p.lending.total_debt();
    let supply_before = p.lending.total_supply();
    let assets_before = p.lending.total_assets();

    let wasm = include_bytes!("fixtures/ndi_lending_v2.wasm");
    let hash = upload_v2(&p.e, wasm);

    let stranger = Address::generate(&p.e);
    assert!(p.lending.try_upgrade(&stranger, &hash).is_err());

    p.lending.upgrade(&p.owner, &hash);
    assert!(has_event(
        &p.e,
        &p.lending.address,
        &Symbol::new(&p.e, "upgraded"),
        None
    ));

    // Config, balances and debt remain readable after upgrade.
    assert_eq!(p.lending.admin(), p.owner);
    assert_eq!(p.lending.total_supply(), supply_before);
    assert_eq!(p.lending.total_assets(), assets_before);
    assert_eq!(p.lending.total_debt(), debt_before);
    assert_eq!(p.lending.balance_of(&alice), shares);
    assert_eq!(p.usdc.balance(&desk), 5_000 * UNIT);
}

#[test]
fn upgrade_staking_preserves_state() {
    let p = deploy();
    let bob = Address::generate(&p.e);
    p.lp_admin.mint(&bob, &(1_000 * UNIT));
    p.staking.fund_rewards(&p.owner, &(100_000 * UNIT));
    p.staking.stake(&bob, &(1_000 * UNIT));
    advance(&p.e, SECONDS_PER_YEAR / 2);

    let staked_before = p.staking.total_staked();
    let stake_before = p.staking.stake_of(&bob);

    let wasm = include_bytes!("fixtures/ndi_staking_v2.wasm");
    let hash = upload_v2(&p.e, wasm);

    let stranger = Address::generate(&p.e);
    assert!(p.staking.try_upgrade(&stranger, &hash).is_err());

    p.staking.upgrade(&p.owner, &hash);
    assert!(has_event(
        &p.e,
        &p.staking.address,
        &Symbol::new(&p.e, "upgraded"),
        None
    ));

    // Stakes and config remain readable after upgrade.
    assert_eq!(p.staking.admin(), p.owner);
    assert_eq!(p.staking.total_staked(), staked_before);
    assert_eq!(p.staking.stake_of(&bob), stake_before);
    assert_eq!(p.staking.cooldown(), COOLDOWN);
}

extern crate std;

use soroban_sdk::{
    testutils::{Address as _, Events as _, Ledger as _, MockAuth, MockAuthInvoke},
    token::StellarAssetClient,
    vec, Address, Env, Error, Event, IntoVal, String,
};

use crate::{
    AdminChanged, AdminProposed, NdiToken, NdiTokenClient, RewardDistributed, TokenError, Upgraded,
    DECIMALS, INITIAL_SUPPLY, MAX_SUPPLY,
};

const UNIT: i128 = 10_000_000;
const PAUSED: Error = Error::from_contract_error(1000);

struct Setup<'a> {
    e: Env,
    owner: Address,
    id: Address,
    token: NdiTokenClient<'a>,
}

fn setup<'a>() -> Setup<'a> {
    let e = Env::default();
    e.mock_all_auths();
    let owner = Address::generate(&e);
    let id = e.register(NdiToken, (owner.clone(),));
    let token = NdiTokenClient::new(&e, &id);
    Setup {
        e,
        owner,
        id,
        token,
    }
}

/// Replaces blanket auth mocking with a single signature from `signer`.
fn sign_as(s: &Setup, signer: &Address, fn_name: &str, args: soroban_sdk::Vec<soroban_sdk::Val>) {
    s.e.mock_auths(&[MockAuth {
        address: signer,
        invoke: &MockAuthInvoke {
            contract: &s.id,
            fn_name,
            args,
            sub_invokes: &[],
        },
    }]);
}

#[test]
fn version_returns_crate_version() {
    let s = setup();
    assert_eq!(
        s.token.version(),
        String::from_str(&s.e, env!("CARGO_PKG_VERSION"))
    );
}

#[test]
fn constructor_sets_metadata_owner_and_initial_supply() {
    let s = setup();
    assert_eq!(s.token.name(), String::from_str(&s.e, "Ndi-Point"));
    assert_eq!(s.token.symbol(), String::from_str(&s.e, "NDI"));
    assert_eq!(s.token.decimals(), DECIMALS);
    assert_eq!(s.token.get_owner(), Some(s.owner.clone()));
    assert_eq!(s.token.total_supply(), INITIAL_SUPPLY);
    assert_eq!(s.token.balance(&s.owner), INITIAL_SUPPLY);
    assert_eq!(s.token.cap(), MAX_SUPPLY);
    assert_eq!(s.token.max_supply(), MAX_SUPPLY);
    assert_eq!(s.token.remaining_supply(), MAX_SUPPLY - INITIAL_SUPPLY);
}

#[test]
fn owner_can_mint() {
    let s = setup();
    let user = Address::generate(&s.e);
    s.token.mint(&user, &(1_000 * UNIT));
    assert_eq!(s.token.balance(&user), 1_000 * UNIT);
    assert_eq!(s.token.total_supply(), INITIAL_SUPPLY + 1_000 * UNIT);
}

#[test]
fn mint_requires_owner_auth() {
    let s = setup();
    let attacker = Address::generate(&s.e);
    sign_as(&s, &attacker, "mint", (&attacker, 1_i128).into_val(&s.e));
    assert!(s.token.try_mint(&attacker, &1).is_err());
    assert_eq!(s.token.balance(&attacker), 0);
}

#[test]
fn mint_rejects_zero_amount() {
    let s = setup();
    let user = Address::generate(&s.e);
    assert_eq!(
        s.token.try_mint(&user, &0),
        Err(Ok(TokenError::InvalidAmount))
    );
}

#[test]
fn mint_cannot_exceed_max_supply() {
    let s = setup();
    let user = Address::generate(&s.e);
    let room = s.token.remaining_supply();
    s.token.mint(&user, &room);
    assert_eq!(s.token.remaining_supply(), 0);
    assert_eq!(
        s.token.try_mint(&user, &1),
        Err(Ok(TokenError::ExceedsMaxSupply))
    );
}

#[test]
fn transfer_and_transfer_from() {
    let s = setup();
    let alice = Address::generate(&s.e);
    let bob = Address::generate(&s.e);
    s.token.transfer(&s.owner, &alice, &(100 * UNIT));
    assert_eq!(s.token.balance(&alice), 100 * UNIT);

    let ledger = s.e.ledger().sequence();
    s.token.approve(&alice, &bob, &(40 * UNIT), &(ledger + 100));
    s.token.transfer_from(&bob, &alice, &bob, &(40 * UNIT));
    assert_eq!(s.token.balance(&bob), 40 * UNIT);
    assert_eq!(s.token.allowance(&alice, &bob), 0);
}

#[test]
fn transfer_more_than_balance_fails() {
    let s = setup();
    let alice = Address::generate(&s.e);
    let bob = Address::generate(&s.e);
    s.token.transfer(&s.owner, &alice, &10);
    assert!(s.token.try_transfer(&alice, &bob, &11).is_err());
}

#[test]
fn burn_reduces_supply() {
    let s = setup();
    s.token.burn(&s.owner, &(1_000 * UNIT));
    assert_eq!(s.token.total_supply(), INITIAL_SUPPLY - 1_000 * UNIT);
    assert_eq!(s.token.balance(&s.owner), INITIAL_SUPPLY - 1_000 * UNIT);
}

#[test]
fn pause_blocks_transfers_burns_and_mints() {
    let s = setup();
    let user = Address::generate(&s.e);
    s.token.pause(&s.owner);
    assert!(s.token.paused());

    assert_eq!(s.token.try_transfer(&s.owner, &user, &1), Err(Ok(PAUSED)));
    assert_eq!(s.token.try_burn(&s.owner, &1), Err(Ok(PAUSED)));
    assert!(s.token.try_mint(&user, &1).is_err());
    assert!(s
        .token
        .try_distribute_reward(&user, &1, &String::from_str(&s.e, "x"))
        .is_err());

    s.token.unpause(&s.owner);
    s.token.transfer(&s.owner, &user, &1);
    assert_eq!(s.token.balance(&user), 1);
}

#[test]
fn pause_requires_owner_auth() {
    let s = setup();
    let attacker = Address::generate(&s.e);
    sign_as(&s, &attacker, "pause", (&attacker,).into_val(&s.e));
    assert!(s.token.try_pause(&attacker).is_err());
    assert!(!s.token.paused());
}

#[test]
fn distribute_reward_mints_records_time_and_emits_event() {
    let s = setup();
    let user = Address::generate(&s.e);
    s.e.ledger().set_timestamp(12_345);
    let reason = String::from_str(&s.e, "liquidity mining");

    s.token.distribute_reward(&user, &(5 * UNIT), &reason);

    let expected = RewardDistributed {
        recipient: user.clone(),
        amount: 5 * UNIT,
        reason: reason.clone(),
    }
    .to_xdr(&s.e, &s.id);
    assert!(s.e.events().all().events().contains(&expected));
    assert_eq!(s.token.balance(&user), 5 * UNIT);
    assert_eq!(s.token.last_reward_at(&user), 12_345);
}

#[test]
fn distribute_reward_rejects_zero_amount() {
    let s = setup();
    let user = Address::generate(&s.e);
    let reason = String::from_str(&s.e, "x");
    assert_eq!(
        s.token.try_distribute_reward(&user, &0, &reason),
        Err(Ok(TokenError::InvalidAmount))
    );
}

#[test]
fn distribute_rewards_batch() {
    let s = setup();
    let a = Address::generate(&s.e);
    let b = Address::generate(&s.e);
    let reason = String::from_str(&s.e, "epoch 1");
    s.token.distribute_rewards(
        &vec![&s.e, a.clone(), b.clone()],
        &vec![&s.e, 3 * UNIT, 7 * UNIT],
        &reason,
    );
    assert_eq!(s.token.balance(&a), 3 * UNIT);
    assert_eq!(s.token.balance(&b), 7 * UNIT);
}

#[test]
fn distribute_rewards_validates_input() {
    let s = setup();
    let a = Address::generate(&s.e);
    let reason = String::from_str(&s.e, "x");
    assert_eq!(
        s.token
            .try_distribute_rewards(&vec![&s.e, a.clone()], &vec![&s.e, 1, 2], &reason),
        Err(Ok(TokenError::LengthMismatch))
    );
    assert_eq!(
        s.token
            .try_distribute_rewards(&vec![&s.e], &vec![&s.e], &reason),
        Err(Ok(TokenError::EmptyBatch))
    );
    assert_eq!(
        s.token
            .try_distribute_rewards(&vec![&s.e, a.clone()], &vec![&s.e, 0], &reason),
        Err(Ok(TokenError::InvalidAmount))
    );
    let too_much = s.token.remaining_supply() + 1;
    assert_eq!(
        s.token
            .try_distribute_rewards(&vec![&s.e, a], &vec![&s.e, too_much], &reason),
        Err(Ok(TokenError::ExceedsMaxSupply))
    );
}

#[test]
fn recover_tokens_sends_foreign_tokens() {
    let s = setup();
    let sac_admin = Address::generate(&s.e);
    let foreign = s.e.register_stellar_asset_contract_v2(sac_admin);
    StellarAssetClient::new(&s.e, &foreign.address()).mint(&s.id, &500);
    let to = Address::generate(&s.e);

    s.token.recover_tokens(&foreign.address(), &to, &500);
    assert_eq!(
        soroban_sdk::token::TokenClient::new(&s.e, &foreign.address()).balance(&to),
        500
    );
}

#[test]
fn recover_tokens_rejects_own_token() {
    let s = setup();
    let to = Address::generate(&s.e);
    assert_eq!(
        s.token.try_recover_tokens(&s.id, &to, &1),
        Err(Ok(TokenError::CannotRecoverSelf))
    );
}

#[test]
fn ownership_transfer_two_step() {
    let s = setup();
    let new_owner = Address::generate(&s.e);
    let ledger = s.e.ledger().sequence();
    s.token.transfer_ownership(&new_owner, &(ledger + 100));
    s.token.accept_ownership();
    assert_eq!(s.token.get_owner(), Some(new_owner));
}

#[test]
fn set_admin_requires_admin_auth() {
    let s = setup();
    let attacker = Address::generate(&s.e);
    let new_admin = Address::generate(&s.e);
    sign_as(
        &s,
        &attacker,
        "set_admin",
        (&attacker, new_admin.clone()).into_val(&s.e),
    );
    assert!(s.token.try_set_admin(&new_admin).is_err());
    assert_eq!(s.token.get_admin(), Some(s.owner.clone()));
}

#[test]
fn upgrade_requires_admin_auth() {
    let s = setup();
    let attacker = Address::generate(&s.e);
    let wasm_hash = soroban_sdk::BytesN::from_array(&s.e, &[0u8; 32]);
    sign_as(
        &s,
        &attacker,
        "upgrade",
        (&attacker, wasm_hash.clone()).into_val(&s.e),
    );
    assert!(s.token.try_upgrade(&wasm_hash).is_err());
}

#[test]
fn admin_transfer_two_step_emits_events() {
    let s = setup();
    let new_admin = Address::generate(&s.e);

    s.token.propose_admin(&new_admin);
    let proposed = AdminProposed {
        current_admin: s.owner.clone(),
        proposed_admin: new_admin.clone(),
    }
    .to_xdr(&s.e, &s.id);
    assert!(s.e.events().all().events().contains(&proposed));
    assert_eq!(s.token.get_admin(), Some(s.owner.clone()));

    s.token.accept_admin();
    let changed = AdminChanged {
        old_admin: s.owner.clone(),
        new_admin: new_admin.clone(),
    }
    .to_xdr(&s.e, &s.id);
    assert!(s.e.events().all().events().contains(&changed));
    assert_eq!(s.token.get_admin(), Some(new_admin));
}

#[test]
fn accept_admin_rejects_wrong_caller() {
    let s = setup();
    let new_admin = Address::generate(&s.e);
    let attacker = Address::generate(&s.e);
    s.token.propose_admin(&new_admin);
    sign_as(&s, &attacker, "accept_admin", (&attacker,).into_val(&s.e));
    assert!(s.token.try_accept_admin().is_err());
    assert_eq!(s.token.get_admin(), Some(s.owner.clone()));
}

#[test]
fn upgrade_emits_event() {
    let s = setup();
    let wasm_hash = soroban_sdk::BytesN::from_array(&s.e, &[7u8; 32]);
    s.token.upgrade(&wasm_hash);
    let expected = Upgraded {
        admin: s.owner.clone(),
        wasm_hash: wasm_hash.clone(),
    }
    .to_xdr(&s.e, &s.id);
    assert!(s.e.events().all().events().contains(&expected));
}

/// Prints the persistent/temporary storage footprint of the contract so the
/// packed-storage refactor can be compared before/after.
#[test]
fn storage_footprint_report() {
    let s = setup();
    let user = Address::generate(&s.e);
    s.token.mint(&user, &(1_000 * UNIT));
    s.token.distribute_reward(&user, &(5 * UNIT), &String::from_str(&s.e, "footprint"));

    let persistent = s.e.storage().persistent().len();
    let temporary = s.e.storage().temporary().len();
    let instance = s.e.storage().instance().len();
    std::println!(
        "storage footprint: instance={} persistent={} temporary={} total={}",
        instance,
        persistent,
        temporary,
        instance + persistent + temporary
    );
    assert!(persistent > 0);
}

/// Budget/cost snapshot tests (#385).
///
/// Records `env.cost_estimate().cpu_insns()` and `env.cost_estimate().mem_bytes()`
/// for every public entry point into `cost-snapshot.json` (next to this crate's
/// `Cargo.toml`) and fails when any metric regresses by more than 10% versus the
/// committed snapshot. Set `UPDATE_COST_SNAPSHOTS=1` to rewrite the snapshot.
mod cost_snapshot {
    use super::*;
    use std::collections::BTreeMap;
    use std::format;
    use std::fs;
    use std::path::PathBuf;
    use std::string::String as StdString;

    /// Maximum tolerated regression (in percent) versus the committed snapshot.
    const MAX_REGRESSION_PERCENT: u128 = 10;

    const SNAPSHOT_PATH: &str = "cost-snapshot.json";

    #[derive(Clone, Copy, Debug)]
    struct Cost {
        cpu_insns: u64,
        mem_bytes: u64,
    }

    fn snapshot_path() -> PathBuf {
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(SNAPSHOT_PATH)
    }

    /// Runs `f` and returns the CPU/memory cost it consumed.
    fn measure<F: FnOnce()>(f: F) -> Cost {
        let e = Env::default();
        e.mock_all_auths();
        f();
        let cost = e.cost_estimate();
        Cost {
            cpu_insns: cost.cpu_insns(),
            mem_bytes: cost.mem_bytes(),
        }
    }

    fn fresh_setup(e: &Env) -> (Address, Address, NdiTokenClient<'_>) {
        let owner = Address::generate(e);
        let id = e.register(NdiToken, (owner.clone(),));
        let token = NdiTokenClient::new(e, &id);
        (owner, id, token)
    }

    /// Collects the cost of every public entry point of `NdiToken`.
    fn collect_costs() -> BTreeMap<&'static str, Cost> {
        let mut costs = BTreeMap::new();

        // --- metadata getters ---
        costs.insert(
            "name",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.name();
            }),
        );
        costs.insert(
            "symbol",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.symbol();
            }),
        );
        costs.insert(
            "decimals",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.decimals();
            }),
        );
        costs.insert(
            "total_supply",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.total_supply();
            }),
        );
        costs.insert(
            "balance",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                token.balance(&owner);
            }),
        );
        costs.insert(
            "allowance",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                let spender = Address::generate(&e);
                token.allowance(&owner, &spender);
            }),
        );
        costs.insert(
            "get_owner",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.get_owner();
            }),
        );
        costs.insert(
            "get_admin",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.get_admin();
            }),
        );
        costs.insert(
            "cap",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.cap();
            }),
        );
        costs.insert(
            "max_supply",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.max_supply();
            }),
        );
        costs.insert(
            "remaining_supply",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.remaining_supply();
            }),
        );
        costs.insert(
            "paused",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                token.paused();
            }),
        );
        costs.insert(
            "last_reward_at",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                token.last_reward_at(&owner);
            }),
        );

        // --- token operations ---
        costs.insert(
            "transfer",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                let to = Address::generate(&e);
                token.transfer(&owner, &to, &(10 * UNIT));
            }),
        );
        costs.insert(
            "approve",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                let spender = Address::generate(&e);
                let ledger = e.ledger().sequence();
                token.approve(&owner, &spender, &(10 * UNIT), &(ledger + 100));
            }),
        );
        costs.insert(
            "transfer_from",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                let spender = Address::generate(&e);
                let to = Address::generate(&e);
                let ledger = e.ledger().sequence();
                token.approve(&owner, &spender, &(10 * UNIT), &(ledger + 100));
                token.transfer_from(&spender, &owner, &to, &(10 * UNIT));
            }),
        );
        costs.insert(
            "mint",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let to = Address::generate(&e);
                token.mint(&to, &(10 * UNIT));
            }),
        );
        costs.insert(
            "burn",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                token.burn(&owner, &(10 * UNIT));
            }),
        );

        // --- rewards ---
        costs.insert(
            "distribute_reward",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let to = Address::generate(&e);
                token.distribute_reward(&to, &(5 * UNIT), &String::from_str(&e, "cost"));
            }),
        );
        costs.insert(
            "distribute_rewards",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let a = Address::generate(&e);
                let b = Address::generate(&e);
                token.distribute_rewards(
                    &vec![&e, a, b],
                    &vec![&e, 3 * UNIT, 7 * UNIT],
                    &String::from_str(&e, "cost"),
                );
            }),
        );

        // --- pause ---
        costs.insert(
            "pause",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                token.pause(&owner);
            }),
        );
        costs.insert(
            "unpause",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (owner, _, token) = fresh_setup(&e);
                token.pause(&owner);
                token.unpause(&owner);
            }),
        );

        // --- recovery ---
        costs.insert(
            "recover_tokens",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, id, token) = fresh_setup(&e);
                let sac_admin = Address::generate(&e);
                let foreign = e.register_stellar_asset_contract_v2(sac_admin);
                StellarAssetClient::new(&e, &foreign.address()).mint(&id, &500);
                let to = Address::generate(&e);
                token.recover_tokens(&foreign.address(), &to, &500);
            }),
        );

        // --- ownership / admin ---
        costs.insert(
            "transfer_ownership",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let new_owner = Address::generate(&e);
                let ledger = e.ledger().sequence();
                token.transfer_ownership(&new_owner, &(ledger + 100));
            }),
        );
        costs.insert(
            "accept_ownership",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let new_owner = Address::generate(&e);
                let ledger = e.ledger().sequence();
                token.transfer_ownership(&new_owner, &(ledger + 100));
                token.accept_ownership();
            }),
        );
        costs.insert(
            "propose_admin",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let new_admin = Address::generate(&e);
                token.propose_admin(&new_admin);
            }),
        );
        costs.insert(
            "accept_admin",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let new_admin = Address::generate(&e);
                token.propose_admin(&new_admin);
                token.accept_admin();
            }),
        );
        costs.insert(
            "set_admin",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let new_admin = Address::generate(&e);
                token.set_admin(&new_admin);
            }),
        );
        costs.insert(
            "upgrade",
            measure(|_| {
                let e = Env::default();
                e.mock_all_auths();
                let (_, _, token) = fresh_setup(&e);
                let wasm_hash = soroban_sdk::BytesN::from_array(&e, &[7u8; 32]);
                token.upgrade(&wasm_hash);
            }),
        );

        costs
    }

    fn render_snapshot(costs: &BTreeMap<&'static str, Cost>) -> StdString {
        let mut out = StdString::from("{\n");
        let mut first = true;
        for (name, cost) in costs {
            if !first {
                out.push_str(",\n");
            }
            first = false;
            out.push_str(&format!(
                "  \"{}\": {{ \"cpu_insns\": {}, \"mem_bytes\": {} }}",
                name, cost.cpu_insns, cost.mem_bytes
            ));
        }
        out.push_str("\n}\n");
        out
    }

    /// Minimal parser for the flat snapshot format written by `render_snapshot`.
    fn parse_snapshot(contents: &str) -> BTreeMap<StdString, Cost> {
        let mut map = BTreeMap::new();
        for line in contents.lines() {
            let line = line.trim().trim_end_matches(',');
            if !line.starts_with('"') {
                continue;
            }
            let Some(entry) = line.strip_suffix('}') else {
                continue;
            };
            let Some((name_part, rest)) = entry.split_once("\": {") else {
                continue;
            };
            let name = name_part.trim_start_matches('"').to_string();
            let mut cpu = None;
            let mut mem = None;
            for field in rest.split(',') {
                let field = field.trim();
                if let Some(v) = field.strip_prefix("\"cpu_insns\":") {
                    cpu = v.trim().parse::<u64>().ok();
                } else if let Some(v) = field.strip_prefix("\"mem_bytes\":") {
                    mem = v.trim().parse::<u64>().ok();
                }
            }
            if let (Some(cpu_insns), Some(mem_bytes)) = (cpu, mem) {
                map.insert(name, Cost { cpu_insns, mem_bytes });
            }
        }
        map
    }

    fn regressed(baseline: u64, current: u64) -> bool {
        if baseline == 0 {
            return current > 0;
        }
        let allowed = baseline as u128 + (baseline as u128 * MAX_REGRESSION_PERCENT) / 100;
        current as u128 > allowed
    }

    #[test]
    fn cost_snapshot() {
        let current = collect_costs();
        let path = snapshot_path();
        let update = std::env::var("UPDATE_COST_SNAPSHOTS").as_deref() == Ok("1");

        if update || !path.exists() {
            fs::write(&path, render_snapshot(&current))
                .unwrap_or_else(|err| panic!("failed to write {}: {}", path.display(), err));
            std::println!("cost snapshot written to {}", path.display());
            return;
        }

        let contents = fs::read_to_string(&path)
            .unwrap_or_else(|err| panic!("failed to read {}: {}", path.display(), err));
        let baseline = parse_snapshot(&contents);

        let mut failures = Vec::new();
        for (name, cost) in &current {
            let Some(base) = baseline.get(*name) else {
                failures.push(format!("{}: missing from committed snapshot", name));
                continue;
            };
            if regressed(base.cpu_insns, cost.cpu_insns) {
                failures.push(format!(
                    "{}: cpu_insns regressed {} -> {} (>{}%)",
                    name, base.cpu_insns, cost.cpu_insns, MAX_REGRESSION_PERCENT
                ));
            }
            if regressed(base.mem_bytes, cost.mem_bytes) {
                failures.push(format!(
                    "{}: mem_bytes regressed {} -> {} (>{}%)",
                    name, base.mem_bytes, cost.mem_bytes, MAX_REGRESSION_PERCENT
                ));
            }
        }

        assert!(
            failures.is_empty(),
            "cost snapshot regressions detected (run with UPDATE_COST_SNAPSHOTS=1 to refresh):\n{}",
            failures.join("\n")
        );
    }
}

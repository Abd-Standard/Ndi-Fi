/**
 * Tests for stats.js helper functions (issue #149)
 * Node built-in test runner — no external dependencies.
 *
 * Run: node --test web/stats.test.js
 */

import { describe, it } from 'node:test';
import assert from 'node:assert/strict';

// ── Inline the pure helpers so we don't have to load the full stats.js
// (which accesses DOM globals on import) ──────────────────────────────────────

function fmtUsd(value) {
  if (!Number.isFinite(value)) return '—';
  if (value >= 1e9) return `$${(value / 1e9).toFixed(2)}B`;
  if (value >= 1e6) return `$${(value / 1e6).toFixed(2)}M`;
  if (value >= 1e3) return `$${(value / 1e3).toFixed(1)}K`;
  return `$${value.toFixed(2)}`;
}

function fmtToken(value, symbol = '') {
  if (!Number.isFinite(value)) return '—';
  const display = value >= 1e6
    ? `${(value / 1e6).toFixed(2)}M`
    : value >= 1e3
    ? `${(value / 1e3).toFixed(1)}K`
    : value.toLocaleString();
  return symbol ? `${display} ${symbol}` : display;
}

function fmtPct(pct) {
  if (!Number.isFinite(pct)) return '—';
  return `${pct.toFixed(2)}%`;
}

// ── fmtUsd ────────────────────────────────────────────────────────────────────
describe('fmtUsd', () => {
  it('formats billions', () => assert.equal(fmtUsd(1_500_000_000), '$1.50B'));
  it('formats millions', () => assert.equal(fmtUsd(2_400_000),   '$2.40M'));
  it('formats thousands', () => assert.equal(fmtUsd(5_300),      '$5.3K'));
  it('formats sub-thousand', () => assert.equal(fmtUsd(42.5),    '$42.50'));
  it('formats zero', () => assert.equal(fmtUsd(0),               '$0.00'));
  it('returns dash for NaN', () => assert.equal(fmtUsd(NaN),     '—'));
  it('returns dash for Infinity', () => assert.equal(fmtUsd(Infinity), '—'));
  it('returns dash for negative Infinity', () => assert.equal(fmtUsd(-Infinity), '—'));
});

// ── fmtToken ──────────────────────────────────────────────────────────────────
describe('fmtToken', () => {
  it('formats millions with symbol', () => assert.equal(fmtToken(8_500_000, 'NDI'), '8.50M NDI'));
  it('formats thousands with symbol', () => assert.equal(fmtToken(1_200, 'NDI'),    '1.2K NDI'));
  it('formats small amounts', () => assert.equal(fmtToken(42, 'NDI'),               '42 NDI'));
  it('formats without symbol', () => assert.equal(fmtToken(1_000_000),              '1.00M'));
  it('returns dash for NaN', () => assert.equal(fmtToken(NaN, 'NDI'),               '—'));
});

// ── fmtPct ────────────────────────────────────────────────────────────────────
describe('fmtPct', () => {
  it('formats integer percent', () => assert.equal(fmtPct(50),     '50.00%'));
  it('formats decimal percent', () => assert.equal(fmtPct(4.75),   '4.75%'));
  it('formats zero', () => assert.equal(fmtPct(0),                 '0.00%'));
  it('formats 100', () => assert.equal(fmtPct(100),                '100.00%'));
  it('returns dash for NaN', () => assert.equal(fmtPct(NaN),       '—'));
});

// ── Stats data shape ──────────────────────────────────────────────────────────
describe('stats data contract', () => {
  const mockData = {
    tvlUsd:              1_240_000,
    borrowsUsd:            620_000,
    stakedNdi:          8_500_000,
    aprPct:                   4.75,
    utilisationPct:          50,
    collateralFactorPct:     75,
  };

  it('TVL renders correctly', () =>
    assert.equal(fmtUsd(mockData.tvlUsd), '$1.24M'));

  it('borrows renders correctly', () =>
    assert.equal(fmtUsd(mockData.borrowsUsd), '$620.0K'));

  it('staked renders correctly', () =>
    assert.equal(fmtToken(mockData.stakedNdi, 'NDI'), '8.50M NDI'));

  it('APR renders correctly', () =>
    assert.equal(fmtPct(mockData.aprPct), '4.75%'));

  it('utilisation is within 0-100', () => {
    assert.ok(mockData.utilisationPct >= 0);
    assert.ok(mockData.utilisationPct <= 100);
  });

  it('collateral factor is within 0-100', () => {
    assert.ok(mockData.collateralFactorPct >= 0);
    assert.ok(mockData.collateralFactorPct <= 100);
  });

  it('utilisation < collateral factor (sane protocol config)', () =>
    assert.ok(mockData.utilisationPct < mockData.collateralFactorPct));
});

// ── Lending metrics helpers (issue #392) ──────────────────────────────────────
// Mirrors the pure logic used by the lending screen: a small state machine for
// loading/error transitions and the >90% utilisation warning threshold.

const UTILISATION_WARN_PCT = 90;

function isHighUtilisation(utilisationPct) {
  return Number.isFinite(utilisationPct) && utilisationPct > UTILISATION_WARN_PCT;
}

function createLendingMetricsState() {
  return { status: 'idle', data: null, error: null };
}

function lendingMetricsLoading(state) {
  return { ...state, status: 'loading', error: null };
}

function lendingMetricsLoaded(state, data) {
  return { ...state, status: 'ready', data, error: null };
}

function lendingMetricsFailed(state, error) {
  return { ...state, status: 'error', error: error?.message ?? String(error) };
}

describe('lending metrics state transitions', () => {
  it('starts idle with no data or error', () => {
    const s = createLendingMetricsState();
    assert.equal(s.status, 'idle');
    assert.equal(s.data, null);
    assert.equal(s.error, null);
  });

  it('idle -> loading clears any previous error', () => {
    const failed = lendingMetricsFailed(createLendingMetricsState(), new Error('rpc down'));
    const loading = lendingMetricsLoading(failed);
    assert.equal(loading.status, 'loading');
    assert.equal(loading.error, null);
  });

  it('loading -> ready stores data and clears error', () => {
    const payload = { utilisationPct: 42, availableLiquidity: 1_000, depositCap: 5_000 };
    const ready = lendingMetricsLoaded(lendingMetricsLoading(createLendingMetricsState()), payload);
    assert.equal(ready.status, 'ready');
    assert.deepEqual(ready.data, payload);
    assert.equal(ready.error, null);
  });

  it('loading -> error records the message and keeps prior data', () => {
    const payload = { utilisationPct: 42, availableLiquidity: 1_000, depositCap: 5_000 };
    const ready = lendingMetricsLoaded(createLendingMetricsState(), payload);
    const failed = lendingMetricsFailed(lendingMetricsLoading(ready), new Error('timeout'));
    assert.equal(failed.status, 'error');
    assert.equal(failed.error, 'timeout');
    assert.deepEqual(failed.data, payload);
  });

  it('error -> loading -> ready recovers', () => {
    const failed = lendingMetricsFailed(createLendingMetricsState(), new Error('boom'));
    const recovered = lendingMetricsLoaded(
      lendingMetricsLoading(failed),
      { utilisationPct: 10, availableLiquidity: 9_000, depositCap: 10_000 },
    );
    assert.equal(recovered.status, 'ready');
    assert.equal(recovered.error, null);
    assert.equal(recovered.data.utilisationPct, 10);
  });

  it('accepts non-Error failure values', () => {
    const failed = lendingMetricsFailed(createLendingMetricsState(), 'network error');
    assert.equal(failed.status, 'error');
    assert.equal(failed.error, 'network error');
  });
});

describe('utilisation warning threshold', () => {
  it('does not warn below 90%', () => assert.equal(isHighUtilisation(89.99), false));
  it('does not warn at exactly 90%', () => assert.equal(isHighUtilisation(90), false));
  it('warns just above 90%', () => assert.equal(isHighUtilisation(90.01), true));
  it('warns at 100%', () => assert.equal(isHighUtilisation(100), true));
  it('does not warn for zero', () => assert.equal(isHighUtilisation(0), false));
  it('does not warn for NaN', () => assert.equal(isHighUtilisation(NaN), false));
  it('does not warn for Infinity', () => assert.equal(isHighUtilisation(Infinity), false));
});

// ── Unstake cooldown countdown (issue #393) ───────────────────────────────────
// Mirrors the pure countdown helper: remaining time is derived from ledger time
// (not the local clock) so client clock skew cannot enable the button early.

function unstakeCountdown({ unstakeRequestedAt, cooldown, ledgerTime }) {
  if (unstakeRequestedAt == null || !Number.isFinite(unstakeRequestedAt)) {
    return { available: true, remainingMs: 0, remainingSec: 0 };
  }
  const readyAt = unstakeRequestedAt + cooldown;
  const remainingMs = Math.max(0, readyAt - ledgerTime);
  return {
    available: remainingMs === 0,
    remainingMs,
    remainingSec: Math.ceil(remainingMs / 1000),
  };
}

function fmtCountdown(remainingSec) {
  if (!Number.isFinite(remainingSec) || remainingSec <= 0) return '0s';
  const total = Math.floor(remainingSec);
  const d = Math.floor(total / 86400);
  const h = Math.floor((total % 86400) / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const parts = [];
  if (d) parts.push(`${d}d`);
  if (h) parts.push(`${h}h`);
  if (m) parts.push(`${m}m`);
  if (s || parts.length === 0) parts.push(`${s}s`);
  return parts.join(' ');
}

describe('unstake cooldown countdown', () => {
  const COOLDOWN = 7 * 24 * 60 * 60 * 1000; // 7 days in ms
  const REQUESTED_AT = 1_700_000_000_000;

  it('reports full cooldown remaining right after request', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT,
    });
    assert.equal(c.available, false);
    assert.equal(c.remainingMs, COOLDOWN);
    assert.equal(c.remainingSec, COOLDOWN / 1000);
  });

  it('counts down as ledger time advances', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT + 3 * 24 * 60 * 60 * 1000,
    });
    assert.equal(c.available, false);
    assert.equal(c.remainingSec, 4 * 24 * 60 * 60);
  });

  it('is available at exactly zero remaining time', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT + COOLDOWN,
    });
    assert.equal(c.available, true);
    assert.equal(c.remainingMs, 0);
    assert.equal(c.remainingSec, 0);
  });

  it('clamps to zero when ledger time is past the cooldown', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT + COOLDOWN + 60_000,
    });
    assert.equal(c.available, true);
    assert.equal(c.remainingMs, 0);
    assert.equal(c.remainingSec, 0);
  });

  it('is available when no unstake was requested', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: null,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT,
    });
    assert.equal(c.available, true);
    assert.equal(c.remainingMs, 0);
  });

  it('uses ledger time, not local time, when the local clock is ahead', () => {
    // Local clock claims the cooldown is over, but ledger time says otherwise.
    const localNow = REQUESTED_AT + COOLDOWN + 60_000;
    const ledgerNow = REQUESTED_AT + 60_000;
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: ledgerNow,
    });
    assert.equal(c.available, false);
    assert.equal(c.remainingMs, COOLDOWN - 60_000);
    assert.ok(localNow > REQUESTED_AT + COOLDOWN);
  });

  it('uses ledger time when the local clock is behind', () => {
    // Local clock lags, but ledger time shows the cooldown has elapsed.
    const ledgerNow = REQUESTED_AT + COOLDOWN + 5_000;
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: ledgerNow,
    });
    assert.equal(c.available, true);
    assert.equal(c.remainingMs, 0);
  });

  it('rounds partial seconds up so the button never enables early', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: COOLDOWN,
      ledgerTime: REQUESTED_AT + COOLDOWN - 1,
    });
    assert.equal(c.available, false);
    assert.equal(c.remainingMs, 1);
    assert.equal(c.remainingSec, 1);
  });

  it('handles a zero cooldown', () => {
    const c = unstakeCountdown({
      unstakeRequestedAt: REQUESTED_AT,
      cooldown: 0,
      ledgerTime: REQUESTED_AT,
    });
    assert.equal(c.available, true);
    assert.equal(c.remainingMs, 0);
  });
});

describe('fmtCountdown', () => {
  it('formats zero', () => assert.equal(fmtCountdown(0), '0s'));
  it('formats negative as zero', () => assert.equal(fmtCountdown(-5), '0s'));
  it('formats seconds only', () => assert.equal(fmtCountdown(45), '45s'));
  it('formats minutes and seconds', () => assert.equal(fmtCountdown(125), '2m 5s'));
  it('formats hours, minutes and seconds', () => assert.equal(fmtCountdown(3_725), '1h 2m 5s'));
  it('formats days and hours', () =>
    assert.equal(fmtCountdown(7 * 86400), '7d'));
  it('formats a full mixed duration', () =>
    assert.equal(fmtCountdown(86400 + 3600 + 60 + 1), '1d 1h 1m 1s'));
  it('returns 0s for NaN', () => assert.equal(fmtCountdown(NaN), '0s'));
});

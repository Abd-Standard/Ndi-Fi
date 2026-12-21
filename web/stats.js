/**
 * stats.js — Protocol stats page data layer (issue #149)
 *
 * Fetches TVL, total borrows, total staked, and APR from on-chain contract
 * state (via a lightweight REST proxy or direct RPC call) and renders them
 * into the stats page.
 *
 * Graceful degradation:
 *   - Shows skeleton loaders while fetching
 *   - Shows an error/retry UI when the source is unavailable
 *   - Auto-refreshes every 60 s
 *
 * No framework or build step required.
 */

// ── Configuration ─────────────────────────────────────────────────────────────

/** Injected by the deployment build; falls back to window globals or defaults. */
const ENV = {
  appEnv:      window?.__NDI_ENV__?.appEnv    ?? 'development',
  apiBase:     window?.__NDI_ENV__?.apiBase   ?? '',      // REST proxy base URL
  network:     document.querySelector('meta[name="ndi:network"]')?.content ?? 'testnet',
};

/** Refresh interval in milliseconds. */
const REFRESH_MS = 60_000;

/** Lending metrics refresh interval in milliseconds. */
const LENDING_REFRESH_MS = 30_000;

/** Utilisation threshold (percent) above which a withdrawal warning is shown. */
const UTILISATION_WARN_PCT = 90;

/** Unstake cooldown countdown tick interval in milliseconds. */
const COUNTDOWN_TICK_MS = 1_000;

// ── DOM references ────────────────────────────────────────────────────────────

const $ = (id) => document.getElementById(id);

const els = {
  tvl:          $('metric-tvl'),
  borrows:      $('metric-borrows'),
  staked:       $('metric-staked'),
  apr:          $('metric-apr'),
  barUtil:      $('bar-utilisation'),
  barCollateral: $('bar-collateral'),
  errorBlock:   $('stats-error'),
  retryBtn:     $('btn-retry'),
  shareBtn:     $('btn-share'),
  shareConfirm: $('share-confirm'),
  updatedTime:  $('stats-updated'),
  networkBadge: $('network-badge'),
  // Lending metrics (issue #392)
  lendingUtil:       $('lending-utilisation'),
  lendingLiquidity:  $('lending-available-liquidity'),
  lendingCap:        $('lending-deposit-cap'),
  lendingWarn:       $('lending-utilisation-warning'),
  lendingError:      $('lending-error'),
  lendingRetryBtn:   $('btn-lending-retry'),
  lendingSection:    $('lending-metrics'),
  // Unstake cooldown (issue #393)
  unstakeCountdown:  $('unstake-countdown'),
  unstakeBtn:        $('btn-unstake'),
};

// ── Helpers ───────────────────────────────────────────────────────────────────

/**
 * Format a USD number for display.
 * @param {number} value
 * @returns {string}
 */
function fmtUsd(value) {
  if (!Number.isFinite(value)) return '—';
  if (value >= 1e9) return `$${(value / 1e9).toFixed(2)}B`;
  if (value >= 1e6) return `$${(value / 1e6).toFixed(2)}M`;
  if (value >= 1e3) return `$${(value / 1e3).toFixed(1)}K`;
  return `$${value.toFixed(2)}`;
}

/**
 * Format a token amount.
 * @param {number} value
 * @param {string} [symbol]
 * @returns {string}
 */
function fmtToken(value, symbol = '') {
  if (!Number.isFinite(value)) return '—';
  const display = value >= 1e6
    ? `${(value / 1e6).toFixed(2)}M`
    : value >= 1e3
    ? `${(value / 1e3).toFixed(1)}K`
    : value.toLocaleString();
  return symbol ? `${display} ${symbol}` : display;
}

/**
 * Format a percentage.
 * @param {number} pct  0–100
 * @returns {string}
 */
function fmtPct(pct) {
  if (!Number.isFinite(pct)) return '—';
  return `${pct.toFixed(2)}%`;
}

/** Set a stat card's value and clear the skeleton. */
function setMetric(el, text) {
  if (!el) return;
  el.textContent = text;
  el.closest('[aria-busy]')?.setAttribute('aria-busy', 'false');
}

/** Animate a bar chart to the given 0–100 percentage. */
function setBar(barEl, pct) {
  if (!barEl) return;
  const clamped = Math.max(0, Math.min(100, pct));
  barEl.style.width = `${clamped}%`;
  barEl.querySelector('.chart-bar__label').textContent = fmtPct(clamped);
}

/** Show or hide the error block. */
function setError(visible) {
  if (!els.errorBlock) return;
  els.errorBlock.hidden = !visible;
}

/** Update the "last updated" timestamp. */
function setUpdatedTime() {
  if (!els.updatedTime) return;
  const now = new Date();
  els.updatedTime.dateTime = now.toISOString();
  els.updatedTime.textContent = ` · Updated ${now.toLocaleTimeString()}`;
}

// ── Data fetching ─────────────────────────────────────────────────────────────

/**
 * Fetch protocol stats.
 *
 * In production this hits the REST proxy at `ENV.apiBase/api/stats`.
 * When no apiBase is configured (local / preview without a backend) it
 * returns simulated testnet-plausible values so the page renders correctly.
 *
 * @returns {Promise<{tvlUsd: number, borrowsUsd: number, stakedNdi: number,
 *   aprPct: number, utilisationPct: number, collateralFactorPct: number}>}
 */
async function fetchStats() {
  if (ENV.apiBase) {
    const res = await fetch(`${ENV.apiBase}/api/stats`, {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return res.json();
  }

  // Fallback: simulate testnet values when no API is configured.
  // Replace with real on-chain reads when the backend is available.
  await new Promise((r) => setTimeout(r, 400)); // realistic latency sim
  return {
    tvlUsd:              1_240_000,
    borrowsUsd:            620_000,
    stakedNdi:          8_500_000,
    aprPct:                   4.75,
    utilisationPct:          50,
    collateralFactorPct:     75,
  };
}

// ── Render ────────────────────────────────────────────────────────────────────

async function refresh() {
  setError(false);
  try {
    const data = await fetchStats();

    setMetric(els.tvl,     fmtUsd(data.tvlUsd));
    setMetric(els.borrows, fmtUsd(data.borrowsUsd));
    setMetric(els.staked,  fmtToken(data.stakedNdi, 'NDI'));
    setMetric(els.apr,     fmtPct(data.aprPct));

    setBar(els.barUtil,      data.utilisationPct);
    setBar(els.barCollateral, data.collateralFactorPct);

    setUpdatedTime();
  } catch (err) {
    console.warn('[ndi-stats] fetch failed:', err.message);
    setError(true);
  }
}

// ── Lending metrics (issue #392) ──────────────────────────────────────────────

/**
 * Pure: decide whether utilisation should trigger the withdrawal warning.
 * @param {number} utilisationPct  0–100
 * @returns {boolean}
 */
export function isUtilisationHigh(utilisationPct) {
  return Number.isFinite(utilisationPct) && utilisationPct > UTILISATION_WARN_PCT;
}

/**
 * Pure: normalise raw lending contract values into display-ready numbers.
 * Accepts either percentages (0–100) or fractions (0–1) for utilisation.
 * @param {{utilisation?: number, availableLiquidity?: number, depositCap?: number}} raw
 * @returns {{utilisationPct: number, availableLiquidity: number, depositCap: number}}
 */
export function normaliseLendingMetrics(raw = {}) {
  let util = Number(raw.utilisation);
  if (Number.isFinite(util) && util >= 0 && util <= 1) util *= 100;
  return {
    utilisationPct: Number.isFinite(util) ? util : NaN,
    availableLiquidity: Number(raw.availableLiquidity),
    depositCap: Number(raw.depositCap),
  };
}

/** Set the lending section's loading state. */
function setLendingLoading(loading) {
  if (!els.lendingSection) return;
  els.lendingSection.setAttribute('aria-busy', loading ? 'true' : 'false');
  for (const el of [els.lendingUtil, els.lendingLiquidity, els.lendingCap]) {
    if (!el) continue;
    if (loading) el.textContent = '…';
  }
}

/** Show or hide the lending error block. */
function setLendingError(visible) {
  if (!els.lendingError) return;
  els.lendingError.hidden = !visible;
}

/**
 * Fetch lending vault metrics: utilization(), available_liquidity(), deposit cap.
 * @returns {Promise<{utilisationPct: number, availableLiquidity: number, depositCap: number}>}
 */
async function fetchLendingMetrics() {
  if (ENV.apiBase) {
    const res = await fetch(`${ENV.apiBase}/api/lending/metrics`, {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return normaliseLendingMetrics(await res.json());
  }

  // Fallback: simulated values when no API is configured.
  await new Promise((r) => setTimeout(r, 300));
  return normaliseLendingMetrics({
    utilisation: 0.72,
    availableLiquidity: 340_000,
    depositCap: 1_000_000,
  });
}

/** Render lending metrics and the utilisation warning. */
function renderLendingMetrics(metrics) {
  setMetric(els.lendingUtil, fmtPct(metrics.utilisationPct));
  setMetric(els.lendingLiquidity, fmtToken(metrics.availableLiquidity, 'NDI'));
  setMetric(els.lendingCap, fmtToken(metrics.depositCap, 'NDI'));

  const high = isUtilisationHigh(metrics.utilisationPct);
  if (els.lendingWarn) {
    els.lendingWarn.hidden = !high;
    els.lendingWarn.textContent = high
      ? `High utilisation (${fmtPct(metrics.utilisationPct)}) — withdrawals may be limited.`
      : '';
  }
}

async function refreshLending() {
  setLendingError(false);
  setLendingLoading(true);
  try {
    const metrics = await fetchLendingMetrics();
    renderLendingMetrics(metrics);
  } catch (err) {
    console.warn('[ndi-stats] lending fetch failed:', err.message);
    setLendingError(true);
  } finally {
    setLendingLoading(false);
  }
}

// ── Unstake cooldown countdown (issue #393) ───────────────────────────────────

/**
 * Pure: compute remaining unstake cooldown in milliseconds.
 *
 * Uses ledger time (not the local clock) so client clock skew cannot make the
 * countdown appear ready early or late.
 *
 * @param {object} params
 * @param {number} params.unstakeRequestedAt  stake.unstake_requested_at (ledger seconds)
 * @param {number} params.cooldown            config.cooldown (seconds)
 * @param {number} params.ledgerTime          current ledger time (seconds)
 * @returns {{remainingMs: number, ready: boolean}}
 */
export function computeUnstakeCountdown({ unstakeRequestedAt, cooldown, ledgerTime }) {
  const requested = Number(unstakeRequestedAt);
  const cd = Number(cooldown);
  const now = Number(ledgerTime);
  if (!Number.isFinite(requested) || !Number.isFinite(cd) || !Number.isFinite(now)) {
    return { remainingMs: 0, ready: true };
  }
  const readyAt = requested + cd;
  const remainingSec = Math.max(0, readyAt - now);
  return { remainingMs: remainingSec * 1000, ready: remainingSec <= 0 };
}

/**
 * Pure: format a millisecond duration as a countdown string (e.g. "1h 02m 05s").
 * @param {number} ms
 * @returns {string}
 */
export function formatCountdown(ms) {
  if (!Number.isFinite(ms) || ms <= 0) return '0s';
  const totalSec = Math.ceil(ms / 1000);
  const h = Math.floor(totalSec / 3600);
  const m = Math.floor((totalSec % 3600) / 60);
  const s = totalSec % 60;
  const parts = [];
  if (h > 0) parts.push(`${h}h`);
  if (h > 0 || m > 0) parts.push(`${String(m).padStart(2, '0')}m`);
  parts.push(`${String(s).padStart(2, '0')}s`);
  return parts.join(' ');
}

/**
 * Fetch current ledger time (seconds) from the chain/RPC.
 * Falls back to local time only if no source is available.
 * @returns {Promise<number>}
 */
async function fetchLedgerTime() {
  if (ENV.apiBase) {
    const res = await fetch(`${ENV.apiBase}/api/ledger/time`, {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(5_000),
    });
    if (res.ok) {
      const data = await res.json();
      const t = Number(data?.ledgerTime ?? data?.time);
      if (Number.isFinite(t)) return t;
    }
  }
  return Math.floor(Date.now() / 1000);
}

/**
 * Start the unstake cooldown countdown.
 * @param {{unstakeRequestedAt: number, cooldown: number}} stakeConfig
 * @returns {() => void} stop function
 */
export function startUnstakeCountdown({ unstakeRequestedAt, cooldown }) {
  let timer = null;
  let stopped = false;

  const render = async () => {
    if (stopped) return;
    const ledgerTime = await fetchLedgerTime();
    const { remainingMs, ready } = computeUnstakeCountdown({
      unstakeRequestedAt,
      cooldown,
      ledgerTime,
    });

    if (els.unstakeCountdown) {
      els.unstakeCountdown.textContent = ready
        ? 'Unstake available'
        : `Unstake available in ${formatCountdown(remainingMs)}`;
    }
    if (els.unstakeBtn) {
      els.unstakeBtn.disabled = !ready;
      els.unstakeBtn.setAttribute('aria-disabled', ready ? 'false' : 'true');
    }
    if (ready && timer) {
      clearInterval(timer);
      timer = null;
    }
  };

  render();
  timer = setInterval(render, COUNTDOWN_TICK_MS);

  return () => {
    stopped = true;
    if (timer) clearInterval(timer);
  };
}

// ── Share / copy link ─────────────────────────────────────────────────────────

function initShareButton() {
  els.shareBtn?.addEventListener('click', async () => {
    const url = location.href;
    try {
      if (navigator.share) {
        await navigator.share({ title: 'Ndi-Fi Protocol Stats', url });
      } else {
        await navigator.clipboard.writeText(url);
        if (els.shareConfirm) {
          els.shareConfirm.hidden = false;
          setTimeout(() => { els.shareConfirm.hidden = true; }, 2500);
        }
      }
    } catch (_) {
      // User cancelled share or clipboard denied — silent failure is fine
    }
  });
}

// ── Network badge ─────────────────────────────────────────────────────────────

function initNetworkBadge() {
  if (!els.networkBadge) return;
  els.networkBadge.textContent = `● ${ENV.network}`;
  els.networkBadge.dataset.status = ENV.network === 'mainnet' ? 'mainnet' : 'testnet';
}

// ── Bootstrap ─────────────────────────────────────────────────────────────────

initNetworkBadge();
initShareButton();
els.retryBtn?.addEventListener('click', refresh);

// Initial load
refresh();
refreshLending();

// Auto-refresh
setInterval(refresh, REFRESH_MS);
setInterval(refreshLending, LENDING_REFRESH_MS);

els.lendingRetryBtn?.addEventListener('click', refreshLending);

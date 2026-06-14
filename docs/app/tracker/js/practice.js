// practice.js - Individual Player Mode: Capture Mode A (live tap-logging)
//
// Offline-first, low-friction practice capture. Every tap writes a shot to
// IndexedDB instantly (no per-shot save button). Sessions sync to Supabase on
// finish — queued and replayed automatically when back online (see
// supabase.js executeQueuedOp: 'upsert_practice_session' / 'upsert_shots').
//
// Loaded after db.js and supabase.js so their globals are available.

// ===== STATE =====

let currentPracticeSession = null;   // the in-progress session (or null)
let practiceShots = [];              // in-memory shots for the live session
let practiceContext = {             // what the next tap will be logged as
  shot_type: 'draw',
  hand: 'forehand',
  length: 'medium'
};

const PRACTICE_CONTEXT_KEY = 'bowlstrack_practice_context';

const SHOT_TYPE_LABELS = {
  draw: 'Draw',
  weighted: 'Weighted',
  drive: 'Drive',
  yard_on: 'Yard On',
  ditch_weight: 'Ditch Weight'
};
const OUTCOME_WEIGHT = { good: 1, ok: 0.5, poor: 0 };

// ===== UTIL =====

function practiceUuid() {
  if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
  // Fallback RFC4122-ish (older browsers)
  return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, c => {
    const r = (Math.random() * 16) | 0;
    const v = c === 'x' ? r : (r & 0x3) | 0x8;
    return v.toString(16);
  });
}

function todayISODate() {
  return new Date().toISOString().slice(0, 10);
}

function loadPracticeContext() {
  try {
    const saved = JSON.parse(localStorage.getItem(PRACTICE_CONTEXT_KEY) || 'null');
    if (saved && saved.shot_type && saved.hand && saved.length) practiceContext = saved;
  } catch { /* keep defaults */ }
}

function savePracticeContext() {
  localStorage.setItem(PRACTICE_CONTEXT_KEY, JSON.stringify(practiceContext));
}

// ===== SCREEN INIT =====

async function initPracticeScreen() {
  loadPracticeContext();

  // Resume an unfinished session if one is sitting in IndexedDB.
  if (!currentPracticeSession) {
    try {
      const resumed = await getUnfinishedPracticeSession();
      if (resumed) {
        practiceShots = (resumed._shots || []).sort((a, b) => (a.created_at || '').localeCompare(b.created_at || ''));
        delete resumed._shots;
        currentPracticeSession = resumed;
        console.log('[Practice] Resumed unfinished session', resumed.id, 'with', practiceShots.length, 'shots');
      }
    } catch (err) {
      console.warn('[Practice] Resume check failed:', err.message);
    }
  }

  renderPracticeContext();
  renderPracticeTally();
}

function renderPracticeContext() {
  setActiveChips('practiceShotTypeGroup', practiceContext.shot_type);
  setActiveChips('practiceHandGroup', practiceContext.hand);
  setActiveChips('practiceLengthGroup', practiceContext.length);
}

function setActiveChips(groupId, value) {
  const group = document.getElementById(groupId);
  if (!group) return;
  group.querySelectorAll('[data-value]').forEach(btn => {
    btn.classList.toggle('active', btn.dataset.value === value);
  });
}

// ===== CONTEXT SELECTION (one tap to switch) =====

function setPracticeShotType(value) {
  practiceContext.shot_type = value;
  savePracticeContext();
  setActiveChips('practiceShotTypeGroup', value);
}

function setPracticeHand(value) {
  practiceContext.hand = value;
  savePracticeContext();
  setActiveChips('practiceHandGroup', value);
}

function setPracticeLength(value) {
  practiceContext.length = value;
  savePracticeContext();
  setActiveChips('practiceLengthGroup', value);
}

// ===== LOGGING A SHOT (the hot path — keep it instant) =====

async function logPracticeShot(outcome) {
  if (!currentPracticeSession) {
    currentPracticeSession = {
      id: practiceUuid(),
      user_id: (typeof currentUser !== 'undefined' && currentUser) ? currentUser.id : null,
      session_date: todayISODate(),
      green_type: null,
      conditions: null,
      duration_minutes: null,
      notes: null,
      created_at: new Date().toISOString(),
      finished: false,
      started_ms: Date.now()
    };
    await savePracticeSession(currentPracticeSession);
  }

  const shot = {
    id: practiceUuid(),
    session_id: currentPracticeSession.id,
    shot_type: practiceContext.shot_type,
    hand: practiceContext.hand,
    length: practiceContext.length,
    outcome,
    created_at: new Date().toISOString()
  };

  practiceShots.push(shot);
  await savePracticeShot(shot);

  flashLogConfirmation(outcome);
  renderPracticeTally();
}

async function undoLastPracticeShot() {
  if (practiceShots.length === 0) return;
  const last = practiceShots.pop();
  try { await deletePracticeShot(last.id); } catch (err) { console.warn('[Practice] Undo delete failed:', err.message); }
  renderPracticeTally();
}

// ===== TALLY / LIVE FEEDBACK =====

function practiceTotals(shots) {
  const t = { total: shots.length, good: 0, ok: 0, poor: 0, weight: 0 };
  for (const s of shots) {
    t[s.outcome] = (t[s.outcome] || 0) + 1;
    t.weight += OUTCOME_WEIGHT[s.outcome] ?? 0;
  }
  t.rate = t.total ? Math.round((t.weight / t.total) * 100) : 0;
  return t;
}

function renderPracticeTally() {
  const t = practiceTotals(practiceShots);

  const setText = (id, val) => { const el = document.getElementById(id); if (el) el.textContent = val; };
  setText('practiceTallyTotal', t.total);
  setText('practiceTallyGood', t.good);
  setText('practiceTallyOk', t.ok);
  setText('practiceTallyPoor', t.poor);
  setText('practiceTallyRate', t.total ? t.rate + '%' : '—');

  // Recent shots strip (latest first, capped)
  const strip = document.getElementById('practiceRecentStrip');
  if (strip) {
    const recent = practiceShots.slice(-12).reverse();
    strip.innerHTML = recent.length
      ? recent.map(s => `<span class="practice-pip practice-pip-${s.outcome}" title="${SHOT_TYPE_LABELS[s.shot_type] || s.shot_type} · ${s.hand} · ${s.length}"></span>`).join('')
      : '<span class="practice-recent-empty">Your shots will appear here</span>';
  }

  // Finish button only matters once we have shots
  const finishBtn = document.getElementById('practiceFinishBtn');
  if (finishBtn) finishBtn.style.display = t.total > 0 ? 'block' : 'none';
  const undoBtn = document.getElementById('practiceUndoBtn');
  if (undoBtn) undoBtn.disabled = t.total === 0;
}

function flashLogConfirmation(outcome) {
  const btn = document.getElementById('practiceBtn-' + outcome);
  if (!btn) return;
  btn.classList.remove('practice-pulse');
  // Force reflow so the animation restarts on rapid taps
  void btn.offsetWidth;
  btn.classList.add('practice-pulse');
}

// ===== FINISH & SYNC =====

async function finishPracticeSession() {
  if (!currentPracticeSession || practiceShots.length === 0) {
    resetPracticeSession();
    navigateTo('home');
    return;
  }

  const session = currentPracticeSession;
  const shots = practiceShots.slice();

  if (session.started_ms) {
    session.duration_minutes = Math.max(1, Math.round((Date.now() - session.started_ms) / 60000));
  }
  session.finished = true;
  await savePracticeSession(session);

  // Sync to the cloud (queued automatically if offline / signed out).
  try { await syncPracticeSessionToSupabase(session); } catch (err) { console.warn('[Practice] Session sync error:', err.message); }
  try { await syncPracticeShotsToSupabase(shots); } catch (err) { console.warn('[Practice] Shots sync error:', err.message); }

  renderPracticeSummary(session, shots);
  navigateToPracticeSummary();
  resetPracticeSession();
}

function resetPracticeSession() {
  currentPracticeSession = null;
  practiceShots = [];
}

function confirmDiscardPracticeSession() {
  if (practiceShots.length === 0) { navigateTo('home'); return; }
  if (!confirm('Discard this practice session and its ' + practiceShots.length + ' shots?')) return;
  const id = currentPracticeSession?.id;
  if (id) deletePracticeSession(id).catch(() => {});
  resetPracticeSession();
  renderPracticeTally();
  navigateTo('home');
}

// ===== SUPABASE SYNC HELPERS =====

function mapPracticeSessionToSupabase(session) {
  return {
    id: session.id,
    user_id: session.user_id,
    session_date: session.session_date,
    green_type: session.green_type ?? null,
    conditions: session.conditions ?? null,
    duration_minutes: session.duration_minutes ?? null,
    notes: session.notes ?? null,
    created_at: session.created_at
  };
}

function mapPracticeShotToSupabase(shot) {
  return {
    id: shot.id,
    session_id: shot.session_id,
    shot_type: shot.shot_type,
    hand: shot.hand,
    length: shot.length,
    outcome: shot.outcome,
    created_at: shot.created_at
  };
}

// Make sure the user's profile row exists before inserting a session (FK).
async function ensurePracticeProfile() {
  if (typeof isAuthenticated !== 'function' || !isAuthenticated()) return;
  try {
    await db.from('profiles').upsert(
      { id: currentUser.id, display_name: currentUser.email ? currentUser.email.split('@')[0] : null },
      { onConflict: 'id', ignoreDuplicates: true }
    );
  } catch (err) {
    console.warn('[Practice] ensureProfile failed:', err.message);
  }
}

async function syncPracticeSessionToSupabase(session) {
  if (typeof isAuthenticated !== 'function' || !isAuthenticated()) return; // offline-only user
  if (!session.user_id) session.user_id = currentUser.id;
  const payload = mapPracticeSessionToSupabase(session);

  if (navigator.onLine) {
    await ensurePracticeProfile();
    try {
      const { error } = await db.from('practice_sessions').upsert(payload, { onConflict: 'id' });
      if (error) throw error;
    } catch (err) {
      console.warn('[Practice] Session sync queued:', err.message);
      enqueue({ type: 'upsert_practice_session', data: payload });
    }
  } else {
    enqueue({ type: 'upsert_practice_session', data: payload });
  }
}

async function syncPracticeShotsToSupabase(shots) {
  if (typeof isAuthenticated !== 'function' || !isAuthenticated()) return;
  if (!shots || shots.length === 0) return;
  const payload = shots.map(mapPracticeShotToSupabase);

  if (navigator.onLine) {
    try {
      const { error } = await db.from('shots').upsert(payload, { onConflict: 'id' });
      if (error) throw error;
    } catch (err) {
      console.warn('[Practice] Shots sync queued:', err.message);
      enqueue({ type: 'upsert_shots', data: payload });
    }
  } else {
    enqueue({ type: 'upsert_shots', data: payload });
  }
}

// ===== SESSION SUMMARY (basic per-session stats) =====

function navigateToPracticeSummary() {
  // Summary content is rendered before this call; just route to the screen.
  if (typeof navigateTo === 'function') navigateTo('practiceSummary');
}

function renderPracticeSummary(session, shots) {
  const el = document.getElementById('practiceSummaryContent');
  if (!el) return;

  const t = practiceTotals(shots);

  // Break down by (shot_type, hand, length) combo.
  const combos = {};
  for (const s of shots) {
    const key = `${s.shot_type}|${s.hand}|${s.length}`;
    if (!combos[key]) combos[key] = { shot_type: s.shot_type, hand: s.hand, length: s.length, shots: [] };
    combos[key].shots.push(s);
  }
  const comboRows = Object.values(combos)
    .map(c => ({ ...c, ...practiceTotals(c.shots) }))
    .sort((a, b) => b.total - a.total);

  const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);

  el.innerHTML = `
    <div class="practice-summary-hero">
      <div class="practice-summary-rate">${t.rate}%</div>
      <div class="practice-summary-rate-label">session success rate</div>
      <div class="practice-summary-meta">
        ${t.total} shots${session.duration_minutes ? ' · ' + session.duration_minutes + ' min' : ''} · ${session.session_date}
      </div>
    </div>

    <div class="practice-summary-bands">
      <div class="practice-band practice-band-good"><span>${t.good}</span>Good</div>
      <div class="practice-band practice-band-ok"><span>${t.ok}</span>OK</div>
      <div class="practice-band practice-band-poor"><span>${t.poor}</span>Poor</div>
    </div>

    <h3 class="practice-summary-subhead">By shot</h3>
    <div class="practice-combo-list">
      ${comboRows.map(c => `
        <div class="practice-combo-row">
          <div class="practice-combo-name">${SHOT_TYPE_LABELS[c.shot_type] || cap(c.shot_type)} · ${cap(c.hand)} · ${cap(c.length)}</div>
          <div class="practice-combo-bar"><div class="practice-combo-bar-fill" style="width:${c.rate}%"></div></div>
          <div class="practice-combo-stat">${c.rate}% <span>(${c.total})</span></div>
        </div>
      `).join('')}
    </div>

    ${(typeof isAuthenticated === 'function' && isAuthenticated())
      ? '<p class="practice-summary-note">Saved to your account. Diagnosis &amp; drills unlock once you have a few sessions logged.</p>'
      : '<p class="practice-summary-note">Saved on this device. Sign in to sync and unlock weakness diagnosis.</p>'}
  `;
}

function startNewPracticeSession() {
  resetPracticeSession();
  navigateTo('practice');
}

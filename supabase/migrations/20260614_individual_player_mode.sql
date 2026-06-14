-- ============================================================================
-- BOWLSTRACK — INDIVIDUAL PLAYER MODE (Phase 1: schema + RLS)
-- Project: ckgppsxswmpzrngzpacv (afon-analytics)
-- ============================================================================
-- Additive migration for the personal-improvement feature set. Does NOT touch
-- the existing club/org model (organisations, users, players, games, ends,
-- deliveries, drill_sessions, player_sharing_preferences).
--
-- Ownership model here is PER-USER (user_id = auth.uid()), which deliberately
-- differs from the org-scoped pattern used by the club tables — an individual
-- player's practice data belongs to them, not to an organisation.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. profiles — extends auth.users for the individual player
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.profiles (
  id                UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name      TEXT,
  dominant_hand     TEXT CHECK (dominant_hand IN ('right', 'left')),
  skill_level       TEXT CHECK (skill_level IN ('beginner', 'intermediate', 'advanced')),
  home_green_type   TEXT CHECK (home_green_type IN ('flat', 'crown', 'indoor')),
  subscription_tier TEXT NOT NULL DEFAULT 'free' CHECK (subscription_tier IN ('free', 'premium')),
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 2. practice_sessions
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.practice_sessions (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id          UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  session_date     DATE NOT NULL DEFAULT current_date,
  green_type       TEXT,
  conditions       TEXT,
  duration_minutes INT,
  notes            TEXT,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 3. shots — the diagnostic core
-- ----------------------------------------------------------------------------
-- outcome is kept as a simple 3-band value for fast capture. It is stored as
-- text (not a numeric scale) so it can migrate to a finer scale or a distance
-- measure later without breaking existing rows.
CREATE TABLE IF NOT EXISTS public.shots (
  id         UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  session_id UUID NOT NULL REFERENCES public.practice_sessions(id) ON DELETE CASCADE,
  shot_type  TEXT NOT NULL CHECK (shot_type IN ('draw', 'weighted', 'drive', 'yard_on', 'ditch_weight')),
  hand       TEXT NOT NULL CHECK (hand IN ('forehand', 'backhand')),
  length     TEXT NOT NULL CHECK (length IN ('short', 'medium', 'long')),
  outcome    TEXT NOT NULL CHECK (outcome IN ('good', 'ok', 'poor')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 4. drills — authored reference content (read-only to users; seeded in Phase 2)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.drills (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title             TEXT NOT NULL,
  description       TEXT NOT NULL,
  targets_shot_type TEXT NOT NULL CHECK (targets_shot_type IN ('draw', 'weighted', 'drive', 'yard_on', 'ditch_weight')),
  targets_hand      TEXT CHECK (targets_hand IN ('forehand', 'backhand')),       -- NULL = suits any hand
  targets_length    TEXT CHECK (targets_length IN ('short', 'medium', 'long')),  -- NULL = suits any length
  recommended_ends  INT NOT NULL,
  difficulty        TEXT NOT NULL CHECK (difficulty IN ('beginner', 'intermediate', 'advanced'))
);

-- ----------------------------------------------------------------------------
-- 5. drill_assignments
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.drill_assignments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  drill_id     UUID NOT NULL REFERENCES public.drills(id) ON DELETE CASCADE,
  assigned_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  reason       TEXT NOT NULL,
  status       TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed', 'skipped')),
  completed_at TIMESTAMPTZ
);

-- ----------------------------------------------------------------------------
-- 6. Indexes (aligned to the diagnosis query: per-user, rolling-window by date)
-- ----------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_practice_sessions_user_date ON public.practice_sessions (user_id, session_date DESC);
CREATE INDEX IF NOT EXISTS idx_shots_session              ON public.shots (session_id);
CREATE INDEX IF NOT EXISTS idx_shots_combo                ON public.shots (shot_type, hand, length);
CREATE INDEX IF NOT EXISTS idx_drill_assignments_user     ON public.drill_assignments (user_id, status);
CREATE INDEX IF NOT EXISTS idx_drills_targets             ON public.drills (targets_shot_type, targets_length, targets_hand);

-- ----------------------------------------------------------------------------
-- 7. Auto-create a profile row when a new auth user signs up
-- ----------------------------------------------------------------------------
-- Idempotent: leaves dominant_hand / skill_level NULL for the onboarding step
-- to fill in. Does not interfere with the club onboarding RPC (which writes to
-- public.users, a different table).
CREATE OR REPLACE FUNCTION public.handle_new_user_profile()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
AS $$
BEGIN
  INSERT INTO public.profiles (id, display_name)
  VALUES (NEW.id, COALESCE(NEW.raw_user_meta_data->>'display_name', split_part(NEW.email, '@', 1)))
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created_profile ON auth.users;
CREATE TRIGGER on_auth_user_created_profile
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user_profile();

-- ----------------------------------------------------------------------------
-- 8. Row Level Security
-- ----------------------------------------------------------------------------
ALTER TABLE public.profiles          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.practice_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shots             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.drills            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.drill_assignments ENABLE ROW LEVEL SECURITY;

-- profiles: a user owns exactly their own row (id = auth.uid())
CREATE POLICY "own profile - select" ON public.profiles
  FOR SELECT USING (id = auth.uid());
CREATE POLICY "own profile - insert" ON public.profiles
  FOR INSERT WITH CHECK (id = auth.uid());
CREATE POLICY "own profile - update" ON public.profiles
  FOR UPDATE USING (id = auth.uid()) WITH CHECK (id = auth.uid());

-- practice_sessions: owned directly via user_id
CREATE POLICY "own sessions" ON public.practice_sessions
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- shots: ownership enforced through the parent session
CREATE POLICY "own shots" ON public.shots
  FOR ALL
  USING (EXISTS (
    SELECT 1 FROM public.practice_sessions ps
    WHERE ps.id = shots.session_id AND ps.user_id = auth.uid()
  ))
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.practice_sessions ps
    WHERE ps.id = shots.session_id AND ps.user_id = auth.uid()
  ));

-- drill_assignments: owned directly via user_id
CREATE POLICY "own assignments" ON public.drill_assignments
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- drills: read-only reference data — readable by any authenticated user,
-- writable by none through the client (no INSERT/UPDATE/DELETE policies).
CREATE POLICY "drills readable by authenticated" ON public.drills
  FOR SELECT TO authenticated USING (true);

-- =============================================================
-- Risk Register Amar Bank (semesteran) — Supabase schema
-- Run once in the SQL Editor of the NEW Supabase project.
-- Base risk event data is stored in risk_catalog (not in public JS).
-- risk_state stores overrides, per-field last-change metadata, and lock status.
-- Status: open -> requested -> confirmed -> locked.
-- =============================================================
BEGIN;

CREATE TABLE IF NOT EXISTS public.profiles (
  id           UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name TEXT NOT NULL,
  role         TEXT NOT NULL CHECK (role IN ('skmr','unit')),
  unit_name    TEXT,
  CONSTRAINT profiles_role_unit CHECK (
    (role = 'skmr' AND unit_name IS NULL) OR
    (role = 'unit' AND unit_name IS NOT NULL)
  )
);

-- Immutable baseline, restricted by RLS to SKMR or the assigned unit.
CREATE TABLE IF NOT EXISTS public.risk_catalog (
  unit_name  TEXT NOT NULL,
  risk_key   TEXT NOT NULL,
  sort_order INTEGER NOT NULL,
  data       JSONB NOT NULL,
  PRIMARY KEY (unit_name, risk_key),
  UNIQUE (unit_name, sort_order)
);

-- Only changed values are stored here. The baseline remains in risk_catalog.
CREATE TABLE IF NOT EXISTS public.risk_state (
  unit_name    TEXT NOT NULL,
  risk_key     TEXT NOT NULL,
  vals         JSONB NOT NULL DEFAULT '{}'::jsonb,
  field_meta   JSONB NOT NULL DEFAULT '{}'::jsonb,
  status       TEXT NOT NULL DEFAULT 'open'
               CHECK (status IN ('open','requested','confirmed','locked')),
  requested_at TIMESTAMPTZ,
  requested_by TEXT,
  confirmed_at TIMESTAMPTZ,
  confirmed_by TEXT,
  locked_at    TIMESTAMPTZ,
  locked_by    TEXT,
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_by   TEXT,
  PRIMARY KEY (unit_name, risk_key),
  CONSTRAINT risk_state_catalog_fk
    FOREIGN KEY (unit_name, risk_key)
    REFERENCES public.risk_catalog(unit_name, risk_key)
    ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE OR REPLACE FUNCTION public.rr_role()
RETURNS TEXT LANGUAGE SQL STABLE SET search_path = ''
AS $$ SELECT role FROM public.profiles WHERE id = auth.uid() $$;

CREATE OR REPLACE FUNCTION public.rr_unit()
RETURNS TEXT LANGUAGE SQL STABLE SET search_path = ''
AS $$ SELECT unit_name FROM public.profiles WHERE id = auth.uid() $$;

CREATE OR REPLACE FUNCTION public.rr_name()
RETURNS TEXT LANGUAGE SQL STABLE SET search_path = ''
AS $$ SELECT display_name FROM public.profiles WHERE id = auth.uid() $$;

-- Authorization helpers run as the caller, not as a privileged definer.
REVOKE ALL ON FUNCTION public.rr_role() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.rr_unit() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.rr_name() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rr_role() TO authenticated;
GRANT EXECUTE ON FUNCTION public.rr_unit() TO authenticated;
GRANT EXECUTE ON FUNCTION public.rr_name() TO authenticated;

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.risk_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.risk_state ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS profiles_self ON public.profiles;
CREATE POLICY profiles_self ON public.profiles
  FOR SELECT TO authenticated
  USING (id = auth.uid());

DROP POLICY IF EXISTS rc_select ON public.risk_catalog;
CREATE POLICY rc_select ON public.risk_catalog
  FOR SELECT TO authenticated
  USING (public.rr_role() = 'skmr' OR unit_name = public.rr_unit());

DROP POLICY IF EXISTS rs_select ON public.risk_state;
CREATE POLICY rs_select ON public.risk_state
  FOR SELECT TO authenticated
  USING (public.rr_role() = 'skmr' OR unit_name = public.rr_unit());

-- Only SKMR creates a state row by requesting changes or editing an open event.
DROP POLICY IF EXISTS rs_insert ON public.risk_state;
CREATE POLICY rs_insert ON public.risk_state
  FOR INSERT TO authenticated
  WITH CHECK (public.rr_role() = 'skmr');

DROP POLICY IF EXISTS rs_update ON public.risk_state;
CREATE POLICY rs_update ON public.risk_state
  FOR UPDATE TO authenticated
  USING (
    public.rr_role() = 'skmr' OR
    (public.rr_role() = 'unit' AND unit_name = public.rr_unit())
  )
  WITH CHECK (
    public.rr_role() = 'skmr' OR
    (public.rr_role() = 'unit' AND unit_name = public.rr_unit())
  );

GRANT SELECT ON public.profiles TO authenticated;
GRANT SELECT ON public.risk_catalog TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.risk_state TO authenticated;

-- Database-side authorization and last-change metadata for every changed field.
CREATE OR REPLACE FUNCTION public.rr_guard_risk_state()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_role       TEXT := public.rr_role();
  v_name       TEXT := public.rr_name();
  v_old_vals   JSONB := '{}'::jsonb;
  v_old_meta   JSONB := '{}'::jsonb;
  v_old_status TEXT := 'open';
  v_sk_only    TEXT[] := ARRAY['inhD','inhK','resD','resK','fin'];
  v_immutable  TEXT[] := ARRAY['id','inhS','inhL','resS','resL'];
  v_key        TEXT;
  v_changed    BOOLEAN := false;
BEGIN
  IF v_role IS NULL OR v_name IS NULL THEN
    RAISE EXCEPTION 'Profil aplikasi aktif diperlukan';
  END IF;

  IF v_role = 'unit' AND NEW.unit_name IS DISTINCT FROM public.rr_unit() THEN
    RAISE EXCEPTION 'Unit hanya dapat mengubah risk event miliknya';
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.unit_name IS DISTINCT FROM OLD.unit_name
       OR NEW.risk_key IS DISTINCT FROM OLD.risk_key THEN
      RAISE EXCEPTION 'Identitas risk event tidak boleh diubah';
    END IF;

    v_old_vals := OLD.vals;
    v_old_meta := OLD.field_meta;
    v_old_status := OLD.status;

    -- Prevent clients from spoofing system-generated audit/workflow fields.
    NEW.requested_at := OLD.requested_at;
    NEW.requested_by := OLD.requested_by;
    NEW.confirmed_at := OLD.confirmed_at;
    NEW.confirmed_by := OLD.confirmed_by;
    NEW.locked_at := OLD.locked_at;
    NEW.locked_by := OLD.locked_by;
  ELSE
    -- Unit users cannot create state rows. SKMR may create 'open' (direct edit)
    -- or 'requested' (opening an edit window) rows.
    IF v_role <> 'skmr' OR NEW.status NOT IN ('open','requested') THEN
      RAISE EXCEPTION 'Hanya SKMR yang dapat membuat status awal risk event';
    END IF;
    NEW.requested_at := NULL;
    NEW.requested_by := NULL;
    NEW.confirmed_at := NULL;
    NEW.confirmed_by := NULL;
    NEW.locked_at := NULL;
    NEW.locked_by := NULL;
  END IF;

  -- A locked event can only be unlocked by SKMR without changing its values.
  IF v_old_status = 'locked'
     AND NOT (
       v_role = 'skmr' AND NEW.status = 'open'
       AND NEW.vals IS NOT DISTINCT FROM v_old_vals
     ) THEN
    RAISE EXCEPTION 'Risk event terkunci. SKMR harus membuka kunci terlebih dahulu';
  END IF;

  -- Unit edit window exists only after SKMR explicitly requests changes.
  IF v_role = 'unit'
     AND v_old_status <> 'requested'
     AND NEW.vals IS DISTINCT FROM v_old_vals THEN
    RAISE EXCEPTION 'Unit hanya dapat mengubah risk event setelah SKMR meminta perubahan';
  END IF;

  -- The database, not the browser, owns field-level audit metadata.
  NEW.field_meta := COALESCE(v_old_meta, '{}'::jsonb);
  FOR v_key IN
    SELECT changed.key
    FROM (
      SELECT jsonb_object_keys(COALESCE(NEW.vals, '{}'::jsonb)) AS key
      UNION
      SELECT jsonb_object_keys(COALESCE(v_old_vals, '{}'::jsonb)) AS key
    ) AS changed
    WHERE (COALESCE(NEW.vals, '{}'::jsonb) -> changed.key)
          IS DISTINCT FROM
          (COALESCE(v_old_vals, '{}'::jsonb) -> changed.key)
  LOOP
    IF v_key = ANY (v_immutable) THEN
      RAISE EXCEPTION 'Kolom % dihitung otomatis dan tidak dapat diubah langsung', v_key;
    END IF;
    IF v_role = 'unit' AND v_key = ANY (v_sk_only) THEN
      RAISE EXCEPTION 'Kolom % hanya dapat diubah SKMR', v_key;
    END IF;

    NEW.field_meta := jsonb_set(
      NEW.field_meta,
      ARRAY[v_key],
      jsonb_build_object('at', now(), 'by', v_name, 'role', v_role),
      true
    );
    v_changed := true;
  END LOOP;

  -- Valid status transitions.
  IF NEW.status IS DISTINCT FROM v_old_status THEN
    IF v_role = 'skmr'
       AND NEW.status = 'requested'
       AND v_old_status IN ('open','confirmed') THEN
      NEW.requested_at := now();
      NEW.requested_by := v_name;
    ELSIF v_role = 'skmr'
       AND NEW.status = 'locked'
       AND v_old_status = 'confirmed' THEN
      NEW.locked_at := now();
      NEW.locked_by := v_name;
    ELSIF v_role = 'skmr'
       AND NEW.status = 'open'
       AND v_old_status = 'locked' THEN
      NEW.locked_at := NULL;
      NEW.locked_by := NULL;
    ELSIF v_role = 'unit'
       AND NEW.status = 'confirmed'
       AND v_old_status = 'requested' THEN
      NEW.confirmed_at := now();
      NEW.confirmed_by := v_name;
    ELSE
      RAISE EXCEPTION 'Perubahan status % -> % tidak diizinkan untuk peran %',
        v_old_status, NEW.status, v_role;
    END IF;
  ELSIF v_changed AND v_old_status = 'confirmed' AND v_role = 'skmr' THEN
    -- Any SKMR edit after unit confirmation reopens the edit window.
    NEW.status := 'requested';
    NEW.requested_at := now();
    NEW.requested_by := v_name;
  END IF;

  NEW.updated_at := now();
  NEW.updated_by := v_name;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_rr_guard_risk_state ON public.risk_state;
CREATE TRIGGER trg_rr_guard_risk_state
BEFORE INSERT OR UPDATE ON public.risk_state
FOR EACH ROW EXECUTE FUNCTION public.rr_guard_risk_state();

COMMIT;

-- =============================================================
-- After running schema.sql and seed_risk_catalog.sql:
-- 1) Create users in Authentication > Users.
-- 2) Add each user's profile through the SQL Editor, using exact unit names:
--    Tunaiku, Abadi, Amar Bank Bisnis, Cyber Security, Data Analyst,
--    Engineering, IT GRC, IT Infra, IT Ops, Product & Design, IT Project.
-- Example:
-- INSERT INTO public.profiles (id, display_name, role, unit_name)
-- SELECT id, 'SKMR', 'skmr', NULL
-- FROM auth.users WHERE email = 'skmr@example.com';
--
-- INSERT INTO public.profiles (id, display_name, role, unit_name)
-- SELECT id, 'Tim Abadi', 'unit', 'Abadi'
-- FROM auth.users WHERE email = 'abadi@example.com';
-- =============================================================

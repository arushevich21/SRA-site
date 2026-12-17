-- Event presets: named, reusable starting points for the admin New Event form.
--
-- ── Why ──────────────────────────────────────────────────────────────────
--
-- Every season the GT3 Team Series (and Endurance, LIAW, ...) is set up again
-- from a blank form: team sizes, allowed cars, requires_division, shared_car,
-- the division list, the race-night rule, the rounds. Retyping it all is slow,
-- and the part that matters most (the registration rules) is the easiest to
-- get subtly wrong. A preset is that setup, saved once and copied from.
--
-- ── Why jsonb, not one column per field ─────────────────────────────────
--
-- The template is the admin form's own shape (PresetTemplate in
-- apps/cockpit/src/app/admin/events/presets.ts), not a championships row. It
-- is never queried by field, only loaded whole into the form, and it is laid
-- over blankInput() on load, so a field added to the form later simply takes
-- its default for older presets. Mirroring every championships column here
-- would mean a second migration for every form change, for no reader.
--
-- ── What a template never holds ─────────────────────────────────────────
--
-- Anything unique per event: slug, title, registration_key/season, the ACSM
-- championship GUIDs (UNIQUE in championship_accsm_targets), SimGrid id,
-- standings key, round dates. Stripping happens in inputToPreset(); this
-- table just stores what it is given.

BEGIN;

CREATE TABLE public.championship_presets (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),

  -- Shown in the "Start from" picker. Unique so the picker never offers two
  -- indistinguishable entries.
  name        text NOT NULL,
  description text,

  -- PresetTemplate. An object, never an array or scalar: the loader spreads
  -- it over blankInput().
  template    jsonb NOT NULL,

  created_at  timestamp with time zone DEFAULT now() NOT NULL,
  updated_at  timestamp with time zone DEFAULT now() NOT NULL,

  CONSTRAINT championship_presets_name_unique UNIQUE (name),
  CONSTRAINT championship_presets_name_not_blank CHECK (btrim(name) <> ''),
  CONSTRAINT championship_presets_template_is_object
    CHECK (jsonb_typeof(template) = 'object')
);

CREATE TRIGGER championship_presets_updated_at
  BEFORE UPDATE ON public.championship_presets
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- Admin authoring config, read and written only by the admin pages through the
-- service role behind requireAdmin(). Same posture as
-- championship_accsm_targets / championship_division_nights: RLS on, no
-- policies, so anon/authenticated clients can neither read nor write it.
ALTER TABLE public.championship_presets ENABLE ROW LEVEL SECURITY;

COMMENT ON TABLE public.championship_presets IS
  'Named starting points for the admin New Event form. template is the '
  'form''s PresetTemplate shape (jsonb), stripped of anything unique per '
  'event. Admin-only: RLS on, no policies.';

COMMIT;

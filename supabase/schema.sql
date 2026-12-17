--
-- PostgreSQL database dump
--

\restrict VE4gEfiqRVfT7KttNpJLwIRLwBGQLRVL7wfgsz8TPX8v0kIJzinZmXgadW8vJ7g

-- Dumped from database version 17.6
-- Dumped by pg_dump version 17.10

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: driver_tier; Type: TYPE; Schema: public; Owner: -
--

CREATE TYPE public.driver_tier AS ENUM (
    'gold',
    'silver'
);


--
-- Name: acc_driver_category(public.driver_tier); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_driver_category(p_tier public.driver_tier) RETURNS integer
    LANGUAGE sql IMMUTABLE
    AS $$
  SELECT CASE p_tier WHEN 'gold' THEN 2 ELSE 1 END;
$$;


--
-- Name: FUNCTION acc_driver_category(p_tier public.driver_tier); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.acc_driver_category(p_tier public.driver_tier) IS 'SRA driver tier -> ACC entrylist driverCategory. gold=2 (Gold, white plate), silver=1 (Silver, grey badge), NULL=1. Single source of the mapping: register_entry() and the S19 backfill both call it.';


--
-- Name: acc_hotlap_seasons(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_hotlap_seasons() RETURNS SETOF text
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select distinct season
  from public.acc_hotlap_leaderboard
  where board_scope = 'seasonal' and season <> ''
$$;


--
-- Name: acc_hotstint_seasons(boolean); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_hotstint_seasons(p_qualifying boolean) RETURNS SETOF text
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select distinct season
  from public.acc_hotstint_leaderboard
  where board_scope = 'seasonal' and qualifying = p_qualifying and season <> ''
$$;


--
-- Name: acc_lap_ledger_ingest(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_lap_ledger_ingest(p_files jsonb) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  f        jsonb;
  d        jsonb;
  v_id     bigint;
  v_at     timestamptz;
  v_laps   integer;
  v_new    text[] := '{}';
  inserted integer := 0;
begin
  for f in select * from jsonb_array_elements(p_files) loop
    v_at := (f->>'session_at')::timestamptz;
    select coalesce(sum((x->>'laps')::int), 0) into v_laps
      from jsonb_array_elements(coalesce(f->'drivers', '[]'::jsonb)) x;

    insert into public.acc_lap_ledger_files
      (file_key, source, session_type, track_key, session_at, laps, drivers)
    values
      (f->>'file_key', f->>'source', f->>'session_type', f->>'track_key', v_at,
       v_laps, jsonb_array_length(coalesce(f->'drivers', '[]'::jsonb)))
    on conflict (file_key) do nothing
    returning id into v_id;

    continue when v_id is null;  -- already recorded
    inserted := inserted + 1;
    v_new := v_new || (f->>'file_key');

    for d in select * from jsonb_array_elements(coalesce(f->'drivers', '[]'::jsonb)) loop
      insert into public.acc_lap_ledger (file_id, steam_id, car_model_id, laps, valid_laps)
      values (v_id, d->>'steam_id', (d->>'car_model_id')::int,
              (d->>'laps')::int, (d->>'valid_laps')::int);
    end loop;
  end loop;

  -- Latest name per driver across the newly recorded files, one sorted
  -- upsert (see header). Only ever moves forward in time.
  insert into public.acc_driver_names as n (steam_id, driver_name, last_seen_at)
  select steam_id, driver_name, seen_at
  from (
    select distinct on (dr->>'steam_id')
           dr->>'steam_id' as steam_id, dr->>'driver_name' as driver_name,
           (fl->>'session_at')::timestamptz as seen_at
    from jsonb_array_elements(p_files) fl
    cross join jsonb_array_elements(coalesce(fl->'drivers', '[]'::jsonb)) dr
    where fl->>'file_key' = any (v_new) and coalesce(dr->>'driver_name', '') <> ''
    order by dr->>'steam_id', (fl->>'session_at')::timestamptz desc
  ) latest
  order by steam_id
  on conflict (steam_id) do update
    set driver_name = excluded.driver_name, last_seen_at = excluded.last_seen_at
    where excluded.last_seen_at > n.last_seen_at;

  return inserted;
end;
$$;


--
-- Name: acc_qualifying_backfill_targets(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_qualifying_backfill_targets() RETURNS TABLE(file_key text)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select distinct g.q_file_key
  from public.gt3_race_qualifying g
  where g.q_file_key like 'accsm%'
    and not exists (select 1 from public.acc_qualifying_results r where r.file_id = g.q_file_id)
  order by 1;
$$;


--
-- Name: acc_qualifying_ingest(jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.acc_qualifying_ingest(p_files jsonb) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
declare
  f        jsonb;
  v_id     bigint;
  v_rows   integer;
  written  integer := 0;
begin
  for f in select * from jsonb_array_elements(p_files) loop
    select id into v_id from public.acc_lap_ledger_files where file_key = f->>'file_key';
    continue when v_id is null;

    insert into public.acc_qualifying_results (file_id, position, steam_id, best_lap_ms)
    select v_id, x.position, x.steam_id, x.best_lap_ms
    from jsonb_to_recordset(coalesce(f->'results', '[]'::jsonb))
           as x (position integer, steam_id text, best_lap_ms integer)
    where x.steam_id is not null and x.steam_id <> ''
    on conflict (file_id, position) do nothing;

    get diagnostics v_rows = row_count;
    if v_rows > 0 then written := written + 1; end if;
  end loop;
  return written;
end;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: registrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.registrations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    series text NOT NULL,
    season text NOT NULL,
    championship_key text NOT NULL,
    division_id integer,
    team_id uuid,
    car_model_id integer,
    race_number integer,
    entry_class text,
    meta jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    status text DEFAULT 'confirmed'::text NOT NULL,
    waitlist_position integer,
    CONSTRAINT registrations_status_check CHECK ((status = ANY (ARRAY['confirmed'::text, 'waitlisted'::text]))),
    CONSTRAINT registrations_waitlist_position_check CHECK ((((status = 'confirmed'::text) AND (waitlist_position IS NULL)) OR ((status = 'waitlisted'::text) AND (waitlist_position IS NOT NULL))))
);


--
-- Name: admin_add_team_driver(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.admin_add_team_driver(p_registration_id uuid, p_driver_id uuid) RETURNS public.registrations
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
DECLARE
  v_anchor            registrations;
  v_row               registrations;
  v_max_team_size     integer;
  v_shared_car        boolean;
  v_requires_division boolean;
  v_driver_division   integer;
  v_team_size         integer;
  v_slot              integer;
  v_waitlist_position integer;
BEGIN
  SELECT * INTO v_anchor FROM registrations WHERE id = p_registration_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'REGISTRATION_NOT_FOUND: %', p_registration_id;
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_anchor.championship_key || ':' || v_anchor.season, 0));

  SELECT max_team_size, shared_car, requires_division
    INTO v_max_team_size, v_shared_car, v_requires_division
  FROM championships
  WHERE registration_key = v_anchor.championship_key
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMPIONSHIP_KEY_INVALID: %', v_anchor.championship_key;
  END IF;

  SELECT division_id INTO v_driver_division FROM drivers WHERE id = p_driver_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'DRIVER_NOT_FOUND: %', p_driver_id;
  END IF;

  -- Drivers across every car of the team (confirmed and waitlisted alike —
  -- a team split across the two is still one team).
  SELECT count(*) INTO v_team_size
  FROM registration_drivers rd
  JOIN registrations r ON r.id = rd.registration_id
  WHERE r.championship_key = v_anchor.championship_key
    AND r.season = v_anchor.season
    AND (r.id = v_anchor.id
         OR (v_anchor.team_id IS NOT NULL AND r.team_id = v_anchor.team_id));

  IF v_max_team_size IS NOT NULL AND v_team_size >= v_max_team_size THEN
    RAISE EXCEPTION 'TEAM_FULL: % of % drivers', v_team_size, v_max_team_size;
  END IF;

  IF v_requires_division THEN
    IF v_driver_division IS NULL THEN
      RAISE EXCEPTION 'DIVISION_UNASSIGNED: %', p_driver_id;
    END IF;
    IF v_anchor.division_id IS NOT NULL AND v_driver_division <> v_anchor.division_id THEN
      RAISE EXCEPTION 'DIVISION_MISMATCH: driver % is division %, expected %',
        p_driver_id, v_driver_division, v_anchor.division_id;
    END IF;
  END IF;

  IF v_shared_car THEN
    -- ── Shared car: join the existing car ────────────────────────────────
    SELECT coalesce(max(slot) + 1, 0) INTO v_slot
    FROM registration_drivers WHERE registration_id = v_anchor.id;

    BEGIN
      INSERT INTO registration_drivers (registration_id, driver_id, slot)
      VALUES (v_anchor.id, p_driver_id, v_slot);
    EXCEPTION WHEN unique_violation THEN
      RAISE EXCEPTION 'DRIVER_ALREADY_CLAIMED: %', p_driver_id;
    END;

    RETURN v_anchor;
  END IF;

  -- ── Car per driver: a new car for the new driver ───────────────────────
  -- Same status as the team. A waitlisted team's new car joins the back of
  -- the queue (the admin page sorts a team by its lowest position, so the
  -- team itself doesn't move).
  IF v_anchor.status = 'waitlisted' THEN
    SELECT coalesce(max(waitlist_position), 0) + 1 INTO v_waitlist_position
    FROM registrations
    WHERE championship_key = v_anchor.championship_key
      AND season = v_anchor.season
      AND status = 'waitlisted';
  END IF;

  INSERT INTO registrations (
    series, season, championship_key, division_id, team_id,
    car_model_id, race_number, entry_class, status, waitlist_position
  ) VALUES (
    v_anchor.series, v_anchor.season, v_anchor.championship_key,
    coalesce(v_anchor.division_id, v_driver_division), v_anchor.team_id,
    -- race_number stays NULL: on a car-per-driver championship the number
    -- comes from drivers.driver_number at entrylist-push time.
    v_anchor.car_model_id, NULL, v_anchor.entry_class,
    v_anchor.status, v_waitlist_position
  )
  RETURNING * INTO v_row;

  BEGIN
    INSERT INTO registration_drivers (registration_id, driver_id, slot)
    VALUES (v_row.id, p_driver_id, 0);
  EXCEPTION WHEN unique_violation THEN
    -- Raising aborts the whole function, so the car inserted above goes too.
    RAISE EXCEPTION 'DRIVER_ALREADY_CLAIMED: %', p_driver_id;
  END;

  RETURN v_row;
END;
$$;


--
-- Name: FUNCTION admin_add_team_driver(p_registration_id uuid, p_driver_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.admin_add_team_driver(p_registration_id uuid, p_driver_id uuid) IS 'Admin: add a driver to an existing team (new car on car-per-driver championships, next slot on shared cars). Enforces team size, division and the one-claim-per-event rule; not max_registrations. Service role only. See 20261005_admin_add_team_driver.sql.';


--
-- Name: admin_merge_into_team(uuid, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.admin_merge_into_team(p_target_registration_id uuid, p_source_registration_id uuid) RETURNS public.registrations
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
DECLARE
  v_target     registrations;
  v_source     registrations;
  v_source_ids uuid[];
  v_driver_ids uuid[];
  v_driver_id  uuid;
BEGIN
  SELECT * INTO v_target FROM registrations WHERE id = p_target_registration_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'REGISTRATION_NOT_FOUND: %', p_target_registration_id;
  END IF;
  SELECT * INTO v_source FROM registrations WHERE id = p_source_registration_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'REGISTRATION_NOT_FOUND: %', p_source_registration_id;
  END IF;

  IF v_source.championship_key <> v_target.championship_key
     OR v_source.season <> v_target.season THEN
    RAISE EXCEPTION 'MERGE_DIFFERENT_EVENT: % vs %',
      v_source.championship_key || '/' || v_source.season,
      v_target.championship_key || '/' || v_target.season;
  END IF;

  -- Same lock as register_entry() / admin_add_team_driver() (advisory xact
  -- locks are re-entrant, so the nested calls below take it again freely).
  PERFORM pg_advisory_xact_lock(
    hashtextextended(v_target.championship_key || ':' || v_target.season, 0));

  -- Every car of the source team in this event.
  SELECT array_agg(id) INTO v_source_ids
  FROM registrations
  WHERE championship_key = v_source.championship_key
    AND season = v_source.season
    AND (id = v_source.id
         OR (v_source.team_id IS NOT NULL AND team_id = v_source.team_id));

  IF v_target.id = ANY (v_source_ids)
     OR (v_target.team_id IS NOT NULL AND v_target.team_id = v_source.team_id) THEN
    RAISE EXCEPTION 'MERGE_SAME_TEAM: %', p_source_registration_id;
  END IF;

  SELECT array_agg(rd.driver_id ORDER BY r.created_at, rd.slot) INTO v_driver_ids
  FROM registration_drivers rd
  JOIN registrations r ON r.id = rd.registration_id
  WHERE rd.registration_id = ANY (v_source_ids);

  IF v_driver_ids IS NULL THEN
    RAISE EXCEPTION 'MERGE_SOURCE_EMPTY: %', p_source_registration_id;
  END IF;

  -- Cascades to registration_drivers, freeing the claims.
  DELETE FROM registrations WHERE id = ANY (v_source_ids);

  FOREACH v_driver_id IN ARRAY v_driver_ids LOOP
    PERFORM admin_add_team_driver(v_target.id, v_driver_id);
  END LOOP;

  RETURN v_target;
END;
$$;


--
-- Name: FUNCTION admin_merge_into_team(p_target_registration_id uuid, p_source_registration_id uuid); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.admin_merge_into_team(p_target_registration_id uuid, p_source_registration_id uuid) IS 'Admin: delete the source entry (whole team) and add its drivers to the target team via admin_add_team_driver(), atomically. For two solo entries that share a car. Service role only. See 20261005b_admin_merge_into_team.sql.';


--
-- Name: bump_registrations_on_driver_update(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.bump_registrations_on_driver_update() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if (new.steam_id, new.first_name, new.last_name, new.display_name, new.driver_number)
     is distinct from
     (old.steam_id, old.first_name, old.last_name, old.display_name, old.driver_number)
  then
    update registrations r
       set updated_at = now()
      from registration_drivers rd
     where rd.driver_id = new.id
       and rd.registration_id = r.id;
  end if;
  return new;
end $$;


--
-- Name: driver_directory(text, text, integer, integer, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.driver_directory(p_search text DEFAULT NULL::text, p_sort text DEFAULT 'wins'::text, p_division integer DEFAULT NULL::integer, p_limit integer DEFAULT 50, p_offset integer DEFAULT 0) RETURNS TABLE(id uuid, display_name text, driver_number integer, country text, division_id integer, tier text, is_sralien boolean, starts bigint, wins bigint, podiums bigint, composite numeric, total_count bigint)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  with q as (
    -- Escape LIKE wildcards so a search for "_" or "%" is literal.
    select nullif(trim(replace(replace(replace(coalesce(p_search, ''), '\', '\\'), '%', '\%'), '_', '\_')), '') as term
  ),
  rows as (
    select d.id, d.display_name, d.driver_number, d.country, d.division_id, d.tier::text as tier,
           d.is_sralien, r.starts, r.wins, r.podiums, dr.composite
    from public.drivers d
    left join public.driver_race_stats r
      on r.player_id = 'S' || d.steam_id and r.series = 'GT3'
    left join public.driver_ratings dr
      on dr.player_id = 'S' || d.steam_id and dr.engine = 'v2-openskill'
    cross join q
    where (q.term is null
           -- the bare name: display_name carries a '┊<number>' suffix, which
           -- would make a search for "81" also hit #815, #810, …
           or split_part(d.display_name, '┊', 1) ilike '%' || q.term || '%'
           or d.driver_number::text = q.term)
      and (p_division is null or d.division_id = p_division)
  )
  select r.*, count(*) over () as total_count
  from rows r
  order by
    case when p_sort = 'name'    then lower(r.display_name) end asc,
    case when p_sort = 'number'  then r.driver_number end asc nulls last,
    case when p_sort = 'starts'  then r.starts end desc nulls last,
    case when p_sort = 'podiums' then r.podiums end desc nulls last,
    case when p_sort = 'rating'  then r.composite end desc nulls last,
    case when p_sort not in ('name', 'number', 'starts', 'podiums', 'rating') then r.wins end desc nulls last,
    r.starts desc nulls last,
    lower(r.display_name),
    r.id
  limit greatest(1, least(p_limit, 200))
  offset greatest(0, p_offset);
$$;


--
-- Name: driver_frequent_rivals(text, integer); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.driver_frequent_rivals(p_player text, p_limit integer DEFAULT 8) RETURNS TABLE(player_id text, meetings bigint, ahead bigint, behind bigint)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select pb.player_id,
         count(*),
         count(*) filter (where ha.finish_position < hb.finish_position),
         count(*) filter (where hb.finish_position < ha.finish_position)
  from public.race_participation pa
  join public.race_participation pb on pb.file_id = pa.file_id and pb.player_id <> pa.player_id
  join public.srating_history ha on ha.id = pa.srating_id
  join public.srating_history hb on hb.id = pb.srating_id
  where pa.player_id = p_player
  group by pb.player_id
  order by count(*) desc, pb.player_id
  limit greatest(1, least(p_limit, 50));
$$;


--
-- Name: driver_head_to_head(text, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.driver_head_to_head(p_a text, p_b text) RETURNS TABLE(season integer, event integer, track text, event_date date, a_pos integer, b_pos integer, verified boolean, same_race boolean)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select ha.season, ha.event, ha.track, ha.event_date,
         ha.finish_position, hb.finish_position,
         (pa.file_id is not null and pb.file_id is not null),
         coalesce(pa.file_id = pb.file_id, false)
  from public.srating_history ha
  join public.srating_history hb
    on hb.series = ha.series and hb.season = ha.season and hb.event = ha.event
  left join public.race_participation pa on pa.srating_id = ha.id
  left join public.race_participation pb on pb.srating_id = hb.id
  where ha.player_id = p_a and hb.player_id = p_b
    and ha.series = 'GT3'
    and ha.finish_position is not null and hb.finish_position is not null
    and (not ha.excluded or ha.exclude_reason in ('Legacy exclusion', 'Server crash'))
    and (not hb.excluded or hb.exclude_reason in ('Legacy exclusion', 'Server crash'))
  order by ha.season desc, ha.event desc;
$$;


--
-- Name: driver_hotlap_placings(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.driver_hotlap_placings(p_steam_id text) RETURNS TABLE(season text, track_key text, car_model_id integer, best_lap_ms integer, is_wet boolean, "position" bigint, board_size bigint)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  with mine as (
    select distinct split_part(h.season, '-', 1) as season, h.track_key
    from public.acc_hotlap_leaderboard h
    where h.steam_id = p_steam_id and h.board_scope = 'seasonal'
  ),
  board as (
    select distinct on (s.season, h.track_key, h.steam_id, h.car_model_id)
           s.season, h.track_key, h.steam_id, h.car_model_id, h.best_lap_ms, h.is_wet
    from public.acc_hotlap_leaderboard h
    cross join lateral (select split_part(h.season, '-', 1) as season) s
    join mine m on m.season = s.season and m.track_key = h.track_key
    where h.board_scope = 'seasonal'
    order by s.season, h.track_key, h.steam_id, h.car_model_id, h.best_lap_ms
  ),
  ranked as (
    select b.*,
           row_number() over (partition by b.season, b.track_key
                              order by b.best_lap_ms, b.steam_id, b.car_model_id) as "position",
           count(*) over (partition by b.season, b.track_key) as board_size
    from board b
  )
  select distinct on (r.season, r.track_key)
         r.season, r.track_key, r.car_model_id, r.best_lap_ms, r.is_wet, r."position", r.board_size
  from ranked r
  where r.steam_id = p_steam_id
  order by r.season, r.track_key, r."position";
$$;


--
-- Name: drivers_champion_number_swap(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.drivers_champion_number_swap() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
declare
  v_full text;
begin
  if new.is_champion then
    new.reserved_number := old.driver_number;
    new.driver_number   := 1;
  else
    new.driver_number   := old.reserved_number;
    new.reserved_number := null;
  end if;

  v_full := trim(concat_ws(' ', new.first_name, new.last_name));
  if v_full <> '' then
    new.display_name := v_full || coalesce('┊' || new.driver_number, '');
  end if;
  return new;
end $$;


--
-- Name: drivers_guard_reserved_number(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.drivers_guard_reserved_number() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if new.driver_number is not null and exists (
       select 1 from drivers
       where  reserved_number = new.driver_number
         and  id <> new.id)
  then
    raise exception 'driver_number % is reserved for the reigning champion', new.driver_number
      using errcode = '23505';
  end if;
  return new;
end $$;


--
-- Name: drivers_overview(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.drivers_overview() RETURNS jsonb
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  select jsonb_build_object(
    'numbered',     (select count(*) from public.drivers where driver_number is not null),
    'with_results', (select count(*) from public.drivers d
                     where exists (select 1 from public.driver_race_stats r
                                   where r.player_id = 'S' || d.steam_id and r.series = 'GT3')),
    'in_division',  (select count(*) from public.drivers where division_id is not null),
    'with_country', (select count(*) from public.drivers where country is not null),
    'countries',    coalesce((select jsonb_agg(jsonb_build_object('country', country, 'count', n) order by n desc, country)
                              from (select country, count(*) as n from public.drivers
                                    where country is not null group by country) c), '[]'::jsonb),
    'divisions',    coalesce((select jsonb_agg(jsonb_build_object('division', division_id, 'total', total,
                                                                  'gold', gold, 'silver', silver, 'sralien', sralien)
                                               order by division_id)
                              from (select division_id, count(*) as total,
                                           count(*) filter (where tier = 'gold')   as gold,
                                           count(*) filter (where tier = 'silver') as silver,
                                           count(*) filter (where is_sralien)      as sralien
                                    from public.drivers where division_id is not null
                                    group by division_id) v), '[]'::jsonb),
    'computed_at',  now()
  );
$$;


--
-- Name: enqueue_entrylist_push(text[]); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.enqueue_entrylist_push(p_registration_keys text[]) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  IF p_registration_keys IS NULL OR cardinality(p_registration_keys) = 0 THEN
    RETURN;
  END IF;

  INSERT INTO public.bot_jobs (type, payload)
  SELECT 'entrylist_push',
         jsonb_build_object('championship_key', t.emperor_championship_id::text)
    FROM public.championship_accsm_targets t
   WHERE t.registration_key = ANY (p_registration_keys)
  ON CONFLICT DO NOTHING;
END;
$$;


--
-- Name: FUNCTION enqueue_entrylist_push(p_registration_keys text[]); Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON FUNCTION public.enqueue_entrylist_push(p_registration_keys text[]) IS 'Queue an ACCSM entrylist rebuild for every enrolled target of these registration_keys. Called from the registration triggers; safe to call by hand to force a resync: SELECT enqueue_entrylist_push(ARRAY[''gt3-liaw'']).';


--
-- Name: has_admin_permission(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.has_admin_permission(perm text) RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select
    exists (
      select 1 from drivers d
      where d.user_id = (select auth.uid()) and d.is_admin
    )
    or exists (
      select 1 from admin_permissions p
      where p.user_id = (select auth.uid()) and p.permission = perm
    );
$$;


--
-- Name: prequal_top_laps(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.prequal_top_laps(p_event_id text) RETURNS TABLE(steam_id text, car_model_id integer, lap_ms integer, laps_in_car bigint)
    LANGUAGE sql STABLE
    SET search_path TO ''
    AS $$
  SELECT r.steam_id, r.car_model_id, r.lap_ms, r.laps_in_car
  FROM (
    SELECT l.steam_id, l.car_model_id, l.lap_ms,
           row_number() OVER w AS rn,
           count(*)     OVER (PARTITION BY l.steam_id, l.car_model_id) AS laps_in_car
    FROM public.prequal_laps l
    WHERE l.event_id = p_event_id
    WINDOW w AS (PARTITION BY l.steam_id, l.car_model_id ORDER BY l.lap_ms)
  ) r
  JOIN public.prequal_events e ON e.id = p_event_id
  WHERE r.rn <= e.laps_counted
$$;


--
-- Name: refresh_site_stats(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.refresh_site_stats() RETURNS void
    LANGUAGE plpgsql
    SET search_path TO ''
    AS $$
begin
  refresh materialized view concurrently public.sra_stats_global;
  refresh materialized view concurrently public.driver_lap_totals;
  refresh materialized view concurrently public.driver_race_stats;
  refresh materialized view concurrently public.race_participation;
  refresh materialized view concurrently public.site_track_laps;
  refresh materialized view concurrently public.site_car_laps;
  refresh materialized view concurrently public.driver_car_laps;
  refresh materialized view concurrently public.driver_pole_stats;
end;
$$;


--
-- Name: register_entry(text, text, text, uuid, integer, integer, text, uuid, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.register_entry(p_series text, p_season text, p_championship_key text, p_team_id uuid, p_car_model_id integer, p_race_number integer, p_entry_class text, p_registrant_driver_id uuid, p_drivers jsonb) RETURNS public.registrations
    LANGUAGE plpgsql
    AS $$
DECLARE
  v_max               integer;
  v_min_team_size     integer;
  v_max_team_size     integer;
  v_shared_car        boolean;
  v_roster_size       integer;
  v_row_count         integer;
  v_allow_solo        boolean;
  v_confirmed_count    integer;
  v_status             text;
  v_waitlist_position  integer;
  v_row                registrations;
  v_registrant_row     registrations;
  v_division_id        integer;
  v_driver             jsonb;
  v_driver_id          uuid;
  v_driver_division    integer;
  v_registrant_found   boolean := false;
  v_requires_division  boolean;
BEGIN
  IF p_drivers IS NULL OR jsonb_array_length(p_drivers) = 0 THEN
    RAISE EXCEPTION 'EMPTY_ROSTER: at least one driver is required';
  END IF;

  SELECT max_registrations, min_team_size, max_team_size, shared_car, requires_division
    INTO v_max, v_min_team_size, v_max_team_size, v_shared_car, v_requires_division
  FROM championships
  WHERE registration_key = p_championship_key
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'CHAMPIONSHIP_KEY_INVALID: %', p_championship_key;
  END IF;

  FOR v_driver IN SELECT * FROM jsonb_array_elements(p_drivers)
  LOOP
    v_driver_id := (v_driver->>'driver_id')::uuid;

    IF v_driver_id = p_registrant_driver_id THEN
      v_registrant_found := true;
    END IF;

    SELECT division_id INTO v_driver_division
    FROM drivers WHERE id = v_driver_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'DRIVER_NOT_FOUND: %', v_driver_id;
    END IF;

    -- Grading checks only apply to a championship that grades. Without
    -- them v_division_id stays NULL and the entry is written ungraded.
    IF v_requires_division THEN
      IF v_driver_division IS NULL THEN
        RAISE EXCEPTION 'DIVISION_UNASSIGNED: %', v_driver_id;
      END IF;

      IF v_division_id IS NULL THEN
        v_division_id := v_driver_division;
      ELSIF v_division_id != v_driver_division THEN
        RAISE EXCEPTION 'DIVISION_MISMATCH: driver % is division %, expected %',
          v_driver_id, v_driver_division, v_division_id;
      END IF;
    END IF;
  END LOOP;

  IF NOT v_registrant_found THEN
    RAISE EXCEPTION 'REGISTRANT_NOT_IN_ROSTER: %', p_registrant_driver_id;
  END IF;

  -- ── Roster size ────────────────────────────────────────────────────────
  --
  -- count(DISTINCT ...), NOT jsonb_array_length: a payload listing the same
  -- driver twice would otherwise satisfy a minimum of 2 with one person. That
  -- duplicate would ultimately fail on registration_drivers' unique claim —
  -- but only AFTER this check had already passed it, so the size rule has to
  -- count people, not array elements.
  SELECT count(DISTINCT (d->>'driver_id'))
    INTO v_roster_size
  FROM jsonb_array_elements(p_drivers) d;

  IF v_max_team_size IS NOT NULL AND v_roster_size > v_max_team_size THEN
    RAISE EXCEPTION 'TEAM_TOO_LARGE: % drivers, maximum % for this championship',
      v_roster_size, v_max_team_size;
  END IF;

  IF v_roster_size < v_min_team_size THEN
    -- The per-driver exception, granted by SRA-Bot. coalesce because the
    -- column is nullable and NULL means "not granted", not "unknown".
    SELECT coalesce(allow_gt3_team_series_solo_registration, false)
      INTO v_allow_solo
    FROM drivers WHERE id = p_registrant_driver_id;

    IF NOT coalesce(v_allow_solo, false) THEN
      RAISE EXCEPTION 'SOLO_NOT_PERMITTED: % driver(s), minimum % for this championship',
        v_roster_size, v_min_team_size;
    END IF;
  END IF;

  -- How many registrations rows this entry occupies: one car for the whole
  -- roster, or one car per driver.
  v_row_count := CASE WHEN v_shared_car THEN 1 ELSE v_roster_size END;

  PERFORM pg_advisory_xact_lock(hashtextextended(p_championship_key || ':' || p_season, 0));

  SELECT count(*) INTO v_confirmed_count
  FROM registrations
  WHERE championship_key = p_championship_key
    AND season = p_season
    AND status = 'confirmed';

  -- The whole entry is confirmed or waitlisted together.
  IF v_max IS NOT NULL AND v_confirmed_count + v_row_count > v_max THEN
    v_status := 'waitlisted';
    SELECT coalesce(max(waitlist_position), 0) + 1 INTO v_waitlist_position
    FROM registrations
    WHERE championship_key = p_championship_key
      AND season = p_season
      AND status = 'waitlisted';
  ELSE
    v_status := 'confirmed';
    v_waitlist_position := NULL;
  END IF;

  IF v_shared_car THEN
    -- ── Shared car: one row, every driver on it ────────────────────────
    INSERT INTO registrations (
      series, season, championship_key, division_id, team_id,
      car_model_id, race_number, entry_class, status, waitlist_position
    ) VALUES (
      p_series, p_season, p_championship_key, v_division_id, p_team_id,
      p_car_model_id, p_race_number, p_entry_class, v_status, v_waitlist_position
    )
    RETURNING * INTO v_row;
    v_registrant_row := v_row;

    FOR v_driver IN SELECT * FROM jsonb_array_elements(p_drivers)
    LOOP
      BEGIN
        INSERT INTO registration_drivers (registration_id, driver_id, driver_category, slot)
        VALUES (
          v_row.id,
          (v_driver->>'driver_id')::uuid,
          -- Explicit value wins (admin override); otherwise derive from tier.
          coalesce(
            (v_driver->>'driver_category')::integer,
            public.acc_driver_category(
              (SELECT tier FROM drivers WHERE id = (v_driver->>'driver_id')::uuid))
          ),
          coalesce((v_driver->>'slot')::integer, 0)
        );
      EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'DRIVER_ALREADY_CLAIMED: %', (v_driver->>'driver_id')::uuid;
      END;
    END LOOP;
  ELSE
    -- ── Car per driver: one row per DISTINCT driver, one driver each ───
    --
    -- race_number is passed through as given (null from the site): the
    -- number derives from drivers.driver_number at entrylist-push time, and
    -- an explicit team number only makes sense for a shared car. slot is
    -- always 0 — each car has a single seat.
    FOR v_driver IN
      SELECT DISTINCT ON (d->>'driver_id') d
      FROM jsonb_array_elements(p_drivers) d
      ORDER BY d->>'driver_id'
    LOOP
      v_driver_id := (v_driver->>'driver_id')::uuid;

      INSERT INTO registrations (
        series, season, championship_key, division_id, team_id,
        car_model_id, race_number, entry_class, status, waitlist_position
      ) VALUES (
        p_series, p_season, p_championship_key, v_division_id, p_team_id,
        p_car_model_id, p_race_number, p_entry_class, v_status, v_waitlist_position
      )
      RETURNING * INTO v_row;

      BEGIN
        INSERT INTO registration_drivers (registration_id, driver_id, driver_category, slot)
        VALUES (
          v_row.id,
          v_driver_id,
          -- Explicit value wins (admin override); otherwise derive from tier.
          coalesce(
            (v_driver->>'driver_category')::integer,
            public.acc_driver_category((SELECT tier FROM drivers WHERE id = v_driver_id))
          ),
          0
        );
      EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'DRIVER_ALREADY_CLAIMED: %', v_driver_id;
      END;

      IF v_driver_id = p_registrant_driver_id THEN
        v_registrant_row := v_row;
      END IF;

      IF v_waitlist_position IS NOT NULL THEN
        v_waitlist_position := v_waitlist_position + 1;
      END IF;
    END LOOP;
  END IF;

  RETURN v_registrant_row;
END;
$$;


--
-- Name: registration_drivers_derive_category(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.registration_drivers_derive_category() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  NEW.driver_category := public.acc_driver_category(
    (SELECT tier FROM drivers WHERE id = NEW.driver_id));
  RETURN NEW;
END;
$$;


--
-- Name: registration_drivers_set_event_key(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.registration_drivers_set_event_key() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  select championship_key, season
    into new.championship_key, new.season
  from public.registrations
  where id = new.registration_id;

  if new.championship_key is null then
    raise exception 'registration_drivers: no registrations row for registration_id %', new.registration_id;
  end if;

  return new;
end;
$$;


--
-- Name: registrations_enqueue_entrylist_push(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.registrations_enqueue_entrylist_push() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_keys text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT array_agg(DISTINCT championship_key) INTO v_keys FROM new_rows;
  ELSIF TG_OP = 'DELETE' THEN
    SELECT array_agg(DISTINCT championship_key) INTO v_keys FROM old_rows;
  ELSE
    -- An entry moved between championships has to rebuild both grids.
    SELECT array_agg(DISTINCT k) INTO v_keys
      FROM (SELECT championship_key AS k FROM new_rows
            UNION
            SELECT championship_key      FROM old_rows) s;
  END IF;

  PERFORM public.enqueue_entrylist_push(v_keys);
  RETURN NULL;
END;
$$;


--
-- Name: set_champion(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_champion(p_driver_id uuid) RETURNS void
    LANGUAGE plpgsql
    SET search_path TO 'public'
    AS $$
begin
  if not exists (select 1 from drivers where id = p_driver_id) then
    raise exception 'no driver %', p_driver_id;
  end if;
  update drivers set is_champion = false where is_champion and id <> p_driver_id;
  update drivers set is_champion = true  where id = p_driver_id and not is_champion;
end $$;


--
-- Name: set_updated_at(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.set_updated_at() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END $$;


--
-- Name: stw_can_manage(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_can_manage() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from stw_stewards s
     where s.driver_id = stw_current_driver_id()
       and s.is_active
       and s.role in ('manager', 'head_steward', 'admin')
  )
$$;


--
-- Name: stw_ticket_votes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_ticket_votes (
    ticket_id uuid NOT NULL,
    voter_id uuid NOT NULL,
    code text,
    note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    entered_by uuid,
    phase text DEFAULT 'ruling'::text NOT NULL,
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    CONSTRAINT stw_ticket_votes_phase_check CHECK ((phase = ANY (ARRAY['ruling'::text, 'appeal'::text])))
);


--
-- Name: stw_cast_vote(uuid, text[], text, uuid, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_cast_vote(p_ticket_id uuid, p_codes text[] DEFAULT ARRAY[]::text[], p_note text DEFAULT NULL::text, p_voter_id uuid DEFAULT NULL::uuid, p_phase text DEFAULT 'ruling'::text) RETURNS SETOF public.stw_ticket_votes
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_voter uuid;
  v_note  text;
  v_code  text;
begin
  if not stw_is_steward() then
    raise exception 'Only stewards may record a recommendation'
      using errcode = 'PT403';
  end if;

  if p_phase not in ('ruling', 'appeal') then
    raise exception 'A recommendation is on the ruling or on the appeal, not %',
      p_phase using errcode = 'PT400';
  end if;

  v_voter := coalesce(p_voter_id, stw_current_driver_id());
  v_note  := nullif(btrim(coalesce(p_note, '')), '');

  if not exists (select 1 from stw_stewards where driver_id = v_voter) then
    raise exception 'A recommendation can only be recorded for a steward'
      using errcode = 'PT400';
  end if;

  if not exists (select 1 from stw_tickets where id = p_ticket_id) then
    raise exception 'That ticket no longer exists' using errcode = 'PT404';
  end if;

  if p_phase = 'appeal' and not exists (
       select 1 from stw_tickets
        where id = p_ticket_id and appeal_ref is not null) then
    raise exception 'That ticket has no appeal to recommend on'
      using errcode = 'PT409';
  end if;

  -- Replace, not merge. Done inside one function so a steward is never seen
  -- holding no recommendation at all between the delete and the insert.
  delete from stw_ticket_votes
   where ticket_id = p_ticket_id and voter_id = v_voter and phase = p_phase;

  foreach v_code in array coalesce(p_codes, array[]::text[]) loop
    insert into stw_ticket_votes
      (ticket_id, voter_id, phase, code, note, entered_by,
       created_at, updated_at)
    values
      (p_ticket_id, v_voter, p_phase, nullif(v_code, '__nfa__'), v_note,
       stw_current_driver_id(), now(), now());
  end loop;

  return query
    select * from stw_ticket_votes
     where ticket_id = p_ticket_id and voter_id = v_voter and phase = p_phase;
end;
$$;


--
-- Name: stw_tickets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_tickets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    round_id uuid NOT NULL,
    ref text NOT NULL,
    origin text DEFAULT 'driver'::text NOT NULL,
    reporter_id uuid,
    offender_id uuid,
    offender_car_number integer,
    division integer,
    lap integer,
    turn integer,
    content text,
    thread_id bigint,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    code text,
    is_lap1 boolean DEFAULT false NOT NULL,
    official_comment text,
    notes_private text,
    flag text,
    decided_by uuid,
    decided_at timestamp with time zone,
    appeal_ref text,
    appeal_content text,
    appeal_outcome text,
    appeal_code text,
    appeal_comment text,
    appeal_notes_private text,
    appeal_decided_by uuid,
    appeal_decided_at timestamp with time zone,
    status text DEFAULT 'open'::text NOT NULL,
    thread_message_id bigint,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    appeal_thread_id bigint,
    appeal_thread_message_id bigint,
    appeal_filed_at timestamp with time zone,
    CONSTRAINT stw_tickets_appeal_outcome_check CHECK ((appeal_outcome = ANY (ARRAY['pending'::text, 'accepted'::text, 'denied'::text, 'withdrawn'::text]))),
    CONSTRAINT stw_tickets_flag_check CHECK (((flag IS NULL) OR (flag = 'needs_more'::text))),
    CONSTRAINT stw_tickets_origin_check CHECK ((origin = ANY (ARRAY['driver'::text, 'lap1'::text, 'steward'::text]))),
    CONSTRAINT stw_tickets_status_check CHECK ((status = ANY (ARRAY['open'::text, 'under_review'::text, 'decided'::text, 'appealed'::text, 'final'::text, 'invalid'::text, 'withdrawn'::text])))
);

ALTER TABLE ONLY public.stw_tickets REPLICA IDENTITY FULL;


--
-- Name: stw_create_steward_ticket(uuid, text, integer, uuid, integer, integer, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_create_steward_ticket(p_round_id uuid, p_origin text, p_division integer, p_offender_id uuid, p_lap integer DEFAULT NULL::integer, p_turn integer DEFAULT NULL::integer, p_content text DEFAULT NULL::text) RETURNS public.stw_tickets
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare
  v_round  stw_rounds;
  v_ref    text;
  v_prefix text;
  v_next   int;
  v_row    stw_tickets;
begin
  -- Same gate as every other write from the page. Not stw_is_steward_admin():
  -- raising a ticket is ordinary stewarding, unlike changing what a tier means.
  if not stw_is_steward() then
    raise exception 'Only stewards may raise a ticket'
      using errcode = 'PT403';
  end if;

  if p_origin not in ('lap1', 'steward') then
    raise exception 'A steward-raised ticket is lap1 or steward, not %', p_origin
      using errcode = 'PT400';
  end if;

  select * into v_round from stw_rounds where id = p_round_id;
  if not found then
    raise exception 'That round no longer exists' using errcode = 'PT404';
  end if;

  -- Published is the line. Before it, the report has not gone out and a ticket
  -- added now is simply part of the round. After it, drivers have been told
  -- what their penalties are and 6.6's appeal clock is running against a
  -- report that would no longer match the ledger.
  if v_round.status in ('published', 'appeals', 'final') then
    raise exception 'R% is already published - a ticket added now would not be in the report drivers were given', v_round.round
      using errcode = 'PT409';
  end if;

  if p_offender_id is null then
    raise exception 'A ticket needs the driver it is about'
      using errcode = 'PT400';
  end if;

  v_prefix := v_round.series || '-S' || v_round.season || 'R' || v_round.round || '-';

  -- One sequence per round shared with driver reports, so a round's tickets
  -- read in the order they arrived however they arrived. Locked against the
  -- round so two stewards pressing at once cannot take the same number; the
  -- unique (round_id, ref) would catch it either way, but with an error at the
  -- steward rather than a retry.
  perform 1 from stw_rounds where id = p_round_id for update;

  select coalesce(max(substring(ref from '[0-9]+$')::int), 0) + 1
    into v_next
    from stw_tickets
   where round_id = p_round_id
     and ref like v_prefix || '%'
     and substring(ref from '[0-9]+$') is not null;

  v_ref := v_prefix || lpad(v_next::text, 3, '0');

  insert into stw_tickets (
    round_id, ref, origin, reporter_id, offender_id, offender_car_number,
    division, lap, turn, content, is_lap1, status)
  values (
    p_round_id, v_ref, p_origin,
    null,                        -- no reporter: that is what makes it ours
    p_offender_id,
    (select driver_number from drivers where id = p_offender_id),
    p_division, p_lap, p_turn, p_content,
    p_origin = 'lap1',           -- recorded, not an engine input
    'under_review')              -- it arrives already in front of the stewards
  returning * into v_row;

  return v_row;
end;
$_$;


--
-- Name: stw_current_discord_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_current_discord_id() RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'auth', 'public'
    AS $$
  select i.provider_id
    from auth.identities i
   where i.user_id = auth.uid()
     and i.provider = 'discord'
   limit 1
$$;


--
-- Name: stw_current_driver_id(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_current_driver_id() RETURNS uuid
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select d.id
    from drivers d
   where d.discord_id = stw_current_discord_id()
   limit 1
$$;


--
-- Name: stw_enqueue(text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_enqueue(p_kind text, p_target uuid) RETURNS uuid
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_type     text;
  v_recent   int;
  v_cooldown interval;
  v_id       uuid;
begin
  if not stw_is_steward() then
    raise exception 'not a steward' using errcode = '42501';
  end if;

  v_type := case p_kind
    when 'publish'         then 'stw_publish'
    when 'publish_appeals' then 'stw_publish'
    when 'accsm_plan'      then 'stw_accsm_plan'
    when 'accsm_apply'     then 'stw_accsm_apply'
    when 'repaint_round'   then 'stw_repaint_round'
    when 'repaint_ticket'  then 'stw_repaint_ticket'
    when 'acknowledge'     then 'stw_acknowledge'
    when 'recreate_thread' then 'stw_recreate_thread'
    when 'remind'          then 'stw_remind'
  end;
  if v_type is null then
    raise exception 'unknown stewarding job %', p_kind using errcode = '22023';
  end if;

  -- PT403: PostgREST answers HTTP 403, which is what this is.
  if p_kind in ('publish', 'publish_appeals', 'repaint_round',
                'accsm_plan', 'accsm_apply')
     and not stw_can_manage() then
    raise exception 'publishing, updating the round''s threads and applying penalties to ACCSM need the Manager or Admin role'
      using errcode = 'PT403';
  end if;

  v_cooldown := case v_type when 'stw_remind' then interval '30 minutes'
                            else interval '60 seconds' end;

  select count(*) into v_recent
    from bot_jobs
   where type = v_type
     and payload->>'target' = p_target::text
     and created_at > now() - v_cooldown;
  if v_recent > 0 then
    -- PT429 -> HTTP 429 through PostgREST, so the page reads "you just did
    -- that" rather than a server error.
    raise exception '%', case v_type
        when 'stw_remind' then 'the driver was reminded less than 30 minutes ago'
        else 'that was just requested — give it a minute' end
      using errcode = 'PT429';
  end if;

  insert into bot_jobs (type, payload)
  values (v_type, jsonb_build_object(
            'target', p_target,
            'requested_by', stw_current_driver_id(),
            -- publish_appeals: the same publish, plus the appeal results post
            'appeal_results', p_kind = 'publish_appeals'))
  returning id into v_id;

  return v_id;
end;
$$;


--
-- Name: stw_guard_account_edit(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_guard_account_edit() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  if new.content is distinct from old.content
     and old.origin = 'driver'
     and coalesce(auth.role(), '') = 'authenticated' then
    raise exception 'a driver''s report cannot be edited -- only lap-1 and steward tickets'
      using errcode = 'PT403';
  end if;
  return new;
end;
$$;


--
-- Name: stw_is_steward(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_is_steward() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from stw_stewards s
     where s.driver_id = stw_current_driver_id()
       and s.is_active
  )
$$;


--
-- Name: stw_is_steward_admin(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_is_steward_admin() RETURNS boolean
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select exists (
    select 1 from stw_stewards s
     where s.driver_id = stw_current_driver_id()
       and s.is_active
       and s.role in ('head_steward', 'admin')
  )
$$;


--
-- Name: stw_job_status(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_job_status(p_id uuid) RETURNS TABLE(status text, error text, created_at timestamp with time zone, processed_at timestamp with time zone)
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select j.status, j.error, j.created_at, j.processed_at
    from bot_jobs j
   where j.id = p_id
     and j.type like 'stw\_%'
     and stw_is_steward();
$$;


--
-- Name: stw_public_driver_name(uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_public_driver_name(p_driver_id uuid) RETURNS text
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  select nullif(btrim(coalesce(d.first_name, '') || ' ' ||
                      coalesce(d.last_name, '')), '')
    from drivers d
   where d.id = p_driver_id
     -- THE GATE. Without it this is a name lookup for any driver id, and the
     -- ids are enumerable from the published tickets' offender_id column.
     and exists (select 1
                   from stw_tickets t
                   join stw_rounds r on r.id = t.round_id
                  where t.offender_id = p_driver_id
                    and r.status in ('published', 'appeals', 'final'));
$$;


--
-- Name: stw_set_ticket_party(uuid, text, uuid); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_set_ticket_party(p_ticket uuid, p_role text, p_driver uuid) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  t      stw_tickets%rowtype;
  v_rst  text;
  v_old  uuid;
  v_num  int;
  v_me   uuid := stw_current_driver_id();
  v_from text;
  v_to   text;
begin
  if not stw_is_steward() then
    raise exception 'not a steward' using errcode = '42501';
  end if;
  if p_role not in ('offender', 'reporter') then
    raise exception 'role must be offender or reporter' using errcode = '22023';
  end if;

  select * into t from stw_tickets where id = p_ticket for update;
  if not found then
    raise exception 'that ticket no longer exists' using errcode = 'P0002';
  end if;
  select status into v_rst from stw_rounds where id = t.round_id;
  if v_rst in ('published', 'appeals', 'final') and not stw_can_manage() then
    raise exception 'this round is published: changing who a ticket is about needs the Manager or Admin role'
      using errcode = 'PT403';
  end if;

  select driver_number into v_num from drivers where id = p_driver;
  if not found then
    raise exception 'no such driver' using errcode = 'P0002';
  end if;

  v_old := case p_role when 'offender' then t.offender_id else t.reporter_id end;
  if v_old is not distinct from p_driver then
    return;                                   -- nothing to change
  end if;
  -- Offender = reporter is allowed: that is a self-report, which the page
  -- already labels as one.

  if p_role = 'offender' then
    update stw_tickets
       set offender_id = p_driver,
           offender_car_number = v_num,
           decided_at = case when v_rst in ('published', 'appeals', 'final')
                              and code is not null then now() else decided_at end,
           decided_by = case when v_rst in ('published', 'appeals', 'final')
                              and code is not null then v_me else decided_by end
     where id = p_ticket;
  else
    update stw_tickets set reporter_id = p_driver where id = p_ticket;
  end if;

  select coalesce('#' || d.driver_number || ' ', '') ||
         btrim(coalesce(d.first_name, '') || ' ' || coalesce(d.last_name, ''))
    into v_from from drivers d where d.id = v_old;
  select coalesce('#' || d.driver_number || ' ', '') ||
         btrim(coalesce(d.first_name, '') || ' ' || coalesce(d.last_name, ''))
    into v_to from drivers d where d.id = p_driver;
  insert into stw_ticket_comments (ticket_id, author_id, body)
  values (p_ticket, v_me,
          (case p_role when 'offender' then 'Reported driver' else 'Reporter' end)
          || ' changed: ' || coalesce(v_from, 'nobody') || ' -> ' || v_to);

  insert into bot_jobs (type, payload)
  values ('stw_party_changed', jsonb_build_object(
            'target', p_ticket, 'role', p_role, 'requested_by', v_me));
end;
$$;


--
-- Name: stw_stamp_appeal_filed(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_appeal_filed() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
begin
  if new.appeal_ref is not null
     and new.appeal_ref is distinct from old.appeal_ref then
    new.appeal_filed_at := now();
  end if;
  return new;
end $$;


--
-- Name: stw_stamp_comment(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_comment() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  -- Only for a real user session. The bot writes as the service role, where
  -- auth.uid() is null, and keeps whatever it set itself.
  if auth.uid() is null then
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.author_id  := stw_current_driver_id();
    new.created_at := now();
  else
    -- An edit cannot move a comment to another author or backdate it, and it
    -- leaves a mark: a silently edited deliberation is worse than none.
    new.author_id  := old.author_id;
    new.created_at := old.created_at;
    if new.body is distinct from old.body then
      new.edited_at := now();
    end if;
  end if;
  return new;
end;
$$;


--
-- Name: stw_stamp_decider(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_decider() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  new.updated_at := now();

  -- Only for a real user session. The bot writes as the service role, where
  -- auth.uid() is null, and must keep whatever it set itself.
  if auth.uid() is null then
    return new;
  end if;

  new.updated_by := stw_current_driver_id();

  if new.code is distinct from old.code then
    new.decided_by := stw_current_driver_id();
    new.decided_at := now();
  end if;

  if new.appeal_outcome is distinct from old.appeal_outcome
     or new.appeal_code is distinct from old.appeal_code then
    new.appeal_decided_by := stw_current_driver_id();
    new.appeal_decided_at := now();
  end if;

  return new;
end;
$$;


--
-- Name: stw_stamp_driver_season(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_driver_season() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if auth.uid() is null then
    return new;
  end if;
  new.updated_by := stw_current_driver_id();
  new.updated_at := now();
  return new;
end;
$$;


--
-- Name: stw_stamp_setting(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_setting() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if auth.uid() is null then
    return new;           -- the bot writes as the service role
  end if;
  new.key := old.key;     -- the contract, not editable
  new.updated_by := stw_current_driver_id();
  new.updated_at := now();
  return new;
end;
$$;


--
-- Name: stw_stamp_vote(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.stw_stamp_vote() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
begin
  if auth.uid() is null then
    return new;               -- the bot writes as the service role
  end if;

  if tg_op = 'INSERT' then
    -- Supplied when voting for someone else; defaulted when voting for
    -- yourself, so the ordinary case sends nothing and cannot get it wrong.
    new.voter_id := coalesce(new.voter_id, stw_current_driver_id());
    if not exists (select 1 from stw_stewards
                    where driver_id = new.voter_id) then
      raise exception 'A recommendation can only be recorded for a steward'
        using errcode = 'PT400';
    end if;
    new.created_at := now();
  else
    -- A vote cannot be MOVED to another steward. Changing whose it is means
    -- deleting it and recording a new one, so the created_at and entered_by on
    -- a row always describe the vote that is actually in it.
    new.voter_id   := old.voter_id;
    new.created_at := old.created_at;
  end if;

  -- Always the person at the keyboard, never what the client sent.
  new.entered_by := stw_current_driver_id();
  new.updated_at := now();
  return new;
end;
$$;


--
-- Name: sync_driver_category_on_tier_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.sync_driver_category_on_tier_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
BEGIN
  UPDATE registration_drivers rd
     SET driver_category = public.acc_driver_category(NEW.tier)
   WHERE rd.driver_id = NEW.id
     AND rd.driver_category = public.acc_driver_category(OLD.tier)
     AND rd.driver_category IS DISTINCT FROM public.acc_driver_category(NEW.tier)
     AND EXISTS (
       SELECT 1 FROM championships c
        WHERE c.registration_key = rd.championship_key
          AND NOT c.concluded
     );
  RETURN NULL;
END;
$$;


--
-- Name: teams_enqueue_entrylist_push(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.teams_enqueue_entrylist_push() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_keys text[];
BEGIN
  SELECT array_agg(DISTINCT r.championship_key) INTO v_keys
    FROM new_rows n
    JOIN public.registrations r ON r.team_id = n.id;

  PERFORM public.enqueue_entrylist_push(v_keys);
  RETURN NULL;
END;
$$;


--
-- Name: acc_cars; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_cars (
    car_model_id integer NOT NULL,
    name text NOT NULL,
    car_group text NOT NULL,
    year integer,
    brand_logo_url text
);


--
-- Name: acc_driver_names; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_driver_names (
    steam_id text NOT NULL,
    driver_name text NOT NULL,
    last_seen_at timestamp with time zone NOT NULL
);


--
-- Name: acc_hotlap_leaderboard; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_hotlap_leaderboard (
    track_key text NOT NULL,
    steam_id text NOT NULL,
    driver_name text NOT NULL,
    car_model text,
    best_lap_ms integer NOT NULL,
    sectors_ms jsonb,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    car_model_id integer NOT NULL,
    is_wet boolean DEFAULT false NOT NULL,
    board_scope text DEFAULT 'persistent'::text NOT NULL,
    season text DEFAULT ''::text NOT NULL,
    total_laps integer DEFAULT 0 NOT NULL,
    total_valid_laps integer DEFAULT 0 NOT NULL,
    car_group text,
    best_sectors_ms jsonb
);


--
-- Name: COLUMN acc_hotlap_leaderboard.best_sectors_ms; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.acc_hotlap_leaderboard.best_sectors_ms IS 'Per-sector minimum (ms) across all valid laps for this (track, car, driver, board) — potential best. NULL = not computed.';


--
-- Name: acc_hotlap_refresh_state; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_hotlap_refresh_state (
    id text DEFAULT 'global'::text NOT NULL,
    refresh_started_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acc_hotstint_leaderboard; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_hotstint_leaderboard (
    track_key text NOT NULL,
    car_group text NOT NULL,
    steam_id text NOT NULL,
    board_scope text DEFAULT 'persistent'::text NOT NULL,
    season text DEFAULT ''::text NOT NULL,
    is_wet boolean DEFAULT false NOT NULL,
    qualifying boolean DEFAULT false NOT NULL,
    driver_name text NOT NULL,
    car_model text,
    car_model_id integer NOT NULL,
    best_stint_ms integer NOT NULL,
    sectors_ms jsonb,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    total_laps integer DEFAULT 0 NOT NULL,
    total_valid_laps integer DEFAULT 0 NOT NULL,
    stint_laps jsonb
);


--
-- Name: acc_lap_ledger; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_lap_ledger (
    file_id bigint NOT NULL,
    steam_id text NOT NULL,
    car_model_id integer NOT NULL,
    laps integer NOT NULL,
    valid_laps integer NOT NULL,
    CONSTRAINT acc_lap_ledger_check CHECK (((valid_laps >= 0) AND (valid_laps <= laps))),
    CONSTRAINT acc_lap_ledger_laps_check CHECK ((laps >= 0))
);


--
-- Name: acc_lap_ledger_files; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_lap_ledger_files (
    id bigint NOT NULL,
    file_key text NOT NULL,
    source text NOT NULL,
    session_type text NOT NULL,
    track_key text NOT NULL,
    session_at timestamp with time zone NOT NULL,
    laps integer DEFAULT 0 NOT NULL,
    drivers integer DEFAULT 0 NOT NULL,
    processed_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT acc_lap_ledger_files_drivers_check CHECK ((drivers >= 0)),
    CONSTRAINT acc_lap_ledger_files_laps_check CHECK ((laps >= 0)),
    CONSTRAINT acc_lap_ledger_files_source_check CHECK ((source = ANY (ARRAY['accweb'::text, 'accsm1'::text, 'accsm2'::text])))
);


--
-- Name: acc_lap_ledger_files_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.acc_lap_ledger_files ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.acc_lap_ledger_files_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: acc_processed_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_processed_sessions (
    session_url text NOT NULL,
    track text NOT NULL,
    session_type text NOT NULL,
    session_date text NOT NULL,
    processed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acc_qualifying_results; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_qualifying_results (
    file_id bigint NOT NULL,
    "position" integer NOT NULL,
    steam_id text NOT NULL,
    best_lap_ms integer,
    CONSTRAINT acc_qualifying_results_best_lap_ms_check CHECK (((best_lap_ms IS NULL) OR (best_lap_ms > 0))),
    CONSTRAINT acc_qualifying_results_position_check CHECK (("position" > 0))
);


--
-- Name: acc_race_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_race_sessions (
    session_key text NOT NULL,
    event_key text NOT NULL,
    session_type text NOT NULL,
    track_key text NOT NULL,
    server_name text,
    session_date timestamp with time zone NOT NULL,
    session_file text,
    meta_data text,
    championship_id text,
    season_id text,
    is_wet_session boolean DEFAULT false NOT NULL,
    best_lap_ms integer,
    results jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acc_race_sessions_staging; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_race_sessions_staging (
    session_key text NOT NULL,
    event_key text NOT NULL,
    session_type text NOT NULL,
    track_key text NOT NULL,
    server_name text,
    session_date timestamp with time zone NOT NULL,
    session_file text,
    meta_data text,
    championship_id text,
    season_id text,
    is_wet_session boolean DEFAULT false NOT NULL,
    best_lap_ms integer,
    results jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acc_tracks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acc_tracks (
    track_key text NOT NULL,
    display_name text NOT NULL,
    splash_art_url text,
    country text,
    location text,
    length_m integer,
    CONSTRAINT acc_tracks_length_m_check CHECK (((length_m IS NULL) OR (length_m > 0)))
);


--
-- Name: accsm_survey_manifest; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.accsm_survey_manifest (
    host text NOT NULL,
    session_date text NOT NULL,
    session_type text NOT NULL,
    track text,
    results_url text NOT NULL,
    backfill_status text,
    backfill_error text,
    backfilled_at timestamp with time zone
);


--
-- Name: acevo_hotlap_cache; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_hotlap_cache (
    track_key text NOT NULL,
    entries jsonb DEFAULT '[]'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    last_session_date timestamp with time zone
);


--
-- Name: acevo_hotlap_cache_v2; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_hotlap_cache_v2 (
    layout_key text NOT NULL,
    entries jsonb NOT NULL,
    last_session_date text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acevo_hotlap_refresh_state; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_hotlap_refresh_state (
    id text DEFAULT 'global'::text NOT NULL,
    last_session_date timestamp with time zone,
    refresh_started_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acevo_processed_sessions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_processed_sessions (
    session_url text NOT NULL,
    track text NOT NULL,
    session_type text NOT NULL,
    session_date text NOT NULL,
    processed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acevo_race_results_cache; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_race_results_cache (
    track_key text NOT NULL,
    session_type text NOT NULL,
    session_result jsonb NOT NULL,
    fetched_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acevo_round_points_cache; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_round_points_cache (
    track_key text NOT NULL,
    race_position_points jsonb DEFAULT '{}'::jsonb NOT NULL,
    fastest_lap_steam_id text,
    pole_steam_id text,
    race_session_date timestamp with time zone,
    qualify_session_date timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    pole_lap_ms bigint
);


--
-- Name: acevo_round_points_cache_v2; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.acevo_round_points_cache_v2 (
    layout_key text NOT NULL,
    race_position_points jsonb,
    fastest_lap_steam_id text,
    pole_steam_id text,
    pole_lap_ms integer,
    race_session_date timestamp with time zone,
    qualify_session_date timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: admin_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.admin_permissions (
    user_id uuid NOT NULL,
    permission text NOT NULL,
    granted_at timestamp with time zone DEFAULT now() NOT NULL,
    granted_by uuid
);


--
-- Name: bop_config; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bop_config (
    id text DEFAULT 'default'::text NOT NULL,
    bop_id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text DEFAULT 'Default'::text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: bop_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bop_entries (
    track text NOT NULL,
    car_model integer NOT NULL,
    ballast_kg integer DEFAULT 0 NOT NULL,
    restrictor integer DEFAULT 0 NOT NULL
);


--
-- Name: bot_jobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.bot_jobs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    type text NOT NULL,
    payload jsonb DEFAULT '{}'::jsonb NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    error text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    processed_at timestamp with time zone
);


--
-- Name: calendar_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.calendar_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    title text NOT NULL,
    description text,
    event_date text NOT NULL,
    game text,
    event_type text DEFAULT 'event'::text NOT NULL,
    href text,
    color text,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    slug text,
    opens_at text,
    CONSTRAINT calendar_events_event_type_check CHECK ((event_type = ANY (ARRAY['event'::text, 'deadline'::text, 'stream'::text, 'announcement'::text])))
);


--
-- Name: championship_accsm_targets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championship_accsm_targets (
    emperor_championship_id uuid NOT NULL,
    registration_key text NOT NULL,
    division_id integer,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: COLUMN championship_accsm_targets.division_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.championship_accsm_targets.division_id IS 'Which division''s entries belong on this ACCSM grid. NULL = every entry for this registration_key (a championship with requires_division = false).';


--
-- Name: championship_division_nights; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championship_division_nights (
    championship_id uuid NOT NULL,
    division_id integer NOT NULL,
    day_offset integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT championship_division_nights_offset_range CHECK (((day_offset >= 0) AND (day_offset <= 6)))
);


--
-- Name: TABLE championship_division_nights; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.championship_division_nights IS 'Series-level race-night rule: days after a round''s own date that each division races. Authoring input for championship_round_division_times, which is regenerated from this on save and is what the site actually reads. A division with no row races on the round date.';


--
-- Name: championship_presets; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championship_presets (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    description text,
    template jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT championship_presets_name_not_blank CHECK ((btrim(name) <> ''::text)),
    CONSTRAINT championship_presets_template_is_object CHECK ((jsonb_typeof(template) = 'object'::text))
);


--
-- Name: TABLE championship_presets; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.championship_presets IS 'Named starting points for the admin New Event form. template is the form''s PresetTemplate shape (jsonb), stripped of anything unique per event. Admin-only: RLS on, no policies.';


--
-- Name: championship_round_division_times; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championship_round_division_times (
    championship_round_id uuid NOT NULL,
    division_id integer NOT NULL,
    starts_at text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE championship_round_division_times; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.championship_round_division_times IS 'Per-division start time overrides for a round. A division with no row here races at championship_rounds.starts_at. Exists for split-night series like the GT3 Team Series (D1/D3 Tuesday, D2/D4 Wednesday).';


--
-- Name: championship_rounds; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championship_rounds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    championship_id uuid NOT NULL,
    round integer NOT NULL,
    track text NOT NULL,
    race_length text DEFAULT ''::text NOT NULL,
    starts_at text,
    emperor_track text,
    emperor_raw_track_name text,
    hotlap_released boolean DEFAULT false NOT NULL
);


--
-- Name: championships; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.championships (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    slug text NOT NULL,
    game text NOT NULL,
    title text NOT NULL,
    class_tag text NOT NULL,
    format_tag text,
    event_type text DEFAULT 'championship'::text NOT NULL,
    classes text[] DEFAULT '{}'::text[] NOT NULL,
    logo_url text,
    race_format text DEFAULT ''::text NOT NULL,
    race_days text,
    rules_bullets text[] DEFAULT '{}'::text[] NOT NULL,
    discord_links jsonb DEFAULT '[]'::jsonb NOT NULL,
    results_url text,
    results_label text,
    emperor_championship_id text,
    simgrid_id integer,
    standings_key text,
    registration_key text,
    registration_season text,
    registration_open boolean DEFAULT false NOT NULL,
    max_team_size integer,
    allowed_cars text[],
    teaser_only boolean DEFAULT false NOT NULL,
    concluded boolean DEFAULT false NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    max_registrations integer,
    requires_division boolean DEFAULT true NOT NULL,
    division_driver_cap integer,
    min_team_size integer DEFAULT 1 NOT NULL,
    shared_car boolean DEFAULT false NOT NULL,
    CONSTRAINT championships_division_driver_cap_positive CHECK (((division_driver_cap IS NULL) OR (division_driver_cap > 0))),
    CONSTRAINT championships_max_registrations_positive CHECK (((max_registrations IS NULL) OR (max_registrations > 0))),
    CONSTRAINT championships_min_team_size_positive CHECK ((min_team_size >= 1)),
    CONSTRAINT championships_team_size_range CHECK (((max_team_size IS NULL) OR (min_team_size <= max_team_size)))
);


--
-- Name: COLUMN championships.requires_division; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.championships.requires_division IS 'Whether entries are graded into divisions. TRUE for the GT3 Team Series; FALSE for single-grid events like League in a Week, whose registrants need no division assignment.';


--
-- Name: COLUMN championships.division_driver_cap; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.championships.division_driver_cap IS 'Soft per-division DRIVER target, shown as a count on the register page (e.g. "34 / 55 drivers"). Advisory only — nothing blocks or waitlists on it. Contrast max_registrations, which is a HARD cap on confirmed entries (teams/cars) enforced by register_entry(). NULL = no target shown.';


--
-- Name: COLUMN championships.min_team_size; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.championships.min_team_size IS 'Minimum drivers per entry. 1 (default) means solo entries are fine — Endurance, LIAW. 2 on the GT3 Team Series, where a partner is required unless the registrant has drivers.allow_gt3_team_series_solo_registration granted by SRA-Bot. Enforced in register_entry().';


--
-- Name: COLUMN championships.shared_car; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.championships.shared_car IS 'TRUE when every driver on an entry shares ONE car (Endurance): register_entry() writes one registrations row with N registration_drivers. FALSE (default) when each driver has their own car (GT3 Team Series, LIAW): one registrations row per driver, all sharing team_id. The row shape is what readers (entrylist push, entry lists) key off — this flag only decides which shape gets written.';


--
-- Name: classification; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.classification (
    id bigint NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    discord_id text NOT NULL,
    has_signup boolean DEFAULT false NOT NULL,
    computed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: classification_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.classification ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.classification_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: driver_ratings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.driver_ratings (
    player_id text NOT NULL,
    driver_id uuid,
    engine text DEFAULT 'v2-openskill'::text NOT NULL,
    os_mu numeric,
    os_sigma numeric,
    os_ordinal numeric,
    pace numeric,
    num_races integer,
    last_season integer,
    detail jsonb,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    composite numeric,
    pace_pct numeric,
    os_pct numeric,
    cons_pct real
);


--
-- Name: COLUMN driver_ratings.cons_pct; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.driver_ratings.cons_pct IS 'Career steadiness beyond pace, recency-weighted, pool percentile 0-1, higher = steadier.';


--
-- Name: drivers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.drivers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    display_name text NOT NULL,
    steam_id text,
    discord_id text,
    simgrid_driver_id text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    user_id uuid,
    avatar_url text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    is_admin boolean DEFAULT false NOT NULL,
    division_id integer,
    tier public.driver_tier,
    steam_verified boolean DEFAULT false NOT NULL,
    first_name text,
    last_name text,
    driver_number integer,
    is_sralien boolean DEFAULT false NOT NULL,
    short_name character varying(3),
    country character(2),
    source_id integer,
    email text,
    pronoun text,
    phonetic_first_name text,
    phonetic_last_name text,
    timezone_offset text,
    discord_username text,
    discord_joined_datetime timestamp with time zone,
    discord_roles_new jsonb,
    discord_last_updated timestamp with time zone,
    preserve_driver_number boolean,
    allow_gt3_team_series_solo_registration boolean,
    discord_mention_laptime_updates boolean,
    is_sponsor boolean,
    is_champion boolean DEFAULT false NOT NULL,
    photo_url text,
    reserved_number integer,
    CONSTRAINT drivers_champion_runs_one CHECK (((NOT is_champion) OR (driver_number = 1))),
    CONSTRAINT drivers_country_len CHECK (((country IS NULL) OR (char_length(country) = 2))),
    CONSTRAINT drivers_number_range CHECK (((driver_number IS NULL) OR ((driver_number >= 2) AND (driver_number <= 999)) OR ((driver_number = 1) AND is_champion))),
    CONSTRAINT drivers_reserved_number_range CHECK (((reserved_number IS NULL) OR (is_champion AND ((reserved_number >= 2) AND (reserved_number <= 999))))),
    CONSTRAINT drivers_short_name_len CHECK (((short_name IS NULL) OR (char_length((short_name)::text) = 3)))
);


--
-- Name: COLUMN drivers.photo_url; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.drivers.photo_url IS 'Broadcast photo chosen by the driver on /profile (driver-photos bucket). NULL = stock image on stream. Not the Discord avatar.';


--
-- Name: classification_status; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.classification_status AS
 WITH best_quali AS (
         SELECT DISTINCT ON (acc_hotstint_leaderboard.season, acc_hotstint_leaderboard.steam_id) acc_hotstint_leaderboard.season,
            acc_hotstint_leaderboard.steam_id,
            acc_hotstint_leaderboard.best_stint_ms,
            acc_hotstint_leaderboard.total_laps,
            acc_hotstint_leaderboard.car_model_id,
            acc_hotstint_leaderboard.car_model,
            acc_hotstint_leaderboard.sectors_ms,
            acc_hotstint_leaderboard.car_group,
            acc_hotstint_leaderboard.track_key
           FROM public.acc_hotstint_leaderboard
          WHERE ((acc_hotstint_leaderboard.board_scope = 'seasonal'::text) AND (acc_hotstint_leaderboard.qualifying = true) AND (acc_hotstint_leaderboard.is_wet = false) AND (acc_hotstint_leaderboard.best_stint_ms IS NOT NULL))
          ORDER BY acc_hotstint_leaderboard.season, acc_hotstint_leaderboard.steam_id, acc_hotstint_leaderboard.best_stint_ms
        ), quali_laps AS (
         SELECT acc_hotstint_leaderboard.season,
            acc_hotstint_leaderboard.steam_id,
            sum(acc_hotstint_leaderboard.total_laps) AS laps_all_cars
           FROM public.acc_hotstint_leaderboard
          WHERE ((acc_hotstint_leaderboard.board_scope = 'seasonal'::text) AND (acc_hotstint_leaderboard.qualifying = true) AND (acc_hotstint_leaderboard.is_wet = false) AND (acc_hotstint_leaderboard.best_stint_ms IS NOT NULL))
          GROUP BY acc_hotstint_leaderboard.season, acc_hotstint_leaderboard.steam_id
        )
 SELECT c.series,
    c.season,
    c.discord_id,
    d.id AS driver_id,
    d.steam_id,
    d.first_name,
    d.last_name,
    c.has_signup,
    (d.steam_id IS NOT NULL) AS has_account,
    (bq.steam_id IS NOT NULL) AS has_hotstint,
    (c.has_signup AND (d.steam_id IS NOT NULL) AND (bq.steam_id IS NOT NULL)) AS eligible,
    bq.best_stint_ms AS hotstint_ms,
    bq.total_laps AS num_laps,
    (r.player_id IS NOT NULL) AS is_returning,
    COALESCE(r.composite, r.os_ordinal) AS srating_ordinal,
    r.composite,
    r.pace_pct,
    bq.car_model_id,
    bq.car_model,
    bq.sectors_ms,
    bq.car_group,
    bq.track_key,
    r.pace,
    r.os_ordinal AS racecraft,
    ql.laps_all_cars AS num_laps_all_cars
   FROM ((((public.classification c
     LEFT JOIN public.drivers d ON ((d.discord_id = c.discord_id)))
     LEFT JOIN best_quali bq ON (((bq.season = ('S'::text || c.season)) AND (bq.steam_id = ('S'::text || d.steam_id)))))
     LEFT JOIN quali_laps ql ON (((ql.season = ('S'::text || c.season)) AND (ql.steam_id = ('S'::text || d.steam_id)))))
     LEFT JOIN public.driver_ratings r ON (((r.player_id = ('S'::text || d.steam_id)) AND (r.engine = 'v2-openskill'::text))));


--
-- Name: classification_status_public; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.classification_status_public WITH (security_invoker='true') AS
 SELECT w.series,
    w.season,
    COALESCE(d.first_name, bq.driver_name) AS first_name,
    d.last_name,
    bq.best_stint_ms AS hotstint_ms,
    bq.car_model_id,
    bq.car_model,
    COALESCE(d.steam_id, SUBSTRING(bq.steam_id FROM 2)) AS steam_id,
    bq.sectors_ms,
    bq.car_group,
    bq.track_key
   FROM ((( SELECT DISTINCT classification.series,
            classification.season
           FROM public.classification) w
     JOIN public.acc_hotstint_leaderboard bq ON (((bq.season = ('S'::text || w.season)) AND (bq.board_scope = 'seasonal'::text) AND (bq.qualifying = true) AND (bq.is_wet = false) AND (bq.best_stint_ms IS NOT NULL))))
     LEFT JOIN public.drivers d ON ((('S'::text || d.steam_id) = bq.steam_id)));


--
-- Name: VIEW classification_status_public; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.classification_status_public IS 'Public Hot Stint Qualifying board: EVERY qualifying stint set in a season that has a classification window, regardless of whether the driver has a classification row or has ticked signup (changed 2026-08-26 — people sign up throughout the window, often after setting times, and their laps must not be invisible until they do). `classification` is read only for the (series, season) pairs that define a window, never per driver. Eligibility for division assignment is a separate question and still lives in classification_status, which admin reads directly. Never adds discord_id, driver_id, num_laps, or rating internals (composite/pace_pct/srating_ordinal) — those stay admin-only, permanently.';


--
-- Name: divisions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.divisions (
    id integer NOT NULL,
    name text NOT NULL
);


--
-- Name: driver_car_laps; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.driver_car_laps AS
 SELECT l.steam_id,
    l.car_model_id,
    sum(l.laps) AS laps,
    sum(l.valid_laps) AS valid_laps,
    count(DISTINCT l.file_id) AS sessions,
    max(f.session_at) AS last_driven,
    now() AS computed_at
   FROM (public.acc_lap_ledger l
     JOIN public.acc_lap_ledger_files f ON ((f.id = l.file_id)))
  GROUP BY l.steam_id, l.car_model_id
 HAVING (sum(l.laps) > 0)
  WITH NO DATA;


--
-- Name: driver_lap_totals; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.driver_lap_totals AS
 WITH per_driver AS (
         SELECT l.steam_id,
            sum(l.laps) AS laps,
            sum(l.valid_laps) AS valid_laps,
            count(DISTINCT l.file_id) AS sessions,
            min(f.session_at) AS first_seen,
            max(f.session_at) AS last_seen
           FROM (public.acc_lap_ledger l
             JOIN public.acc_lap_ledger_files f ON ((f.id = l.file_id)))
          GROUP BY l.steam_id
        ), top_track AS (
         SELECT DISTINCT ON (l.steam_id) l.steam_id,
            f.track_key,
            sum(l.laps) AS laps
           FROM (public.acc_lap_ledger l
             JOIN public.acc_lap_ledger_files f ON ((f.id = l.file_id)))
          GROUP BY l.steam_id, f.track_key
          ORDER BY l.steam_id, (sum(l.laps)) DESC, f.track_key
        ), top_car AS (
         SELECT DISTINCT ON (acc_lap_ledger.steam_id) acc_lap_ledger.steam_id,
            acc_lap_ledger.car_model_id,
            sum(acc_lap_ledger.laps) AS laps
           FROM public.acc_lap_ledger
          GROUP BY acc_lap_ledger.steam_id, acc_lap_ledger.car_model_id
          ORDER BY acc_lap_ledger.steam_id, (sum(acc_lap_ledger.laps)) DESC, acc_lap_ledger.car_model_id
        )
 SELECT p.steam_id,
    n.driver_name,
    p.laps,
    p.valid_laps,
    p.sessions,
    p.first_seen,
    p.last_seen,
    t.track_key AS top_track_key,
    t.laps AS top_track_laps,
    c.car_model_id AS top_car_model_id,
    c.laps AS top_car_laps,
    rank() OVER (ORDER BY p.laps DESC) AS laps_rank,
    now() AS computed_at
   FROM (((per_driver p
     LEFT JOIN public.acc_driver_names n USING (steam_id))
     LEFT JOIN top_track t USING (steam_id))
     LEFT JOIN top_car c USING (steam_id))
  WITH NO DATA;


--
-- Name: srating_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.srating_history (
    id bigint NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    event integer NOT NULL,
    track text,
    event_date date,
    driver_id uuid,
    player_id text NOT NULL,
    finish_position integer,
    pace_norm numeric,
    laps integer,
    pace numeric,
    openskill numeric,
    composite numeric,
    excluded boolean DEFAULT false NOT NULL,
    exclude_reason text,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    consistency real,
    os_pct real
);


--
-- Name: COLUMN srating_history.consistency; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.srating_history.consistency IS 'Steadiness beyond pace, rolling (same window as pace), pool percentile 0-1, higher = steadier.';


--
-- Name: COLUMN srating_history.os_pct; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.srating_history.os_pct IS 'Head-to-head (OpenSkill mu -- what the composite uses, not the ordinal in `openskill`) as-of that week, pool percentile 0-1, higher = better.';


--
-- Name: race_participation; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.race_participation AS
 WITH h AS (
         SELECT srating_history.id,
            srating_history.player_id,
            srating_history.series,
            srating_history.season,
            srating_history.event,
            srating_history.event_date,
            srating_history.laps
           FROM public.srating_history
          WHERE ((srating_history.finish_position IS NOT NULL) AND (srating_history.laps IS NOT NULL))
        ), cand AS (
         SELECT h.id AS srating_id,
            h.player_id,
            h.series,
            h.season,
            h.event,
            f.id AS file_id,
            abs((l.laps - h.laps)) AS lap_diff,
            abs(EXTRACT(epoch FROM (f.session_at - (h.event_date)::timestamp with time zone))) AS secs_off
           FROM ((h
             JOIN public.acc_lap_ledger l ON ((l.steam_id = h.player_id)))
             JOIN public.acc_lap_ledger_files f ON (((f.id = l.file_id) AND (f.session_type ~~ 'R%'::text) AND (f.session_at >= (h.event_date - '1 day'::interval)) AND (f.session_at < (h.event_date + '7 days'::interval)))))
        ), nearest AS (
         SELECT x.srating_id,
            x.player_id,
            x.series,
            x.season,
            x.event,
            x.file_id,
            x.lap_diff,
            x.secs_off,
            x.min_off
           FROM ( SELECT c.srating_id,
                    c.player_id,
                    c.series,
                    c.season,
                    c.event,
                    c.file_id,
                    c.lap_diff,
                    c.secs_off,
                    min(c.secs_off) OVER (PARTITION BY c.player_id, c.file_id) AS min_off
                   FROM cand c) x
          WHERE (x.secs_off = x.min_off)
        ), best AS (
         SELECT DISTINCT ON (nearest.srating_id) nearest.srating_id,
            nearest.player_id,
            nearest.series,
            nearest.season,
            nearest.event,
            nearest.file_id,
            nearest.lap_diff,
            nearest.secs_off,
            nearest.min_off,
            count(*) OVER (PARTITION BY nearest.srating_id, nearest.lap_diff) AS ties
           FROM nearest
          ORDER BY nearest.srating_id, nearest.lap_diff, nearest.secs_off
        )
 SELECT srating_id,
    player_id,
    series,
    season,
    event,
    file_id
   FROM best
  WHERE ((lap_diff <= 1) AND (ties = 1))
  WITH NO DATA;


--
-- Name: gt3_race_qualifying; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.gt3_race_qualifying WITH (security_invoker='true') AS
 SELECT rf.id AS race_file_id,
    q.id AS q_file_id,
    q.file_key AS q_file_key
   FROM ((( SELECT DISTINCT race_participation.file_id
           FROM public.race_participation
          WHERE (race_participation.series = 'GT3'::text)) r
     JOIN public.acc_lap_ledger_files rf ON ((rf.id = r.file_id)))
     CROSS JOIN LATERAL ( SELECT q_1.id,
            q_1.file_key
           FROM public.acc_lap_ledger_files q_1
          WHERE ((q_1.session_type ~~ 'Q%'::text) AND (q_1.laps > 0) AND (q_1.session_at >= (rf.session_at - '01:30:00'::interval)) AND (q_1.session_at < rf.session_at) AND (split_part(q_1.file_key, '/'::text, 1) = split_part(rf.file_key, '/'::text, 1)))
          ORDER BY q_1.session_at DESC
         LIMIT 1) q);


--
-- Name: driver_pole_stats; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.driver_pole_stats AS
 SELECT r.steam_id AS player_id,
    count(*) AS poles,
    now() AS computed_at
   FROM (public.gt3_race_qualifying g
     JOIN public.acc_qualifying_results r ON (((r.file_id = g.q_file_id) AND (r."position" = 1) AND (r.best_lap_ms IS NOT NULL))))
  GROUP BY r.steam_id
  WITH NO DATA;


--
-- Name: driver_race_stats; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.driver_race_stats AS
 WITH event_leader AS (
         SELECT srating_history.series,
            srating_history.season,
            srating_history.event,
            srating_history.track,
            max(srating_history.laps) AS leader_laps
           FROM public.srating_history
          GROUP BY srating_history.series, srating_history.season, srating_history.event, srating_history.track
        ), full_distance AS (
         SELECT e.series,
            e.track,
            percentile_cont((0.5)::double precision) WITHIN GROUP (ORDER BY ((e.leader_laps)::double precision)) AS full_laps
           FROM ( SELECT h.series,
                    h.season,
                    h.event,
                    h.track,
                    max(h.laps) AS leader_laps
                   FROM public.srating_history h
                  WHERE (NOT h.excluded)
                  GROUP BY h.series, h.season, h.event, h.track) e
          GROUP BY e.series, e.track
        ), counted AS (
         SELECT h.id,
            h.series,
            h.season,
            h.event,
            h.track,
            h.event_date,
            h.driver_id,
            h.player_id,
            h.finish_position,
            h.pace_norm,
            h.laps,
            h.pace,
            h.openskill,
            h.composite,
            h.excluded,
            h.exclude_reason,
            h.computed_at,
            h.consistency,
            h.os_pct
           FROM ((public.srating_history h
             LEFT JOIN event_leader el USING (series, season, event, track))
             LEFT JOIN full_distance fd USING (series, track))
          WHERE ((h.finish_position IS NOT NULL) AND ((NOT h.excluded) OR (h.exclude_reason = 'Legacy exclusion'::text) OR ((h.exclude_reason = 'Server crash'::text) AND (fd.full_laps > (0)::double precision) AND ((el.leader_laps)::double precision >= ((0.9)::double precision * fd.full_laps)))))
        )
 SELECT player_id,
    series,
    (max((driver_id)::text))::uuid AS driver_id,
    count(*) AS starts,
    count(*) FILTER (WHERE (finish_position = 1)) AS wins,
    count(*) FILTER (WHERE (finish_position <= 3)) AS podiums,
    count(*) FILTER (WHERE (finish_position <= 10)) AS top10s,
    min(finish_position) AS best_finish,
    round(avg(finish_position), 1) AS avg_finish,
    count(DISTINCT season) AS seasons,
    min(event_date) AS first_race,
    max(event_date) AS last_race,
    now() AS computed_at
   FROM counted
  GROUP BY player_id, series
  WITH NO DATA;


--
-- Name: gt3_roster; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.gt3_roster AS
 SELECT COALESCE(NULLIF(TRIM(BOTH FROM ((COALESCE(first_name, ''::text) || ' '::text) || COALESCE(last_name, ''::text))), ''::text), display_name) AS name,
    driver_number AS number,
    division_id AS division,
    initcap((tier)::text) AS split
   FROM public.drivers d
  WHERE ((division_id IS NOT NULL) AND (COALESCE(NULLIF(TRIM(BOTH FROM ((COALESCE(first_name, ''::text) || ' '::text) || COALESCE(last_name, ''::text))), ''::text), display_name) IS NOT NULL));


--
-- Name: host_metrics; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.host_metrics (
    host text NOT NULL,
    role text,
    cpu_pct double precision,
    mem_used_mb double precision,
    mem_total_mb double precision,
    disk_used_gb double precision,
    disk_total_gb double precision,
    load1 double precision,
    uptime_s bigint,
    extra jsonb DEFAULT '{}'::jsonb NOT NULL,
    reported_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: orientation; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.orientation (
    steam_id text NOT NULL,
    driver_id uuid,
    discord_id text,
    status text DEFAULT 'oriented'::text NOT NULL,
    source text,
    notes text,
    oriented_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT orientation_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'oriented'::text, 'failed'::text, 'revoked'::text])))
);


--
-- Name: prequal_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prequal_events (
    id text NOT NULL,
    championship_id uuid NOT NULL,
    source text NOT NULL,
    server_id integer NOT NULL,
    track_key text NOT NULL,
    opens_at timestamp with time zone NOT NULL,
    closes_at timestamp with time zone NOT NULL,
    laps_counted integer DEFAULT 3 NOT NULL,
    no_time_ms integer DEFAULT 180000 NOT NULL,
    class_order text[] DEFAULT '{GT3,CUP,GT4}'::text[] NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT prequal_events_check CHECK ((closes_at > opens_at)),
    CONSTRAINT prequal_events_laps_counted_check CHECK ((laps_counted > 0)),
    CONSTRAINT prequal_events_no_time_ms_check CHECK ((no_time_ms > 0)),
    CONSTRAINT prequal_events_server_id_check CHECK ((server_id >= 0)),
    CONSTRAINT prequal_events_source_check CHECK ((source = ANY (ARRAY['accsm1'::text, 'accsm2'::text])))
);


--
-- Name: TABLE prequal_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.prequal_events IS 'Endurance pre-qualifying windows. Laps from <source> server <server_id> at <track_key> in sessions ending inside [opens_at, closes_at) feed the grid of <championship_id>. Scoring lives in @sra/domain computePrequalStandings.';


--
-- Name: prequal_laps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.prequal_laps (
    event_id text NOT NULL,
    file_key text NOT NULL,
    lap_index integer NOT NULL,
    steam_id text NOT NULL,
    car_model_id integer NOT NULL,
    lap_ms integer NOT NULL,
    session_at timestamp with time zone NOT NULL,
    CONSTRAINT prequal_laps_lap_ms_check CHECK ((lap_ms > 0))
);


--
-- Name: ref_times; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ref_times (
    track text NOT NULL,
    season integer DEFAULT 0 NOT NULL,
    engine text DEFAULT 'v2'::text NOT NULL,
    ref_time_ms numeric,
    pool_size integer,
    n_laps integer,
    as_of date,
    half_life_months numeric,
    computed_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: registration_drivers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.registration_drivers (
    registration_id uuid NOT NULL,
    driver_id uuid NOT NULL,
    driver_category integer DEFAULT 1 NOT NULL,
    slot integer DEFAULT 0 NOT NULL,
    championship_key text NOT NULL,
    season text NOT NULL
);


--
-- Name: server_status; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.server_status (
    server_key text NOT NULL,
    label text NOT NULL,
    last_seen_at timestamp with time zone,
    track_key text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.settings (
    key text NOT NULL,
    value text NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: site_car_laps; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.site_car_laps AS
 SELECT car_model_id,
    sum(laps) AS laps,
    count(DISTINCT steam_id) AS drivers,
    now() AS computed_at
   FROM public.acc_lap_ledger
  GROUP BY car_model_id
 HAVING (sum(laps) > 0)
  WITH NO DATA;


--
-- Name: site_track_laps; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.site_track_laps AS
 SELECT track_key,
    sum(laps) AS laps,
    count(*) FILTER (WHERE (laps > 0)) AS sessions,
    ( SELECT count(DISTINCT l.steam_id) AS count
           FROM (public.acc_lap_ledger l
             JOIN public.acc_lap_ledger_files f2 ON ((f2.id = l.file_id)))
          WHERE (f2.track_key = f.track_key)) AS drivers,
    now() AS computed_at
   FROM public.acc_lap_ledger_files f
  GROUP BY track_key
 HAVING (sum(laps) > 0)
  WITH NO DATA;


--
-- Name: sra_stats_global; Type: MATERIALIZED VIEW; Schema: public; Owner: -
--

CREATE MATERIALIZED VIEW public.sra_stats_global AS
 SELECT 1 AS id,
    count(*) FILTER (WHERE (f.laps > 0)) AS sessions,
    COALESCE(sum(f.laps), (0)::bigint) AS laps,
    ( SELECT count(DISTINCT acc_lap_ledger.steam_id) AS count
           FROM public.acc_lap_ledger) AS drivers,
    (COALESCE(round((sum(((f.laps)::numeric * (t.length_m)::numeric)) / (1000)::numeric)), (0)::numeric))::bigint AS km,
    COALESCE(sum(f.laps) FILTER (WHERE (t.length_m IS NULL)), (0)::bigint) AS laps_without_length,
    min(f.session_at) FILTER (WHERE (f.laps > 0)) AS first_session_at,
    now() AS computed_at
   FROM (public.acc_lap_ledger_files f
     LEFT JOIN public.acc_tracks t ON ((t.track_key = f.track_key)))
  WITH NO DATA;


--
-- Name: srating_history_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

ALTER TABLE public.srating_history ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.srating_history_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: srating_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.srating_settings (
    key text NOT NULL,
    value jsonb NOT NULL,
    label text,
    hint text,
    updated_by text,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: standings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.standings (
    standings_key text NOT NULL,
    data jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: stream_booth; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stream_booth (
    channel_id text NOT NULL,
    members jsonb DEFAULT '[]'::jsonb NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: TABLE stream_booth; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.stream_booth IS 'Live roster of each commentary voice channel, written by SRA-Bot. Read by /overlay/commentators and /overlay/intermission.';


--
-- Name: COLUMN stream_booth.channel_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.stream_booth.channel_id IS 'Discord voice channel id.';


--
-- Name: COLUMN stream_booth.members; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.stream_booth.members IS 'Current members in join order: [{ discord_id, joined_at }]. Bots excluded.';


--
-- Name: stw_accsm_sync; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_accsm_sync (
    round_id uuid NOT NULL,
    plan jsonb,
    planned_at timestamp with time zone,
    applied jsonb,
    applied_at timestamp with time zone,
    requested_by uuid
);


--
-- Name: stw_codes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_codes (
    code text NOT NULL,
    label text NOT NULL,
    pp integer DEFAULT 0 NOT NULL,
    warnings integer DEFAULT 0 NOT NULL,
    q_warnings integer DEFAULT 0 NOT NULL,
    issues_obligation text,
    downgrade_of text,
    escalates_to text,
    escalation_only boolean DEFAULT false NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    sort_order integer,
    description text,
    time_penalty_s integer DEFAULT 0 NOT NULL
);


--
-- Name: stw_driver_names; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_driver_names WITH (security_invoker='false') AS
 SELECT id,
    discord_id,
    first_name,
    last_name,
    driver_number,
    division_id
   FROM public.drivers d;


--
-- Name: stw_driver_season; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_driver_season (
    driver_id uuid NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    fpp integer DEFAULT 0 NOT NULL,
    fpp_reason text,
    opp integer DEFAULT 0 NOT NULL,
    opp_reason text,
    on_probation boolean DEFAULT false NOT NULL,
    probation_reason text,
    probation_from_round integer,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stw_driver_season_fpp_check CHECK ((fpp <= 0)),
    CONSTRAINT stw_driver_season_opp_check CHECK ((opp >= 0))
);


--
-- Name: stw_ledger; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_ledger (
    driver_id uuid NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    round integer NOT NULL,
    participated boolean DEFAULT false NOT NULL,
    attend_source text,
    pp integer DEFAULT 0 NOT NULL,
    warnings integer DEFAULT 0 NOT NULL,
    q_warnings integer DEFAULT 0 NOT NULL,
    carry_in integer DEFAULT 0 NOT NULL,
    carry_out integer DEFAULT 0 NOT NULL,
    pp_effective integer DEFAULT 0 NOT NULL,
    computed_at timestamp with time zone DEFAULT now() NOT NULL,
    race_laps integer
);


--
-- Name: stw_media; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_media (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    ticket_id uuid NOT NULL,
    url text NOT NULL,
    channel_id bigint,
    message_id bigint,
    attachment_id bigint,
    posted_by uuid,
    posted_at timestamp with time zone DEFAULT now() NOT NULL,
    filename text,
    content_type text,
    url_fetched_at timestamp with time zone,
    proxy_url text,
    "position" integer DEFAULT 0 NOT NULL
);


--
-- Name: stw_messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    kind text NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    round integer NOT NULL,
    division integer,
    channel_id bigint NOT NULL,
    message_id bigint NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    part integer DEFAULT 0 NOT NULL,
    CONSTRAINT stw_messages_kind_check CHECK ((kind = ANY (ARRAY['submission'::text, 'review_index'::text, 'report'::text, 'serving'::text])))
);


--
-- Name: stw_obligations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_obligations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    driver_id uuid NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    kind text NOT NULL,
    source text,
    issued_round integer NOT NULL,
    serves_from_round integer NOT NULL,
    expires_after_round integer,
    served_round integer,
    discharged_reason text,
    discharged_by uuid,
    discharged_at timestamp with time zone,
    ticket_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stw_obligations_discharged_reason_check CHECK ((discharged_reason = ANY (ARRAY['served'::text, 'expired_two_skips'::text, 'season_end'::text, 'admin'::text, 'superseded'::text]))),
    CONSTRAINT stw_obligations_kind_check CHECK ((kind = ANY (ARRAY['q_ban'::text, 'q_ban_seasonal'::text, 'pit_start'::text, 'race_ban'::text, 'season_ban'::text, 'sg30'::text]))),
    CONSTRAINT stw_obligations_source_check CHECK ((source = ANY (ARRAY['threshold'::text, 'q_warning_pair'::text, 'direct'::text, 'admin'::text])))
);


--
-- Name: stw_rounds; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_rounds (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    series text DEFAULT 'GT3'::text NOT NULL,
    season integer NOT NULL,
    round integer NOT NULL,
    track_key text,
    event_start timestamp with time zone,
    ticket_deadline timestamp with time zone,
    appeal_deadline timestamp with time zone,
    status text DEFAULT 'pending'::text NOT NULL,
    published_at timestamp with time zone,
    threads_painted_at timestamp with time zone,
    divisions integer[],
    from_schedule boolean DEFAULT false NOT NULL,
    division_deadlines jsonb,
    CONSTRAINT stw_rounds_status_check CHECK ((status = ANY (ARRAY['pending'::text, 'open'::text, 'deliberating'::text, 'published'::text, 'appeals'::text, 'final'::text])))
);


--
-- Name: stw_tickets_public; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_tickets_public WITH (security_invoker='true') AS
 SELECT t.id,
    t.round_id,
    t.ref,
    t.origin,
    t.division,
    t.offender_id,
    t.offender_car_number,
    t.lap,
    t.turn,
    t.code,
    t.official_comment,
    t.appeal_ref,
    t.appeal_outcome,
    t.appeal_code,
    t.appeal_comment,
    t.status
   FROM (public.stw_tickets t
     JOIN public.stw_rounds r ON ((r.id = t.round_id)))
  WHERE (r.status = ANY (ARRAY['published'::text, 'appeals'::text, 'final'::text]));


--
-- Name: stw_public; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_public WITH (security_invoker='true') AS
 SELECT r.series,
    r.season,
    r.round,
    r.track_key,
    p.ref,
    p.origin,
    p.division,
    p.lap,
    p.turn,
    p.offender_car_number,
    p.code AS decision_code,
    c.label AS decision_label,
    c.pp,
    c.warnings,
    c.q_warnings,
    p.official_comment,
    p.appeal_ref,
    p.appeal_outcome,
    p.appeal_comment,
    p.appeal_code,
        CASE
            WHEN ((p.appeal_outcome = 'accepted'::text) AND (p.appeal_code IS NOT NULL)) THEN p.appeal_code
            ELSE p.code
        END AS eff_code,
        CASE
            WHEN ((p.appeal_outcome = 'accepted'::text) AND (p.appeal_code IS NOT NULL)) THEN e.label
            ELSE c.label
        END AS eff_label,
        CASE
            WHEN ((p.appeal_outcome = 'accepted'::text) AND (p.appeal_code IS NOT NULL)) THEN COALESCE(e.pp, 0)
            ELSE COALESCE(c.pp, 0)
        END AS eff_pp,
        CASE
            WHEN ((p.appeal_outcome = 'accepted'::text) AND (p.appeal_code IS NOT NULL)) THEN COALESCE(e.warnings, 0)
            ELSE COALESCE(c.warnings, 0)
        END AS eff_warnings,
        CASE
            WHEN ((p.appeal_outcome = 'accepted'::text) AND (p.appeal_code IS NOT NULL)) THEN COALESCE(e.q_warnings, 0)
            ELSE COALESCE(c.q_warnings, 0)
        END AS eff_q_warnings,
    public.stw_public_driver_name(p.offender_id) AS offender_name
   FROM (((public.stw_tickets_public p
     JOIN public.stw_rounds r ON ((r.id = p.round_id)))
     LEFT JOIN public.stw_codes c ON ((c.code = p.code)))
     LEFT JOIN public.stw_codes e ON ((e.code = p.appeal_code)))
  WHERE (p.status <> ALL (ARRAY['invalid'::text, 'withdrawn'::text]));


--
-- Name: stw_public_ledger; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_public_ledger WITH (security_invoker='false') AS
 WITH snap AS (
         SELECT t.offender_id AS driver_id,
            r_1.series,
            r_1.season,
            mode() WITHIN GROUP (ORDER BY t.offender_car_number) AS car_number,
            mode() WITHIN GROUP (ORDER BY t.division) AS division
           FROM (public.stw_tickets t
             JOIN public.stw_rounds r_1 ON ((r_1.id = t.round_id)))
          WHERE ((t.offender_id IS NOT NULL) AND (r_1.status = ANY (ARRAY['published'::text, 'appeals'::text, 'final'::text])))
          GROUP BY t.offender_id, r_1.series, r_1.season
        )
 SELECT l.series,
    l.season,
    l.round,
    COALESCE(s.car_number, d.driver_number) AS car_number,
    COALESCE(s.division, d.division_id) AS division,
    NULLIF(btrim(((COALESCE(d.first_name, ''::text) || ' '::text) || COALESCE(d.last_name, ''::text))), ''::text) AS name,
    l.pp,
    l.warnings,
    l.carry_in,
    l.carry_out,
    l.pp_effective,
    ( SELECT COALESCE(array_agg(DISTINCT (SUBSTRING(rg.season FROM 2))::integer), '{}'::integer[]) AS "coalesce"
           FROM (public.registration_drivers rd
             JOIN public.registrations rg ON ((rg.id = rd.registration_id)))
          WHERE ((rd.driver_id = l.driver_id) AND (COALESCE(rg.status, 'confirmed'::text) = 'confirmed'::text) AND (rg.season ~* '^s[0-9]+$'::text))) AS roster_seasons,
    ( SELECT COALESCE(jsonb_object_agg(x.season, x.division), '{}'::jsonb) AS "coalesce"
           FROM ( SELECT DISTINCT ON (rg.season) SUBSTRING(rg.season FROM 2) AS season,
                    rg.division_id AS division
                   FROM (public.registration_drivers rd
                     JOIN public.registrations rg ON ((rg.id = rd.registration_id)))
                  WHERE ((rd.driver_id = l.driver_id) AND (COALESCE(rg.status, 'confirmed'::text) = 'confirmed'::text) AND (rg.season ~* '^s[0-9]+$'::text) AND (rg.division_id IS NOT NULL))
                  ORDER BY rg.season) x) AS roster_divisions
   FROM (((public.stw_ledger l
     JOIN public.stw_rounds r ON (((r.series = l.series) AND (r.season = l.season) AND (r.round = l.round))))
     JOIN public.drivers d ON ((d.id = l.driver_id)))
     LEFT JOIN snap s ON (((s.driver_id = l.driver_id) AND (s.series = l.series) AND (s.season = l.season))))
  WHERE ((r.status = ANY (ARRAY['published'::text, 'appeals'::text, 'final'::text])) AND ((l.pp_effective > 0) OR (l.warnings > 0) OR (l.carry_in > 0) OR (l.carry_out > 0)));


--
-- Name: stw_public_roster; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_public_roster WITH (security_invoker='false') AS
 SELECT DISTINCT ON (rd.driver_id, rg.season) 'GT3'::text AS series,
    (SUBSTRING(rg.season FROM 2))::integer AS season,
    COALESCE(d.driver_number, rg.race_number) AS car_number,
    rg.division_id AS division,
    NULLIF(btrim(((COALESCE(d.first_name, ''::text) || ' '::text) || COALESCE(d.last_name, ''::text))), ''::text) AS name
   FROM ((public.registration_drivers rd
     JOIN public.registrations rg ON ((rg.id = rd.registration_id)))
     JOIN public.drivers d ON ((d.id = rd.driver_id)))
  WHERE ((COALESCE(rg.status, 'confirmed'::text) = 'confirmed'::text) AND (rg.season ~* '^s[0-9]+$'::text))
  ORDER BY rd.driver_id, rg.season, rg.division_id;


--
-- Name: stw_routine_comments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_routine_comments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    text text NOT NULL,
    category text,
    sort_order integer,
    is_active boolean DEFAULT true NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: stw_season_pp; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.stw_season_pp WITH (security_invoker='false') AS
 WITH snap AS (
         SELECT t.offender_id AS driver_id,
            r.series,
            r.season,
            mode() WITHIN GROUP (ORDER BY t.offender_car_number) AS car_number,
            mode() WITHIN GROUP (ORDER BY t.division) AS division
           FROM (public.stw_tickets t
             JOIN public.stw_rounds r ON ((r.id = t.round_id)))
          WHERE (t.offender_id IS NOT NULL)
          GROUP BY t.offender_id, r.series, r.season
        ), byseason AS (
         SELECT l.driver_id,
            l.series,
            l.season,
            jsonb_object_agg((l.round)::text, l.pp_effective) AS pp_by_round,
            jsonb_object_agg((l.round)::text, l.warnings) AS w_by_round,
            (sum(l.pp_effective))::integer AS pp_total,
            (sum(l.q_warnings))::integer AS q_warnings
           FROM public.stw_ledger l
          GROUP BY l.driver_id, l.series, l.season
        ), roster AS (
         SELECT DISTINCT rd.driver_id,
            'GT3'::text AS series,
            (SUBSTRING(rg.season FROM 2))::integer AS season,
            rg.division_id AS division,
            rg.race_number AS car_number
           FROM (public.registrations rg
             JOIN public.registration_drivers rd ON ((rd.registration_id = rg.id)))
          WHERE ((COALESCE(rg.status, 'confirmed'::text) = 'confirmed'::text) AND (rg.season ~* '^s[0-9]+$'::text))
        ), people AS (
         SELECT byseason.driver_id,
            byseason.series,
            byseason.season
           FROM byseason
        UNION
         SELECT roster.driver_id,
            roster.series,
            roster.season
           FROM roster
          WHERE (roster.season IS NOT NULL)
        )
 SELECT p.series,
    p.season,
    p.driver_id,
    COALESCE(s.car_number, ro.car_number, d.driver_number) AS driver_number,
    COALESCE(s.division, ro.division) AS division,
    d.first_name,
    d.last_name,
    COALESCE(b.pp_by_round, '{}'::jsonb) AS pp_by_round,
    COALESCE(b.w_by_round, '{}'::jsonb) AS w_by_round,
    COALESCE(b.pp_total, 0) AS pp_total,
    COALESCE(b.q_warnings, 0) AS q_warnings,
    prev.pp_by_round AS prev_by_round
   FROM (((((people p
     JOIN public.drivers d ON ((d.id = p.driver_id)))
     LEFT JOIN byseason b ON (((b.driver_id = p.driver_id) AND (b.series = p.series) AND (b.season = p.season))))
     LEFT JOIN byseason prev ON (((prev.driver_id = p.driver_id) AND (prev.series = p.series) AND (prev.season = (p.season - 1)))))
     LEFT JOIN snap s ON (((s.driver_id = p.driver_id) AND (s.series = p.series) AND (s.season = p.season))))
     LEFT JOIN roster ro ON (((ro.driver_id = p.driver_id) AND (ro.series = p.series) AND (ro.season = p.season))))
  WHERE public.stw_is_steward();


--
-- Name: stw_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_settings (
    key text NOT NULL,
    value jsonb NOT NULL,
    label text,
    hint text,
    updated_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    round_hour boolean DEFAULT true NOT NULL
);


--
-- Name: stw_stewards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_stewards (
    driver_id uuid NOT NULL,
    role text DEFAULT 'steward'::text NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    added_by uuid,
    added_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT stw_stewards_role_check CHECK ((role = ANY (ARRAY['steward'::text, 'manager'::text, 'head_steward'::text, 'admin'::text])))
);


--
-- Name: stw_ticket_comments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.stw_ticket_comments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    ticket_id uuid NOT NULL,
    author_id uuid,
    body text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    edited_at timestamp with time zone,
    CONSTRAINT stw_ticket_comments_body_check CHECK ((length(btrim(body)) > 0))
);


--
-- Name: team_members; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.team_members (
    team_id uuid NOT NULL,
    driver_id uuid NOT NULL,
    driver_category integer DEFAULT 1 NOT NULL
);


--
-- Name: team_registration_drivers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.team_registration_drivers (
    registration_id uuid NOT NULL,
    driver_id uuid NOT NULL,
    driver_category integer DEFAULT 1 NOT NULL,
    slot integer DEFAULT 0 NOT NULL
);


--
-- Name: team_registrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.team_registrations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    team_name text NOT NULL,
    season text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    championship_key text NOT NULL,
    division_id integer,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    entry_class text,
    race_number integer,
    car_model_id integer
);


--
-- Name: teams; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.teams (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    series text NOT NULL,
    season text NOT NULL,
    name text NOT NULL,
    meta jsonb DEFAULT '{}'::jsonb NOT NULL
);


--
-- Name: track_layouts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.track_layouts (
    layout_key text NOT NULL,
    base_track_key text NOT NULL,
    game text NOT NULL,
    layout_name text,
    display_name text NOT NULL,
    map_url text
);


--
-- Name: tracks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.tracks (
    base_track_key text NOT NULL,
    display_name text NOT NULL,
    splash_art_url text,
    country text,
    location text
);


--
-- Name: wrapped_cards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.wrapped_cards (
    season text NOT NULL,
    steam_id text NOT NULL,
    driver_id uuid,
    share_token text NOT NULL,
    card jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: wrapped_seasons; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.wrapped_seasons (
    season text NOT NULL,
    summary jsonb NOT NULL,
    generated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: wrapped_views; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.wrapped_views (
    driver_id uuid NOT NULL,
    season text NOT NULL,
    seen_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: acc_cars acc_cars_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_cars
    ADD CONSTRAINT acc_cars_pkey PRIMARY KEY (car_model_id);


--
-- Name: acc_driver_names acc_driver_names_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_driver_names
    ADD CONSTRAINT acc_driver_names_pkey PRIMARY KEY (steam_id);


--
-- Name: acc_hotlap_leaderboard acc_hotlap_leaderboard_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotlap_leaderboard
    ADD CONSTRAINT acc_hotlap_leaderboard_pkey PRIMARY KEY (track_key, car_model_id, steam_id, board_scope, season, is_wet);


--
-- Name: acc_hotlap_refresh_state acc_hotlap_refresh_state_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotlap_refresh_state
    ADD CONSTRAINT acc_hotlap_refresh_state_pkey PRIMARY KEY (id);


--
-- Name: acc_hotstint_leaderboard acc_hotstint_leaderboard_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotstint_leaderboard
    ADD CONSTRAINT acc_hotstint_leaderboard_pkey PRIMARY KEY (track_key, car_model_id, steam_id, board_scope, season, is_wet, qualifying);


--
-- Name: acc_lap_ledger_files acc_lap_ledger_files_file_key_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_lap_ledger_files
    ADD CONSTRAINT acc_lap_ledger_files_file_key_key UNIQUE (file_key);


--
-- Name: acc_lap_ledger_files acc_lap_ledger_files_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_lap_ledger_files
    ADD CONSTRAINT acc_lap_ledger_files_pkey PRIMARY KEY (id);


--
-- Name: acc_lap_ledger acc_lap_ledger_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_lap_ledger
    ADD CONSTRAINT acc_lap_ledger_pkey PRIMARY KEY (file_id, steam_id, car_model_id);


--
-- Name: acc_processed_sessions acc_processed_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_processed_sessions
    ADD CONSTRAINT acc_processed_sessions_pkey PRIMARY KEY (session_url);


--
-- Name: acc_qualifying_results acc_qualifying_results_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_qualifying_results
    ADD CONSTRAINT acc_qualifying_results_pkey PRIMARY KEY (file_id, "position");


--
-- Name: acc_race_sessions acc_race_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_race_sessions
    ADD CONSTRAINT acc_race_sessions_pkey PRIMARY KEY (session_key);


--
-- Name: acc_race_sessions_staging acc_race_sessions_staging_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_race_sessions_staging
    ADD CONSTRAINT acc_race_sessions_staging_pkey PRIMARY KEY (session_key);


--
-- Name: acc_tracks acc_tracks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_tracks
    ADD CONSTRAINT acc_tracks_pkey PRIMARY KEY (track_key);


--
-- Name: accsm_survey_manifest accsm_survey_manifest_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.accsm_survey_manifest
    ADD CONSTRAINT accsm_survey_manifest_pkey PRIMARY KEY (host, results_url);


--
-- Name: acevo_hotlap_cache acevo_hotlap_cache_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_hotlap_cache
    ADD CONSTRAINT acevo_hotlap_cache_pkey PRIMARY KEY (track_key);


--
-- Name: acevo_hotlap_cache_v2 acevo_hotlap_cache_v2_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_hotlap_cache_v2
    ADD CONSTRAINT acevo_hotlap_cache_v2_pkey PRIMARY KEY (layout_key);


--
-- Name: acevo_hotlap_refresh_state acevo_hotlap_refresh_state_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_hotlap_refresh_state
    ADD CONSTRAINT acevo_hotlap_refresh_state_pkey PRIMARY KEY (id);


--
-- Name: acevo_processed_sessions acevo_processed_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_processed_sessions
    ADD CONSTRAINT acevo_processed_sessions_pkey PRIMARY KEY (session_url);


--
-- Name: acevo_race_results_cache acevo_race_results_cache_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_race_results_cache
    ADD CONSTRAINT acevo_race_results_cache_pkey PRIMARY KEY (track_key, session_type);


--
-- Name: acevo_round_points_cache acevo_round_points_cache_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_round_points_cache
    ADD CONSTRAINT acevo_round_points_cache_pkey PRIMARY KEY (track_key);


--
-- Name: acevo_round_points_cache_v2 acevo_round_points_cache_v2_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_round_points_cache_v2
    ADD CONSTRAINT acevo_round_points_cache_v2_pkey PRIMARY KEY (layout_key);


--
-- Name: admin_permissions admin_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_permissions
    ADD CONSTRAINT admin_permissions_pkey PRIMARY KEY (user_id, permission);


--
-- Name: bop_config bop_config_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bop_config
    ADD CONSTRAINT bop_config_pkey PRIMARY KEY (id);


--
-- Name: bop_entries bop_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bop_entries
    ADD CONSTRAINT bop_entries_pkey PRIMARY KEY (track, car_model);


--
-- Name: bot_jobs bot_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.bot_jobs
    ADD CONSTRAINT bot_jobs_pkey PRIMARY KEY (id);


--
-- Name: calendar_events calendar_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_events
    ADD CONSTRAINT calendar_events_pkey PRIMARY KEY (id);


--
-- Name: calendar_events calendar_events_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.calendar_events
    ADD CONSTRAINT calendar_events_slug_key UNIQUE (slug);


--
-- Name: championship_accsm_targets championship_accsm_targets_emperor_championship_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_accsm_targets
    ADD CONSTRAINT championship_accsm_targets_emperor_championship_id_key UNIQUE (emperor_championship_id);


--
-- Name: championship_accsm_targets championship_accsm_targets_key_division_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_accsm_targets
    ADD CONSTRAINT championship_accsm_targets_key_division_unique UNIQUE NULLS NOT DISTINCT (registration_key, division_id);


--
-- Name: championship_division_nights championship_division_nights_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_division_nights
    ADD CONSTRAINT championship_division_nights_pkey PRIMARY KEY (championship_id, division_id);


--
-- Name: championship_presets championship_presets_name_unique; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_presets
    ADD CONSTRAINT championship_presets_name_unique UNIQUE (name);


--
-- Name: championship_presets championship_presets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_presets
    ADD CONSTRAINT championship_presets_pkey PRIMARY KEY (id);


--
-- Name: championship_round_division_times championship_round_division_times_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_round_division_times
    ADD CONSTRAINT championship_round_division_times_pkey PRIMARY KEY (championship_round_id, division_id);


--
-- Name: championship_rounds championship_rounds_championship_id_round_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_rounds
    ADD CONSTRAINT championship_rounds_championship_id_round_key UNIQUE (championship_id, round);


--
-- Name: championship_rounds championship_rounds_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_rounds
    ADD CONSTRAINT championship_rounds_pkey PRIMARY KEY (id);


--
-- Name: championships championships_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championships
    ADD CONSTRAINT championships_pkey PRIMARY KEY (id);


--
-- Name: championships championships_slug_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championships
    ADD CONSTRAINT championships_slug_key UNIQUE (slug);


--
-- Name: classification classification_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.classification
    ADD CONSTRAINT classification_pkey PRIMARY KEY (id);


--
-- Name: classification classification_series_season_discord_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.classification
    ADD CONSTRAINT classification_series_season_discord_id_key UNIQUE (series, season, discord_id);


--
-- Name: divisions divisions_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.divisions
    ADD CONSTRAINT divisions_name_key UNIQUE (name);


--
-- Name: divisions divisions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.divisions
    ADD CONSTRAINT divisions_pkey PRIMARY KEY (id);


--
-- Name: driver_ratings driver_ratings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.driver_ratings
    ADD CONSTRAINT driver_ratings_pkey PRIMARY KEY (player_id, engine);


--
-- Name: drivers drivers_discord_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_discord_id_key UNIQUE (discord_id);


--
-- Name: drivers drivers_driver_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_driver_number_key UNIQUE (driver_number);


--
-- Name: drivers drivers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_pkey PRIMARY KEY (id);


--
-- Name: drivers drivers_simgrid_driver_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_simgrid_driver_id_key UNIQUE (simgrid_driver_id);


--
-- Name: drivers drivers_steam_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_steam_id_key UNIQUE (steam_id);


--
-- Name: host_metrics host_metrics_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.host_metrics
    ADD CONSTRAINT host_metrics_pkey PRIMARY KEY (host);


--
-- Name: orientation orientation_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orientation
    ADD CONSTRAINT orientation_pkey PRIMARY KEY (steam_id);


--
-- Name: prequal_events prequal_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prequal_events
    ADD CONSTRAINT prequal_events_pkey PRIMARY KEY (id);


--
-- Name: prequal_laps prequal_laps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prequal_laps
    ADD CONSTRAINT prequal_laps_pkey PRIMARY KEY (event_id, file_key, lap_index);


--
-- Name: ref_times ref_times_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ref_times
    ADD CONSTRAINT ref_times_pkey PRIMARY KEY (track, season, engine);


--
-- Name: registration_drivers registration_drivers_one_claim_per_event; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registration_drivers
    ADD CONSTRAINT registration_drivers_one_claim_per_event UNIQUE (driver_id, championship_key, season);


--
-- Name: registration_drivers registration_drivers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registration_drivers
    ADD CONSTRAINT registration_drivers_pkey PRIMARY KEY (registration_id, driver_id);


--
-- Name: registrations registrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registrations
    ADD CONSTRAINT registrations_pkey PRIMARY KEY (id);


--
-- Name: server_status server_status_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.server_status
    ADD CONSTRAINT server_status_pkey PRIMARY KEY (server_key);


--
-- Name: settings settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.settings
    ADD CONSTRAINT settings_pkey PRIMARY KEY (key);


--
-- Name: srating_history srating_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.srating_history
    ADD CONSTRAINT srating_history_pkey PRIMARY KEY (id);


--
-- Name: srating_history srating_history_series_season_event_player_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.srating_history
    ADD CONSTRAINT srating_history_series_season_event_player_id_key UNIQUE (series, season, event, player_id);


--
-- Name: srating_settings srating_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.srating_settings
    ADD CONSTRAINT srating_settings_pkey PRIMARY KEY (key);


--
-- Name: standings standings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.standings
    ADD CONSTRAINT standings_pkey PRIMARY KEY (standings_key);


--
-- Name: stream_booth stream_booth_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stream_booth
    ADD CONSTRAINT stream_booth_pkey PRIMARY KEY (channel_id);


--
-- Name: stw_accsm_sync stw_accsm_sync_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_accsm_sync
    ADD CONSTRAINT stw_accsm_sync_pkey PRIMARY KEY (round_id);


--
-- Name: stw_codes stw_codes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_codes
    ADD CONSTRAINT stw_codes_pkey PRIMARY KEY (code);


--
-- Name: stw_driver_season stw_driver_season_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_driver_season
    ADD CONSTRAINT stw_driver_season_pkey PRIMARY KEY (driver_id, series, season);


--
-- Name: stw_ledger stw_ledger_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ledger
    ADD CONSTRAINT stw_ledger_pkey PRIMARY KEY (driver_id, series, season, round);


--
-- Name: stw_media stw_media_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_media
    ADD CONSTRAINT stw_media_pkey PRIMARY KEY (id);


--
-- Name: stw_messages stw_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_messages
    ADD CONSTRAINT stw_messages_pkey PRIMARY KEY (id);


--
-- Name: stw_messages stw_messages_slot_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_messages
    ADD CONSTRAINT stw_messages_slot_key UNIQUE (kind, series, season, round, division, part);


--
-- Name: stw_obligations stw_obligations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_obligations
    ADD CONSTRAINT stw_obligations_pkey PRIMARY KEY (id);


--
-- Name: stw_rounds stw_rounds_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_rounds
    ADD CONSTRAINT stw_rounds_pkey PRIMARY KEY (id);


--
-- Name: stw_rounds stw_rounds_series_season_round_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_rounds
    ADD CONSTRAINT stw_rounds_series_season_round_key UNIQUE (series, season, round);


--
-- Name: stw_routine_comments stw_routine_comments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_routine_comments
    ADD CONSTRAINT stw_routine_comments_pkey PRIMARY KEY (id);


--
-- Name: stw_settings stw_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_settings
    ADD CONSTRAINT stw_settings_pkey PRIMARY KEY (key);


--
-- Name: stw_stewards stw_stewards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_stewards
    ADD CONSTRAINT stw_stewards_pkey PRIMARY KEY (driver_id);


--
-- Name: stw_ticket_comments stw_ticket_comments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_comments
    ADD CONSTRAINT stw_ticket_comments_pkey PRIMARY KEY (id);


--
-- Name: stw_ticket_votes stw_ticket_votes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_votes
    ADD CONSTRAINT stw_ticket_votes_pkey PRIMARY KEY (id);


--
-- Name: stw_tickets stw_tickets_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_pkey PRIMARY KEY (id);


--
-- Name: stw_tickets stw_tickets_round_id_ref_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_round_id_ref_key UNIQUE (round_id, ref);


--
-- Name: team_members team_members_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_members
    ADD CONSTRAINT team_members_pkey PRIMARY KEY (team_id, driver_id);


--
-- Name: team_registration_drivers team_registration_drivers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registration_drivers
    ADD CONSTRAINT team_registration_drivers_pkey PRIMARY KEY (registration_id, driver_id);


--
-- Name: team_registrations team_registrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registrations
    ADD CONSTRAINT team_registrations_pkey PRIMARY KEY (id);


--
-- Name: teams teams_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT teams_pkey PRIMARY KEY (id);


--
-- Name: track_layouts track_layouts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.track_layouts
    ADD CONSTRAINT track_layouts_pkey PRIMARY KEY (layout_key);


--
-- Name: tracks tracks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.tracks
    ADD CONSTRAINT tracks_pkey PRIMARY KEY (base_track_key);


--
-- Name: wrapped_cards wrapped_cards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_cards
    ADD CONSTRAINT wrapped_cards_pkey PRIMARY KEY (season, steam_id);


--
-- Name: wrapped_cards wrapped_cards_share_token_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_cards
    ADD CONSTRAINT wrapped_cards_share_token_key UNIQUE (share_token);


--
-- Name: wrapped_seasons wrapped_seasons_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_seasons
    ADD CONSTRAINT wrapped_seasons_pkey PRIMARY KEY (season);


--
-- Name: wrapped_views wrapped_views_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_views
    ADD CONSTRAINT wrapped_views_pkey PRIMARY KEY (driver_id, season);


--
-- Name: acc_hotlap_board_lap_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotlap_board_lap_idx ON public.acc_hotlap_leaderboard USING btree (track_key, board_scope, season, best_lap_ms);


--
-- Name: acc_hotlap_board_updated_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotlap_board_updated_idx ON public.acc_hotlap_leaderboard USING btree (track_key, board_scope, season, updated_at DESC);


--
-- Name: acc_hotlap_leaderboard_track_car_rank_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotlap_leaderboard_track_car_rank_idx ON public.acc_hotlap_leaderboard USING btree (track_key, car_model_id, best_lap_ms);


--
-- Name: acc_hotlap_scope_season_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotlap_scope_season_idx ON public.acc_hotlap_leaderboard USING btree (board_scope, season);


--
-- Name: acc_hotstint_board_class_rank_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotstint_board_class_rank_idx ON public.acc_hotstint_leaderboard USING btree (board_scope, season, is_wet, qualifying, track_key, car_group, best_stint_ms);


--
-- Name: acc_hotstint_board_updated_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotstint_board_updated_idx ON public.acc_hotstint_leaderboard USING btree (track_key, board_scope, qualifying, season, updated_at DESC);


--
-- Name: acc_hotstint_track_car_rank_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_hotstint_track_car_rank_idx ON public.acc_hotstint_leaderboard USING btree (track_key, car_model_id, best_stint_ms);


--
-- Name: acc_lap_ledger_files_session_at_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_lap_ledger_files_session_at_idx ON public.acc_lap_ledger_files USING btree (session_at);


--
-- Name: acc_race_sessions_event_key_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_race_sessions_event_key_idx ON public.acc_race_sessions USING btree (event_key, session_type);


--
-- Name: acc_race_sessions_session_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_race_sessions_session_date_idx ON public.acc_race_sessions USING btree (session_date DESC);


--
-- Name: acc_race_sessions_staging_event_key_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_race_sessions_staging_event_key_idx ON public.acc_race_sessions_staging USING btree (event_key, session_type);


--
-- Name: acc_race_sessions_staging_session_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX acc_race_sessions_staging_session_date_idx ON public.acc_race_sessions_staging USING btree (session_date DESC);


--
-- Name: bot_jobs_bop_push_pending_dedup; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX bot_jobs_bop_push_pending_dedup ON public.bot_jobs USING btree (type) WHERE ((type = 'bop_push'::text) AND (status = 'pending'::text));


--
-- Name: bot_jobs_entrylist_push_pending_dedup; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX bot_jobs_entrylist_push_pending_dedup ON public.bot_jobs USING btree (((payload ->> 'championship_key'::text))) WHERE ((type = 'entrylist_push'::text) AND (status = 'pending'::text));


--
-- Name: bot_jobs_pending; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX bot_jobs_pending ON public.bot_jobs USING btree (created_at) WHERE (status = 'pending'::text);


--
-- Name: bot_jobs_profile_sync_pending_dedup; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX bot_jobs_profile_sync_pending_dedup ON public.bot_jobs USING btree (((payload ->> 'discord_id'::text))) WHERE ((type = 'profile_sync'::text) AND (status = 'pending'::text));


--
-- Name: championship_rounds_championship_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX championship_rounds_championship_id_idx ON public.championship_rounds USING btree (championship_id);


--
-- Name: championships_registration_key_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX championships_registration_key_unique ON public.championships USING btree (registration_key);


--
-- Name: classification_season_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX classification_season_idx ON public.classification USING btree (series, season);


--
-- Name: driver_car_laps_pk_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX driver_car_laps_pk_idx ON public.driver_car_laps USING btree (steam_id, car_model_id);


--
-- Name: driver_lap_totals_rank_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX driver_lap_totals_rank_idx ON public.driver_lap_totals USING btree (laps_rank);


--
-- Name: driver_lap_totals_steam_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX driver_lap_totals_steam_id_idx ON public.driver_lap_totals USING btree (steam_id);


--
-- Name: driver_pole_stats_pk_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX driver_pole_stats_pk_idx ON public.driver_pole_stats USING btree (player_id);


--
-- Name: driver_race_stats_pk_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX driver_race_stats_pk_idx ON public.driver_race_stats USING btree (player_id, series);


--
-- Name: driver_ratings_driver_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX driver_ratings_driver_id_idx ON public.driver_ratings USING btree (driver_id);


--
-- Name: drivers_one_champion; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX drivers_one_champion ON public.drivers USING btree (is_champion) WHERE is_champion;


--
-- Name: drivers_reserved_number_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX drivers_reserved_number_key ON public.drivers USING btree (reserved_number) WHERE (reserved_number IS NOT NULL);


--
-- Name: drivers_source_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX drivers_source_id_idx ON public.drivers USING btree (source_id);


--
-- Name: drivers_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX drivers_user_id_idx ON public.drivers USING btree (user_id);


--
-- Name: orientation_discord_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX orientation_discord_idx ON public.orientation USING btree (discord_id);


--
-- Name: orientation_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX orientation_status_idx ON public.orientation USING btree (status);


--
-- Name: prequal_laps_event_driver_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX prequal_laps_event_driver_idx ON public.prequal_laps USING btree (event_id, steam_id, car_model_id, lap_ms);


--
-- Name: race_participation_file_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX race_participation_file_idx ON public.race_participation USING btree (file_id);


--
-- Name: race_participation_player_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX race_participation_player_idx ON public.race_participation USING btree (player_id);


--
-- Name: race_participation_srating_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX race_participation_srating_idx ON public.race_participation USING btree (srating_id);


--
-- Name: registration_drivers_championship_season_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX registration_drivers_championship_season_idx ON public.registration_drivers USING btree (championship_key, season);


--
-- Name: registrations_champ; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX registrations_champ ON public.registrations USING btree (championship_key, season);


--
-- Name: registrations_champ_season_status_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX registrations_champ_season_status_idx ON public.registrations USING btree (championship_key, season, status);


--
-- Name: registrations_waitlist_order_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX registrations_waitlist_order_idx ON public.registrations USING btree (championship_key, season, waitlist_position) WHERE (status = 'waitlisted'::text);


--
-- Name: site_car_laps_pk_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX site_car_laps_pk_idx ON public.site_car_laps USING btree (car_model_id);


--
-- Name: site_track_laps_pk_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX site_track_laps_pk_idx ON public.site_track_laps USING btree (track_key);


--
-- Name: sra_stats_global_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX sra_stats_global_id_idx ON public.sra_stats_global USING btree (id);


--
-- Name: srating_history_driver_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX srating_history_driver_idx ON public.srating_history USING btree (driver_id);


--
-- Name: srating_history_excluded_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX srating_history_excluded_idx ON public.srating_history USING btree (excluded) WHERE excluded;


--
-- Name: srating_history_player_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX srating_history_player_idx ON public.srating_history USING btree (player_id);


--
-- Name: srating_history_season_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX srating_history_season_idx ON public.srating_history USING btree (series, season, event);


--
-- Name: stw_media_ticket_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_media_ticket_idx ON public.stw_media USING btree (ticket_id);


--
-- Name: stw_messages_round_wide_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX stw_messages_round_wide_idx ON public.stw_messages USING btree (kind, series, season, round, part) WHERE (division IS NULL);


--
-- Name: stw_obligations_once_per_season_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX stw_obligations_once_per_season_idx ON public.stw_obligations USING btree (driver_id, series, season, kind) WHERE (kind = ANY (ARRAY['q_ban_seasonal'::text, 'pit_start'::text, 'race_ban'::text, 'season_ban'::text]));


--
-- Name: stw_obligations_open_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_obligations_open_idx ON public.stw_obligations USING btree (series, season, driver_id) WHERE (discharged_reason IS NULL);


--
-- Name: stw_routine_comments_active_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_routine_comments_active_idx ON public.stw_routine_comments USING btree (is_active, sort_order);


--
-- Name: stw_ticket_comments_ticket_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_ticket_comments_ticket_idx ON public.stw_ticket_comments USING btree (ticket_id, created_at);


--
-- Name: stw_ticket_votes_one_per_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX stw_ticket_votes_one_per_code ON public.stw_ticket_votes USING btree (ticket_id, voter_id, phase, code) NULLS NOT DISTINCT;


--
-- Name: stw_ticket_votes_ticket_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_ticket_votes_ticket_idx ON public.stw_ticket_votes USING btree (ticket_id);


--
-- Name: stw_tickets_needs_more_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_tickets_needs_more_idx ON public.stw_tickets USING btree (round_id) WHERE (flag = 'needs_more'::text);


--
-- Name: stw_tickets_offender_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_tickets_offender_idx ON public.stw_tickets USING btree (offender_id);


--
-- Name: stw_tickets_reporter_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_tickets_reporter_idx ON public.stw_tickets USING btree (reporter_id);


--
-- Name: stw_tickets_round_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_tickets_round_idx ON public.stw_tickets USING btree (round_id);


--
-- Name: stw_tickets_thread_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX stw_tickets_thread_idx ON public.stw_tickets USING btree (thread_id);


--
-- Name: team_reg_name_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX team_reg_name_unique ON public.team_registrations USING btree (championship_key, season, lower(team_name));


--
-- Name: teams_name_unique; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX teams_name_unique ON public.teams USING btree (series, season, lower(name));


--
-- Name: track_layouts_base_track_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX track_layouts_base_track_idx ON public.track_layouts USING btree (base_track_key);


--
-- Name: track_layouts_game_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX track_layouts_game_idx ON public.track_layouts USING btree (game);


--
-- Name: wrapped_cards_driver_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX wrapped_cards_driver_idx ON public.wrapped_cards USING btree (driver_id);


--
-- Name: acc_race_sessions acc_race_sessions_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER acc_race_sessions_set_updated_at BEFORE UPDATE ON public.acc_race_sessions FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: acc_race_sessions_staging acc_race_sessions_staging_set_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER acc_race_sessions_staging_set_updated_at BEFORE UPDATE ON public.acc_race_sessions_staging FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: championship_accsm_targets championship_accsm_targets_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER championship_accsm_targets_updated_at BEFORE UPDATE ON public.championship_accsm_targets FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: championship_division_nights championship_division_nights_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER championship_division_nights_updated_at BEFORE UPDATE ON public.championship_division_nights FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: championship_presets championship_presets_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER championship_presets_updated_at BEFORE UPDATE ON public.championship_presets FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: championship_round_division_times championship_round_division_times_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER championship_round_division_times_updated_at BEFORE UPDATE ON public.championship_round_division_times FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: championships championships_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER championships_updated_at BEFORE UPDATE ON public.championships FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: drivers drivers_champion_number_swap; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER drivers_champion_number_swap BEFORE UPDATE OF is_champion ON public.drivers FOR EACH ROW WHEN ((old.is_champion IS DISTINCT FROM new.is_champion)) EXECUTE FUNCTION public.drivers_champion_number_swap();


--
-- Name: drivers drivers_guard_reserved_number; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER drivers_guard_reserved_number BEFORE INSERT OR UPDATE OF driver_number ON public.drivers FOR EACH ROW EXECUTE FUNCTION public.drivers_guard_reserved_number();


--
-- Name: drivers drivers_sync_driver_category; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER drivers_sync_driver_category AFTER UPDATE OF tier ON public.drivers FOR EACH ROW WHEN ((old.tier IS DISTINCT FROM new.tier)) EXECUTE FUNCTION public.sync_driver_category_on_tier_change();


--
-- Name: drivers drivers_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER drivers_updated_at BEFORE UPDATE ON public.drivers FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: registration_drivers registration_drivers_derive_category; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registration_drivers_derive_category BEFORE INSERT ON public.registration_drivers FOR EACH ROW EXECUTE FUNCTION public.registration_drivers_derive_category();


--
-- Name: registration_drivers registration_drivers_entrylist_push_delete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registration_drivers_entrylist_push_delete AFTER DELETE ON public.registration_drivers REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registration_drivers registration_drivers_entrylist_push_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registration_drivers_entrylist_push_insert AFTER INSERT ON public.registration_drivers REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registration_drivers registration_drivers_entrylist_push_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registration_drivers_entrylist_push_update AFTER UPDATE ON public.registration_drivers REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registration_drivers registration_drivers_set_event_key; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registration_drivers_set_event_key BEFORE INSERT OR UPDATE OF registration_id ON public.registration_drivers FOR EACH ROW EXECUTE FUNCTION public.registration_drivers_set_event_key();


--
-- Name: registrations registrations_entrylist_push_delete; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registrations_entrylist_push_delete AFTER DELETE ON public.registrations REFERENCING OLD TABLE AS old_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registrations registrations_entrylist_push_insert; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registrations_entrylist_push_insert AFTER INSERT ON public.registrations REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registrations registrations_entrylist_push_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registrations_entrylist_push_update AFTER UPDATE ON public.registrations REFERENCING OLD TABLE AS old_rows NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION public.registrations_enqueue_entrylist_push();


--
-- Name: registrations registrations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER registrations_updated_at BEFORE UPDATE ON public.registrations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: settings settings_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER settings_updated_at BEFORE UPDATE ON public.settings FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: stw_driver_season stw_driver_season_stamp; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_driver_season_stamp BEFORE INSERT OR UPDATE ON public.stw_driver_season FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_driver_season();


--
-- Name: stw_tickets stw_guard_account_edit; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_guard_account_edit BEFORE UPDATE OF content ON public.stw_tickets FOR EACH ROW EXECUTE FUNCTION public.stw_guard_account_edit();


--
-- Name: stw_settings stw_settings_stamp; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_settings_stamp BEFORE UPDATE ON public.stw_settings FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_setting();


--
-- Name: stw_tickets stw_stamp_appeal_filed; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_stamp_appeal_filed BEFORE UPDATE ON public.stw_tickets FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_appeal_filed();


--
-- Name: stw_ticket_comments stw_ticket_comments_stamp; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_ticket_comments_stamp BEFORE INSERT OR UPDATE ON public.stw_ticket_comments FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_comment();


--
-- Name: stw_ticket_votes stw_ticket_votes_stamp; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_ticket_votes_stamp BEFORE INSERT OR UPDATE ON public.stw_ticket_votes FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_vote();


--
-- Name: stw_tickets stw_tickets_stamp_decider; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER stw_tickets_stamp_decider BEFORE UPDATE ON public.stw_tickets FOR EACH ROW EXECUTE FUNCTION public.stw_stamp_decider();


--
-- Name: team_registrations team_registrations_updated_at; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER team_registrations_updated_at BEFORE UPDATE ON public.team_registrations FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();


--
-- Name: teams teams_entrylist_push_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER teams_entrylist_push_update AFTER UPDATE ON public.teams REFERENCING NEW TABLE AS new_rows FOR EACH STATEMENT EXECUTE FUNCTION public.teams_enqueue_entrylist_push();


--
-- Name: drivers trg_bump_registrations_on_driver_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_bump_registrations_on_driver_update AFTER UPDATE ON public.drivers FOR EACH ROW EXECUTE FUNCTION public.bump_registrations_on_driver_update();


--
-- Name: acc_hotlap_leaderboard acc_hotlap_leaderboard_car_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotlap_leaderboard
    ADD CONSTRAINT acc_hotlap_leaderboard_car_fk FOREIGN KEY (car_model_id) REFERENCES public.acc_cars(car_model_id);


--
-- Name: acc_hotlap_leaderboard acc_hotlap_leaderboard_track_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotlap_leaderboard
    ADD CONSTRAINT acc_hotlap_leaderboard_track_key_fkey FOREIGN KEY (track_key) REFERENCES public.acc_tracks(track_key);


--
-- Name: acc_hotstint_leaderboard acc_hotstint_leaderboard_car_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_hotstint_leaderboard
    ADD CONSTRAINT acc_hotstint_leaderboard_car_fk FOREIGN KEY (car_model_id) REFERENCES public.acc_cars(car_model_id);


--
-- Name: acc_lap_ledger acc_lap_ledger_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_lap_ledger
    ADD CONSTRAINT acc_lap_ledger_file_id_fkey FOREIGN KEY (file_id) REFERENCES public.acc_lap_ledger_files(id) ON DELETE CASCADE;


--
-- Name: acc_qualifying_results acc_qualifying_results_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_qualifying_results
    ADD CONSTRAINT acc_qualifying_results_file_id_fkey FOREIGN KEY (file_id) REFERENCES public.acc_lap_ledger_files(id) ON DELETE CASCADE;


--
-- Name: acc_race_sessions_staging acc_race_sessions_staging_track_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_race_sessions_staging
    ADD CONSTRAINT acc_race_sessions_staging_track_key_fkey FOREIGN KEY (track_key) REFERENCES public.acc_tracks(track_key);


--
-- Name: acc_race_sessions acc_race_sessions_track_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acc_race_sessions
    ADD CONSTRAINT acc_race_sessions_track_key_fkey FOREIGN KEY (track_key) REFERENCES public.acc_tracks(track_key);


--
-- Name: acevo_hotlap_cache_v2 acevo_hotlap_cache_v2_layout_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_hotlap_cache_v2
    ADD CONSTRAINT acevo_hotlap_cache_v2_layout_key_fkey FOREIGN KEY (layout_key) REFERENCES public.track_layouts(layout_key);


--
-- Name: acevo_round_points_cache_v2 acevo_round_points_cache_v2_layout_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.acevo_round_points_cache_v2
    ADD CONSTRAINT acevo_round_points_cache_v2_layout_key_fkey FOREIGN KEY (layout_key) REFERENCES public.track_layouts(layout_key);


--
-- Name: admin_permissions admin_permissions_granted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_permissions
    ADD CONSTRAINT admin_permissions_granted_by_fkey FOREIGN KEY (granted_by) REFERENCES auth.users(id);


--
-- Name: admin_permissions admin_permissions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.admin_permissions
    ADD CONSTRAINT admin_permissions_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: championship_accsm_targets championship_accsm_targets_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_accsm_targets
    ADD CONSTRAINT championship_accsm_targets_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: championship_accsm_targets championship_accsm_targets_registration_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_accsm_targets
    ADD CONSTRAINT championship_accsm_targets_registration_key_fkey FOREIGN KEY (registration_key) REFERENCES public.championships(registration_key) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: championship_division_nights championship_division_nights_championship_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_division_nights
    ADD CONSTRAINT championship_division_nights_championship_id_fkey FOREIGN KEY (championship_id) REFERENCES public.championships(id) ON DELETE CASCADE;


--
-- Name: championship_division_nights championship_division_nights_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_division_nights
    ADD CONSTRAINT championship_division_nights_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: championship_round_division_times championship_round_division_times_championship_round_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_round_division_times
    ADD CONSTRAINT championship_round_division_times_championship_round_id_fkey FOREIGN KEY (championship_round_id) REFERENCES public.championship_rounds(id) ON DELETE CASCADE;


--
-- Name: championship_round_division_times championship_round_division_times_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_round_division_times
    ADD CONSTRAINT championship_round_division_times_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: championship_rounds championship_rounds_championship_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.championship_rounds
    ADD CONSTRAINT championship_rounds_championship_id_fkey FOREIGN KEY (championship_id) REFERENCES public.championships(id) ON DELETE CASCADE;


--
-- Name: driver_ratings driver_ratings_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.driver_ratings
    ADD CONSTRAINT driver_ratings_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: drivers drivers_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: drivers drivers_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drivers
    ADD CONSTRAINT drivers_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: orientation orientation_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.orientation
    ADD CONSTRAINT orientation_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: prequal_events prequal_events_championship_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prequal_events
    ADD CONSTRAINT prequal_events_championship_id_fkey FOREIGN KEY (championship_id) REFERENCES public.championships(id) ON DELETE CASCADE;


--
-- Name: prequal_laps prequal_laps_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.prequal_laps
    ADD CONSTRAINT prequal_laps_event_id_fkey FOREIGN KEY (event_id) REFERENCES public.prequal_events(id) ON DELETE CASCADE;


--
-- Name: registration_drivers registration_drivers_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registration_drivers
    ADD CONSTRAINT registration_drivers_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: registration_drivers registration_drivers_registration_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registration_drivers
    ADD CONSTRAINT registration_drivers_registration_id_fkey FOREIGN KEY (registration_id) REFERENCES public.registrations(id) ON DELETE CASCADE;


--
-- Name: registrations registrations_car_model_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registrations
    ADD CONSTRAINT registrations_car_model_id_fkey FOREIGN KEY (car_model_id) REFERENCES public.acc_cars(car_model_id);


--
-- Name: registrations registrations_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registrations
    ADD CONSTRAINT registrations_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: registrations registrations_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.registrations
    ADD CONSTRAINT registrations_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id);


--
-- Name: srating_history srating_history_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.srating_history
    ADD CONSTRAINT srating_history_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: stw_accsm_sync stw_accsm_sync_requested_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_accsm_sync
    ADD CONSTRAINT stw_accsm_sync_requested_by_fkey FOREIGN KEY (requested_by) REFERENCES public.drivers(id);


--
-- Name: stw_accsm_sync stw_accsm_sync_round_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_accsm_sync
    ADD CONSTRAINT stw_accsm_sync_round_id_fkey FOREIGN KEY (round_id) REFERENCES public.stw_rounds(id) ON DELETE CASCADE;


--
-- Name: stw_codes stw_codes_downgrade_of_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_codes
    ADD CONSTRAINT stw_codes_downgrade_of_fkey FOREIGN KEY (downgrade_of) REFERENCES public.stw_codes(code);


--
-- Name: stw_codes stw_codes_escalates_to_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_codes
    ADD CONSTRAINT stw_codes_escalates_to_fkey FOREIGN KEY (escalates_to) REFERENCES public.stw_codes(code);


--
-- Name: stw_driver_season stw_driver_season_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_driver_season
    ADD CONSTRAINT stw_driver_season_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: stw_driver_season stw_driver_season_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_driver_season
    ADD CONSTRAINT stw_driver_season_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.drivers(id);


--
-- Name: stw_ledger stw_ledger_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ledger
    ADD CONSTRAINT stw_ledger_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: stw_media stw_media_posted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_media
    ADD CONSTRAINT stw_media_posted_by_fkey FOREIGN KEY (posted_by) REFERENCES public.drivers(id);


--
-- Name: stw_media stw_media_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_media
    ADD CONSTRAINT stw_media_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.stw_tickets(id) ON DELETE CASCADE;


--
-- Name: stw_obligations stw_obligations_discharged_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_obligations
    ADD CONSTRAINT stw_obligations_discharged_by_fkey FOREIGN KEY (discharged_by) REFERENCES public.drivers(id);


--
-- Name: stw_obligations stw_obligations_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_obligations
    ADD CONSTRAINT stw_obligations_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: stw_obligations stw_obligations_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_obligations
    ADD CONSTRAINT stw_obligations_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.stw_tickets(id);


--
-- Name: stw_settings stw_settings_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_settings
    ADD CONSTRAINT stw_settings_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.drivers(id);


--
-- Name: stw_stewards stw_stewards_added_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_stewards
    ADD CONSTRAINT stw_stewards_added_by_fkey FOREIGN KEY (added_by) REFERENCES public.drivers(id);


--
-- Name: stw_stewards stw_stewards_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_stewards
    ADD CONSTRAINT stw_stewards_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: stw_ticket_comments stw_ticket_comments_author_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_comments
    ADD CONSTRAINT stw_ticket_comments_author_id_fkey FOREIGN KEY (author_id) REFERENCES public.drivers(id);


--
-- Name: stw_ticket_comments stw_ticket_comments_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_comments
    ADD CONSTRAINT stw_ticket_comments_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.stw_tickets(id) ON DELETE CASCADE;


--
-- Name: stw_ticket_votes stw_ticket_votes_code_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_votes
    ADD CONSTRAINT stw_ticket_votes_code_fkey FOREIGN KEY (code) REFERENCES public.stw_codes(code);


--
-- Name: stw_ticket_votes stw_ticket_votes_entered_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_votes
    ADD CONSTRAINT stw_ticket_votes_entered_by_fkey FOREIGN KEY (entered_by) REFERENCES public.drivers(id);


--
-- Name: stw_ticket_votes stw_ticket_votes_ticket_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_votes
    ADD CONSTRAINT stw_ticket_votes_ticket_id_fkey FOREIGN KEY (ticket_id) REFERENCES public.stw_tickets(id) ON DELETE CASCADE;


--
-- Name: stw_ticket_votes stw_ticket_votes_voter_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_ticket_votes
    ADD CONSTRAINT stw_ticket_votes_voter_id_fkey FOREIGN KEY (voter_id) REFERENCES public.drivers(id);


--
-- Name: stw_tickets stw_tickets_appeal_code_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_appeal_code_fkey FOREIGN KEY (appeal_code) REFERENCES public.stw_codes(code);


--
-- Name: stw_tickets stw_tickets_appeal_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_appeal_decided_by_fkey FOREIGN KEY (appeal_decided_by) REFERENCES public.drivers(id);


--
-- Name: stw_tickets stw_tickets_code_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_code_fkey FOREIGN KEY (code) REFERENCES public.stw_codes(code);


--
-- Name: stw_tickets stw_tickets_decided_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_decided_by_fkey FOREIGN KEY (decided_by) REFERENCES public.drivers(id);


--
-- Name: stw_tickets stw_tickets_offender_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_offender_id_fkey FOREIGN KEY (offender_id) REFERENCES public.drivers(id);


--
-- Name: stw_tickets stw_tickets_reporter_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_reporter_id_fkey FOREIGN KEY (reporter_id) REFERENCES public.drivers(id);


--
-- Name: stw_tickets stw_tickets_round_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_round_id_fkey FOREIGN KEY (round_id) REFERENCES public.stw_rounds(id) ON DELETE CASCADE;


--
-- Name: stw_tickets stw_tickets_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.stw_tickets
    ADD CONSTRAINT stw_tickets_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES public.drivers(id);


--
-- Name: team_members team_members_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_members
    ADD CONSTRAINT team_members_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: team_members team_members_team_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_members
    ADD CONSTRAINT team_members_team_id_fkey FOREIGN KEY (team_id) REFERENCES public.teams(id) ON DELETE CASCADE;


--
-- Name: team_registrations team_reg_car_fk; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registrations
    ADD CONSTRAINT team_reg_car_fk FOREIGN KEY (car_model_id) REFERENCES public.acc_cars(car_model_id);


--
-- Name: team_registration_drivers team_registration_drivers_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registration_drivers
    ADD CONSTRAINT team_registration_drivers_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id);


--
-- Name: team_registration_drivers team_registration_drivers_registration_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registration_drivers
    ADD CONSTRAINT team_registration_drivers_registration_id_fkey FOREIGN KEY (registration_id) REFERENCES public.team_registrations(id) ON DELETE CASCADE;


--
-- Name: team_registrations team_registrations_division_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.team_registrations
    ADD CONSTRAINT team_registrations_division_id_fkey FOREIGN KEY (division_id) REFERENCES public.divisions(id);


--
-- Name: track_layouts track_layouts_base_track_key_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.track_layouts
    ADD CONSTRAINT track_layouts_base_track_key_fkey FOREIGN KEY (base_track_key) REFERENCES public.tracks(base_track_key);


--
-- Name: wrapped_cards wrapped_cards_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_cards
    ADD CONSTRAINT wrapped_cards_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id) ON DELETE SET NULL;


--
-- Name: wrapped_views wrapped_views_driver_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.wrapped_views
    ADD CONSTRAINT wrapped_views_driver_id_fkey FOREIGN KEY (driver_id) REFERENCES public.drivers(id) ON DELETE CASCADE;


--
-- Name: acc_cars; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_cars ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_driver_names; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_driver_names ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_hotlap_leaderboard; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_hotlap_leaderboard ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_hotlap_leaderboard acc_hotlap_leaderboard_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acc_hotlap_leaderboard_select_all ON public.acc_hotlap_leaderboard FOR SELECT USING (true);


--
-- Name: acc_hotlap_refresh_state; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_hotlap_refresh_state ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_hotstint_leaderboard; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_hotstint_leaderboard ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_lap_ledger; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_lap_ledger ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_lap_ledger_files; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_lap_ledger_files ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_processed_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_processed_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_qualifying_results; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_qualifying_results ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_race_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_race_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_race_sessions acc_race_sessions_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acc_race_sessions_select_all ON public.acc_race_sessions FOR SELECT USING (true);


--
-- Name: acc_race_sessions_staging; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_race_sessions_staging ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_race_sessions_staging acc_race_sessions_staging_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acc_race_sessions_staging_select_all ON public.acc_race_sessions_staging FOR SELECT USING (true);


--
-- Name: acc_tracks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acc_tracks ENABLE ROW LEVEL SECURITY;

--
-- Name: acc_tracks acc_tracks_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acc_tracks_select_all ON public.acc_tracks FOR SELECT USING (true);


--
-- Name: accsm_survey_manifest; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.accsm_survey_manifest ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_hotlap_cache; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_hotlap_cache ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_hotlap_cache_v2; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_hotlap_cache_v2 ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_hotlap_cache_v2 acevo_hotlap_cache_v2_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acevo_hotlap_cache_v2_select_all ON public.acevo_hotlap_cache_v2 FOR SELECT USING (true);


--
-- Name: acevo_hotlap_refresh_state; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_hotlap_refresh_state ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_processed_sessions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_processed_sessions ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_race_results_cache; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_race_results_cache ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_round_points_cache; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_round_points_cache ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_round_points_cache_v2; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.acevo_round_points_cache_v2 ENABLE ROW LEVEL SECURITY;

--
-- Name: acevo_round_points_cache_v2 acevo_round_points_cache_v2_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY acevo_round_points_cache_v2_select_all ON public.acevo_round_points_cache_v2 FOR SELECT USING (true);


--
-- Name: admin_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.admin_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: bop_config; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bop_config ENABLE ROW LEVEL SECURITY;

--
-- Name: bop_config bop_config_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bop_config_write ON public.bop_config USING (public.has_admin_permission('bop'::text)) WITH CHECK (public.has_admin_permission('bop'::text));


--
-- Name: bop_entries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bop_entries ENABLE ROW LEVEL SECURITY;

--
-- Name: bop_entries bop_entries_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY bop_entries_write ON public.bop_entries USING (public.has_admin_permission('bop'::text)) WITH CHECK (public.has_admin_permission('bop'::text));


--
-- Name: bot_jobs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.bot_jobs ENABLE ROW LEVEL SECURITY;

--
-- Name: calendar_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.calendar_events ENABLE ROW LEVEL SECURITY;

--
-- Name: calendar_events calendar_events_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY calendar_events_select_all ON public.calendar_events FOR SELECT USING (true);


--
-- Name: championship_accsm_targets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championship_accsm_targets ENABLE ROW LEVEL SECURITY;

--
-- Name: championship_division_nights; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championship_division_nights ENABLE ROW LEVEL SECURITY;

--
-- Name: championship_presets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championship_presets ENABLE ROW LEVEL SECURITY;

--
-- Name: championship_round_division_times; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championship_round_division_times ENABLE ROW LEVEL SECURITY;

--
-- Name: championship_round_division_times championship_round_division_times_public_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY championship_round_division_times_public_read ON public.championship_round_division_times FOR SELECT TO authenticated, anon USING (true);


--
-- Name: championship_rounds; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championship_rounds ENABLE ROW LEVEL SECURITY;

--
-- Name: championship_rounds championship_rounds_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY championship_rounds_select_all ON public.championship_rounds FOR SELECT USING (true);


--
-- Name: championships; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.championships ENABLE ROW LEVEL SECURITY;

--
-- Name: championships championships_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY championships_select_all ON public.championships FOR SELECT USING (true);


--
-- Name: classification; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.classification ENABLE ROW LEVEL SECURITY;

--
-- Name: divisions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.divisions ENABLE ROW LEVEL SECURITY;

--
-- Name: divisions divisions_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY divisions_select_all ON public.divisions FOR SELECT USING (true);


--
-- Name: driver_ratings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.driver_ratings ENABLE ROW LEVEL SECURITY;

--
-- Name: driver_ratings driver_ratings_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY driver_ratings_select_all ON public.driver_ratings FOR SELECT USING (true);


--
-- Name: drivers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.drivers ENABLE ROW LEVEL SECURITY;

--
-- Name: drivers drivers_select_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY drivers_select_own ON public.drivers FOR SELECT USING ((( SELECT auth.uid() AS uid) = user_id));


--
-- Name: host_metrics; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.host_metrics ENABLE ROW LEVEL SECURITY;

--
-- Name: host_metrics host_metrics_anon_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY host_metrics_anon_insert ON public.host_metrics FOR INSERT TO anon WITH CHECK (true);


--
-- Name: host_metrics host_metrics_anon_select; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY host_metrics_anon_select ON public.host_metrics FOR SELECT TO anon USING (true);


--
-- Name: host_metrics host_metrics_anon_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY host_metrics_anon_update ON public.host_metrics FOR UPDATE TO anon USING (true) WITH CHECK (true);


--
-- Name: orientation; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.orientation ENABLE ROW LEVEL SECURITY;

--
-- Name: prequal_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.prequal_events ENABLE ROW LEVEL SECURITY;

--
-- Name: prequal_laps; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.prequal_laps ENABLE ROW LEVEL SECURITY;

--
-- Name: ref_times; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.ref_times ENABLE ROW LEVEL SECURITY;

--
-- Name: registration_drivers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.registration_drivers ENABLE ROW LEVEL SECURITY;

--
-- Name: registrations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.registrations ENABLE ROW LEVEL SECURITY;

--
-- Name: registrations registrations_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY registrations_select_all ON public.registrations FOR SELECT USING (true);


--
-- Name: server_status; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.server_status ENABLE ROW LEVEL SECURITY;

--
-- Name: server_status server_status_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY server_status_select_all ON public.server_status FOR SELECT USING (true);


--
-- Name: settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;

--
-- Name: settings settings_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY settings_select_all ON public.settings FOR SELECT USING (true);


--
-- Name: srating_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.srating_history ENABLE ROW LEVEL SECURITY;

--
-- Name: srating_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.srating_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: standings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.standings ENABLE ROW LEVEL SECURITY;

--
-- Name: stream_booth; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stream_booth ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_accsm_sync; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_accsm_sync ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_accsm_sync stw_accsm_sync_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_accsm_sync_steward_read ON public.stw_accsm_sync FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_codes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_codes ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_codes stw_codes_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_codes_read ON public.stw_codes FOR SELECT TO authenticated, anon USING (true);


--
-- Name: stw_codes stw_codes_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_codes_write ON public.stw_codes TO authenticated USING (public.stw_can_manage()) WITH CHECK (public.stw_can_manage());


--
-- Name: stw_driver_season; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_driver_season ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_driver_season stw_driver_season_admin_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_driver_season_admin_write ON public.stw_driver_season TO authenticated USING (public.stw_is_steward_admin()) WITH CHECK (public.stw_is_steward_admin());


--
-- Name: stw_driver_season stw_driver_season_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_driver_season_steward_read ON public.stw_driver_season FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_ledger; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_ledger ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_ledger stw_ledger_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ledger_steward_read ON public.stw_ledger FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_media; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_media ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_media stw_media_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_media_steward_read ON public.stw_media FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_messages; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_messages ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_messages stw_messages_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_messages_steward_read ON public.stw_messages FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_obligations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_obligations ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_obligations stw_obligations_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_obligations_steward_read ON public.stw_obligations FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_rounds; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_rounds ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_rounds stw_rounds_public_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_rounds_public_read ON public.stw_rounds FOR SELECT TO anon USING ((status = ANY (ARRAY['published'::text, 'appeals'::text, 'final'::text])));


--
-- Name: stw_rounds stw_rounds_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_rounds_steward_read ON public.stw_rounds FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_routine_comments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_routine_comments ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_routine_comments stw_routine_comments_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_routine_comments_read ON public.stw_routine_comments FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_routine_comments stw_routine_comments_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_routine_comments_write ON public.stw_routine_comments TO authenticated USING (public.stw_can_manage()) WITH CHECK (public.stw_can_manage());


--
-- Name: stw_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_settings stw_settings_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_settings_read ON public.stw_settings FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_settings stw_settings_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_settings_write ON public.stw_settings FOR UPDATE TO authenticated USING (public.stw_can_manage()) WITH CHECK (public.stw_can_manage());


--
-- Name: stw_stewards; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_stewards ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_stewards stw_stewards_self_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_stewards_self_read ON public.stw_stewards FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_ticket_comments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_ticket_comments ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_ticket_comments stw_ticket_comments_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_comments_insert ON public.stw_ticket_comments FOR INSERT TO authenticated WITH CHECK (public.stw_is_steward());


--
-- Name: stw_ticket_comments stw_ticket_comments_own; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_comments_own ON public.stw_ticket_comments FOR UPDATE TO authenticated USING ((author_id = public.stw_current_driver_id())) WITH CHECK ((author_id = public.stw_current_driver_id()));


--
-- Name: stw_ticket_comments stw_ticket_comments_own_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_comments_own_delete ON public.stw_ticket_comments FOR DELETE TO authenticated USING ((author_id = public.stw_current_driver_id()));


--
-- Name: stw_ticket_comments stw_ticket_comments_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_comments_read ON public.stw_ticket_comments FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_ticket_votes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_ticket_votes ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_ticket_votes stw_ticket_votes_any; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_votes_any ON public.stw_ticket_votes FOR UPDATE TO authenticated USING (public.stw_is_steward()) WITH CHECK (public.stw_is_steward());


--
-- Name: stw_ticket_votes stw_ticket_votes_any_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_votes_any_delete ON public.stw_ticket_votes FOR DELETE TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_ticket_votes stw_ticket_votes_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_votes_insert ON public.stw_ticket_votes FOR INSERT TO authenticated WITH CHECK (public.stw_is_steward());


--
-- Name: stw_ticket_votes stw_ticket_votes_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_ticket_votes_read ON public.stw_ticket_votes FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_tickets; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.stw_tickets ENABLE ROW LEVEL SECURITY;

--
-- Name: stw_tickets stw_tickets_anon_published; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_tickets_anon_published ON public.stw_tickets FOR SELECT TO anon USING ((EXISTS ( SELECT 1
   FROM public.stw_rounds r
  WHERE ((r.id = stw_tickets.round_id) AND (r.status = ANY (ARRAY['published'::text, 'appeals'::text, 'final'::text]))))));


--
-- Name: stw_tickets stw_tickets_steward_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_tickets_steward_read ON public.stw_tickets FOR SELECT TO authenticated USING (public.stw_is_steward());


--
-- Name: stw_tickets stw_tickets_steward_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY stw_tickets_steward_write ON public.stw_tickets FOR UPDATE TO authenticated USING (public.stw_is_steward()) WITH CHECK (public.stw_is_steward());


--
-- Name: team_members; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.team_members ENABLE ROW LEVEL SECURITY;

--
-- Name: team_registration_drivers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.team_registration_drivers ENABLE ROW LEVEL SECURITY;

--
-- Name: team_registrations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.team_registrations ENABLE ROW LEVEL SECURITY;

--
-- Name: teams; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.teams ENABLE ROW LEVEL SECURITY;

--
-- Name: track_layouts; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.track_layouts ENABLE ROW LEVEL SECURITY;

--
-- Name: track_layouts track_layouts_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY track_layouts_select_all ON public.track_layouts FOR SELECT USING (true);


--
-- Name: tracks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.tracks ENABLE ROW LEVEL SECURITY;

--
-- Name: tracks tracks_select_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY tracks_select_all ON public.tracks FOR SELECT USING (true);


--
-- Name: wrapped_cards; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.wrapped_cards ENABLE ROW LEVEL SECURITY;

--
-- Name: wrapped_seasons; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.wrapped_seasons ENABLE ROW LEVEL SECURITY;

--
-- Name: wrapped_views; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.wrapped_views ENABLE ROW LEVEL SECURITY;

--
-- PostgreSQL database dump complete
--

\unrestrict VE4gEfiqRVfT7KttNpJLwIRLwBGQLRVL7wfgsz8TPX8v0kIJzinZmXgadW8vJ7g


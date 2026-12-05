-- Golden Nights: run this whole file once in Supabase -> SQL Editor.
-- Also enable: Authentication -> Providers -> "Allow anonymous sign-ins".


create table if not exists events (
  id uuid primary key default gen_random_uuid(),
  code text unique not null,
  host_id uuid not null,
  data jsonb not null default '{}'::jsonb,   -- name, cats, people, stage, removed, citations, results
  created_at timestamptz not null default now()
);
create table if not exists host_keys (            -- secret, no policies = unreadable from the browser
  event_id uuid primary key references events(id) on delete cascade,
  key text not null
);
create table if not exists claims (               -- who picked which name
  event_id uuid references events(id) on delete cascade,
  idx int not null,
  uid uuid not null,
  primary key (event_id, idx),
  unique (event_id, uid)
);
create table if not exists noms (                 -- one row per nominator: {catId: {to, why}}
  event_id uuid references events(id) on delete cascade,
  uid uuid not null,
  by int not null,
  items jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (event_id, uid)
);
create table if not exists votes (                -- deliberately has NO voter column
  id bigserial primary key,
  event_id uuid references events(id) on delete cascade,
  cat text not null,
  to_idx int not null
);
create table if not exists voted (                -- "has this person voted" tick, not linked to votes
  event_id uuid references events(id) on delete cascade,
  uid uuid not null,
  primary key (event_id, uid)
);

alter table events    enable row level security;
alter table host_keys enable row level security;
alter table claims    enable row level security;
alter table noms      enable row level security;
alter table votes     enable row level security;
alter table voted     enable row level security;

create or replace function is_host(e uuid) returns boolean
language sql security definer stable set search_path = public as
$$ select exists (select 1 from events where id = e and host_id = auth.uid()) $$;

-- Read rules. There are NO insert/update/delete policies except the host editing the event row;
-- every other write goes through the functions below, which enforce the rules.
drop policy if exists ev_read   on events;  create policy ev_read   on events for select to authenticated using (true);
drop policy if exists ev_update on events;  create policy ev_update on events for update to authenticated
  using (host_id = auth.uid()) with check (host_id = auth.uid());
drop policy if exists cl_read   on claims;  create policy cl_read   on claims for select to authenticated using (true);
drop policy if exists nm_read   on noms;    create policy nm_read   on noms   for select to authenticated using (uid = auth.uid() or is_host(event_id));
drop policy if exists vt_read   on votes;   create policy vt_read   on votes  for select to authenticated using (is_host(event_id));
drop policy if exists vd_read   on voted;   create policy vd_read   on voted  for select to authenticated using (uid = auth.uid() or is_host(event_id));

-- ---------- functions ----------
create or replace function create_event(p_name text) returns json
language plpgsql security definer set search_path = public as $$
declare c text; k text; e uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  c := substr(md5(random()::text || clock_timestamp()::text), 1, 6);
  k := replace(gen_random_uuid()::text, '-', '');
  insert into events(code, host_id, data) values (c, auth.uid(), jsonb_build_object('stage','setup','name', left(p_name, 60))) returning id into e;
  insert into host_keys(event_id, key) values (e, k);
  return json_build_object('code', c, 'key', k);
end $$;

create or replace function claim_host(p_code text, p_key text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  update events set host_id = auth.uid()
   where code = p_code and exists (select 1 from host_keys k where k.event_id = events.id and k.key = p_key);
  return found;
end $$;

create or replace function claim_name(p_event uuid, p_idx int) returns void
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  select jsonb_array_length(data->'people') into n from events where id = p_event;
  if n is null or p_idx < 0 or p_idx >= n then raise exception 'unknown name'; end if;
  delete from claims where event_id = p_event and uid = auth.uid();
  begin
    insert into claims(event_id, idx, uid) values (p_event, p_idx, auth.uid());
  exception when unique_violation then raise exception 'That name is already taken';
  end;
end $$;

create or replace function release_name(p_event uuid, p_idx int) returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from claims where event_id = p_event and idx = p_idx and (uid = auth.uid() or is_host(p_event));
end $$;

create or replace function save_nominations(p_event uuid, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare ev jsonb; me int; n int; k text; v jsonb; t int; w text; clean jsonb := '{}'::jsonb;
begin
  select data into ev from events where id = p_event;
  if ev is null or ev->>'stage' <> 'nominate' then raise exception 'Nominations are closed'; end if;
  select idx into me from claims where event_id = p_event and uid = auth.uid();
  if me is null then raise exception 'Pick your name first'; end if;
  n := jsonb_array_length(ev->'people');
  for k, v in select * from jsonb_each(p_items) loop
    if not exists (select 1 from jsonb_array_elements(ev->'cats') c where c->>'id' = k) then raise exception 'unknown award'; end if;
    t := (v->>'to')::int; w := btrim(coalesce(v->>'why',''));
    if t is null or t < 0 or t >= n then raise exception 'unknown colleague'; end if;
    if t = me then raise exception 'You cannot nominate yourself'; end if;
    if char_length(w) < 1 or char_length(w) > 100 then raise exception 'Reason must be 1-100 characters'; end if;
    clean := clean || jsonb_build_object(k, jsonb_build_object('to', t, 'why', w));
  end loop;
  if clean = '{}'::jsonb then raise exception 'Nominate at least one colleague'; end if;
  insert into noms(event_id, uid, by, items) values (p_event, auth.uid(), me, clean)
  on conflict (event_id, uid) do update set items = excluded.items, by = excluded.by, updated_at = now();
end $$;

create or replace function nominee_list(p_event uuid) returns table(cat text, to_idx int)
language sql security definer stable set search_path = public as $$
  select distinct e.key, (e.value->>'to')::int
    from noms n
    join events ev on ev.id = n.event_id
    cross join lateral jsonb_each(n.items) e
   where n.event_id = p_event
     and ev.data->>'stage' in ('vote','reveal','done')
     and not ((coalesce(ev.data->'removed', '[]'::jsonb)) ? (n.uid::text || '|' || e.key))
$$;

create or replace function submit_votes(p_event uuid, p_votes jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare ev jsonb; me int; n int; v jsonb; c text; t int; seen text[] := '{}';
begin
  select data into ev from events where id = p_event;
  if ev is null or ev->>'stage' <> 'vote' then raise exception 'Voting is not open'; end if;
  select idx into me from claims where event_id = p_event and uid = auth.uid();
  if me is null then raise exception 'Pick your name first'; end if;
  if exists (select 1 from voted where event_id = p_event and uid = auth.uid()) then raise exception 'You have already voted'; end if;
  n := jsonb_array_length(ev->'people');
  for v in select * from jsonb_array_elements(p_votes) loop
    c := v->>'cat'; t := (v->>'to')::int;
    if c = any(seen) then raise exception 'One vote per award'; end if;
    seen := seen || c;
    if t is null or t < 0 or t >= n then raise exception 'unknown nominee'; end if;
    if t = me then raise exception 'You cannot vote for yourself'; end if;
    if not exists (
      select 1 from noms nm
       where nm.event_id = p_event and (nm.items->c->>'to')::int = t
         and not ((coalesce(ev->'removed','[]'::jsonb)) ? (nm.uid::text || '|' || c))
    ) then raise exception 'That person was not nominated for this award'; end if;
    insert into votes(event_id, cat, to_idx) values (p_event, c, t);
  end loop;
  insert into voted(event_id, uid) values (p_event, auth.uid());
end $$;

revoke all on function create_event, claim_host, claim_name, release_name, save_nominations, nominee_list, submit_votes from public, anon;
grant execute on function create_event, claim_host, claim_name, release_name, save_nominations, nominee_list, submit_votes to authenticated;


-- ---------- table privileges (RLS above decides which rows) ----------
revoke all on events, host_keys, claims, noms, votes, voted from anon, authenticated;
grant select on events, claims, noms, votes, voted to authenticated;
grant update (data) on events to authenticated;
notify pgrst, 'reload schema';
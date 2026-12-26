-- Filmregal: Datenbank für Supabase
-- Einmal komplett im SQL Editor ausführen. Mehrfaches Ausführen ist unschädlich.
--
-- Die Tabellen liegen in einem eigenen Schema, das von außen nicht erreichbar ist.
-- Die App benutzt nur die drei Funktionen am Ende, und nur nach einer Anmeldung.

create schema if not exists filmregal;
revoke all on schema filmregal from public, anon, authenticated;

-- Eine Sammlung gehört einem Konto. Weitere Mitglieder sind später möglich.
create table if not exists filmregal.collections (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users (id) on delete cascade,
  name text not null default 'Meine Sammlung',
  created_at timestamptz not null default now()
);
create table if not exists filmregal.members (
  collection_id uuid not null references filmregal.collections (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('owner', 'editor', 'viewer')),
  primary key (collection_id, user_id)
);
create index if not exists members_user on filmregal.members (user_id);

-- Ein Eintrag je Titel, dazu einer für die Metadaten-Einstellungen (key = 'fields')
create sequence if not exists filmregal.rev;
create table if not exists filmregal.items (
  collection_id uuid not null references filmregal.collections (id) on delete cascade,
  key text not null check (key ~ '^(fields|(movie|tv)/[0-9]{1,12})$'),
  data jsonb check (data is null or octet_length(data::text) < 100000),
  updated bigint not null,
  deleted boolean not null default false,
  rev bigint not null,
  primary key (collection_id, key)
);
create index if not exists items_rev on filmregal.items (collection_id, rev);

alter table filmregal.collections enable row level security;
alter table filmregal.members enable row level security;
alter table filmregal.items enable row level security;
revoke all on all tables in schema filmregal from public, anon, authenticated;
revoke all on all sequences in schema filmregal from public, anon, authenticated;

-- Liefert die eigene Sammlung und legt sie beim ersten Mal an
create or replace function public.filmregal_open() returns uuid
language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); cid uuid;
begin
  if uid is null then raise exception 'Nicht angemeldet' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text, 1));
  select c.id into cid from filmregal.collections c where c.owner = uid order by c.created_at limit 1;
  if cid is null then
    insert into filmregal.collections (owner) values (uid) returning id into cid;
    insert into filmregal.members (collection_id, user_id, role) values (cid, uid, 'owner');
  end if;
  return cid;
end $$;

-- Nimmt Änderungen an. Bei doppelter Bearbeitung gewinnt der neuere Stand.
create or replace function public.filmregal_push(p_collection uuid, p_rows jsonb) returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer; latest bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint + 300000;
begin
  if not exists (select 1 from filmregal.members m where m.collection_id = p_collection and m.user_id = auth.uid() and m.role in ('owner', 'editor')) then
    raise exception 'Kein Zugriff auf diese Sammlung' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 500 then
    raise exception 'Ungültige Daten' using errcode = '22023';
  end if;
  -- Schreibvorgänge nacheinander, damit beim Abholen keiner übersehen wird
  perform pg_advisory_xact_lock(hashtextextended(p_collection::text, 0));
  insert into filmregal.items as i (collection_id, key, data, updated, deleted, rev)
  select p_collection, x.key, x.data, x.updated, x.deleted, nextval('filmregal.rev') from (
    select distinct on (r ->> 'key') r ->> 'key' as key,
      case when coalesce((r ->> 'deleted')::boolean, false) then null else r -> 'data' end as data,
      least(coalesce((r ->> 'updated')::bigint, 0), latest) as updated,
      coalesce((r ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(p_rows) r order by r ->> 'key', (r ->> 'updated')::bigint desc
  ) x
  on conflict (collection_id, key) do update
    set data = excluded.data, updated = excluded.updated, deleted = excluded.deleted, rev = excluded.rev
    where excluded.updated >= i.updated;
  get diagnostics n = row_count;
  return n;
end $$;

-- Liefert alles, was sich seit dem letzten Abgleich geändert hat
create or replace function public.filmregal_pull(p_collection uuid, p_since bigint, p_limit integer default 500)
returns table (key text, data jsonb, updated bigint, deleted boolean, rev bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from filmregal.members m where m.collection_id = p_collection and m.user_id = auth.uid()) then
    raise exception 'Kein Zugriff auf diese Sammlung' using errcode = '42501';
  end if;
  return query select i.key, i.data, i.updated, i.deleted, i.rev from filmregal.items i
    where i.collection_id = p_collection and i.rev > p_since order by i.rev limit least(greatest(p_limit, 1), 1000);
end $$;

revoke all on function public.filmregal_open(), public.filmregal_push(uuid, jsonb), public.filmregal_pull(uuid, bigint, integer) from public, anon;
grant execute on function public.filmregal_open(), public.filmregal_push(uuid, jsonb), public.filmregal_pull(uuid, bigint, integer) to authenticated;
notify pgrst, 'reload schema';

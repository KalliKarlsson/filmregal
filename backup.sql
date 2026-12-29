-- Filmregal: Automatisches Backup
-- Einmal im SQL Editor von Supabase ausführen. Mehrfaches Ausführen schadet nicht. Setzt „datenbank.sql“ voraus.
--
-- Ein Skript im eigenen Google-Konto holt das Backup ab und legt es in Google Drive ab. Es weist sich mit einem
-- Schlüssel aus, den die App erzeugt. Der Schlüssel kann die Sammlung nur lesen, nichts ändern oder löschen.
-- Gespeichert wird nur sein Fingerabdruck. Ein neuer Schlüssel macht den alten ungültig.

create table if not exists filmregal.backup_keys (
  collection_id uuid primary key references filmregal.collections (id) on delete cascade,
  hash text not null unique,
  created_at timestamptz not null default now(),
  days integer,
  last_at timestamptz,
  last_items integer
);
alter table filmregal.backup_keys enable row level security;
revoke all on filmregal.backup_keys from public, anon, authenticated;

-- Neuen Schlüssel erzeugen, nur für die Besitzerin oder den Besitzer der Sammlung
create or replace function public.filmregal_backup_key(p_collection uuid, p_days integer) returns text
language plpgsql security definer set search_path = '' as $$
declare k text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  if not exists (select 1 from filmregal.collections c where c.id = p_collection and c.owner = auth.uid()) then
    raise exception 'Kein Zugriff auf diese Sammlung' using errcode = '42501';
  end if;
  insert into filmregal.backup_keys as b (collection_id, hash, days) values (p_collection, encode(sha256(convert_to(k, 'UTF8')), 'hex'), p_days)
  on conflict (collection_id) do update set hash = excluded.hash, days = excluded.days, created_at = now();
  return k;
end $$;

-- Zustand für die App
create or replace function public.filmregal_backup_state(p_collection uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists (select 1 from filmregal.collections c where c.id = p_collection and c.owner = auth.uid()) then
    raise exception 'Kein Zugriff auf diese Sammlung' using errcode = '42501';
  end if;
  return (select jsonb_build_object('since', floor(extract(epoch from b.created_at) * 1000), 'days', b.days, 'last', floor(extract(epoch from b.last_at) * 1000), 'items', b.last_items)
    from filmregal.backup_keys b where b.collection_id = p_collection);
end $$;

-- Schlüssel löschen, danach bekommt das Skript nichts mehr
create or replace function public.filmregal_backup_off(p_collection uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from filmregal.backup_keys b using filmregal.collections c where b.collection_id = p_collection and c.id = p_collection and c.owner = auth.uid();
end $$;

-- Backup abholen, im selben Format wie „Backup sichern“ in der App
create or replace function public.filmregal_backup(p_key text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare cid uuid;
begin
  select b.collection_id into cid from filmregal.backup_keys b where b.hash = encode(sha256(convert_to(coalesce(p_key, ''), 'UTF8')), 'hex');
  if cid is null then raise exception 'Der Schlüssel ist ungültig' using errcode = '42501'; end if;
  return jsonb_build_object('app', 'filmregal', 'version', 1, 'created', to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'fields', coalesce((select i.data -> 'fields' from filmregal.items i where i.collection_id = cid and i.key = 'fields' and not i.deleted), '[]'::jsonb),
    'items', coalesce((select jsonb_agg(i.data order by i.key) from filmregal.items i where i.collection_id = cid and i.key <> 'fields' and not i.deleted and i.data is not null), '[]'::jsonb));
end $$;

-- Das Skript meldet, dass die Datei in Google Drive liegt
create or replace function public.filmregal_backup_done(p_key text, p_items integer) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update filmregal.backup_keys b set last_at = now(), last_items = p_items where b.hash = encode(sha256(convert_to(coalesce(p_key, ''), 'UTF8')), 'hex');
  if not found then raise exception 'Der Schlüssel ist ungültig' using errcode = '42501'; end if;
end $$;

revoke all on function public.filmregal_backup_key(uuid, integer), public.filmregal_backup_state(uuid), public.filmregal_backup_off(uuid), public.filmregal_backup(text), public.filmregal_backup_done(text, integer) from public, anon, authenticated;
grant execute on function public.filmregal_backup_key(uuid, integer), public.filmregal_backup_state(uuid), public.filmregal_backup_off(uuid) to authenticated;
grant execute on function public.filmregal_backup(text), public.filmregal_backup_done(text, integer) to anon;
notify pgrst, 'reload schema';

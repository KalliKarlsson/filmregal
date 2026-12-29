-- Filmregal: Titel zu einem Barcode nachschlagen
-- Einmal im SQL Editor von Supabase ausführen. Mehrfaches Ausführen schadet nicht.
--
-- Die kostenlose Schnittstelle von UPCitemdb (100 Abfragen am Tag, ohne Schlüssel) antwortet nur Servern,
-- nicht direkt dem Browser. Deshalb fragt die Datenbank für die App nach. Übertragen wird nur die Barcodenummer.

create extension if not exists http with schema extensions;

create or replace function public.filmregal_barcode(p_code text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_status integer;
  v_body text;
begin
  if auth.uid() is null then
    raise exception 'Nicht angemeldet' using errcode = '42501';
  end if;
  if p_code is null or p_code !~ '^[0-9]{12,13}$' then
    raise exception 'Ungültiger Barcode' using errcode = '22023';
  end if;
  select r.status, r.content into v_status, v_body
    from extensions.http_get('https://api.upcitemdb.com/prod/trial/lookup?upc=' || p_code) r;
  if v_status <> 200 then
    return jsonb_build_object('status', v_status, 'titles', '[]'::jsonb);
  end if;
  return jsonb_build_object('status', 200, 'titles', coalesce(
    (select jsonb_agg(left(i ->> 'title', 300)) from jsonb_array_elements(v_body::jsonb -> 'items') i where i ->> 'title' <> ''), '[]'::jsonb));
exception
  when insufficient_privilege or invalid_parameter_value then raise;
  when others then return jsonb_build_object('status', 0, 'titles', '[]'::jsonb);  -- keine Verbindung oder unlesbare Antwort
end $$;

revoke all on function public.filmregal_barcode(text) from public, anon;
grant execute on function public.filmregal_barcode(text) to authenticated;
notify pgrst, 'reload schema';

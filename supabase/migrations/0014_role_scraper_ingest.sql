-- Rol dedicado para el pipeline de ingest (VZLA_DEDUP exporter).
-- Decisión de auth acordada en VZLA_DEDUP#200: NOLOGIN NOINHERIT NOBYPASSRLS +
-- JWT firmado con claim {"role": "scraper_ingest"} (SUPABASE_INGEST_JWT en GitHub
-- Secrets). PostgREST valida la firma localmente y hace SET ROLE; NOBYPASSRLS asegura
-- que la RLS sigue activa — un leak del JWT solo expone INSERT/UPDATE de aportes y
-- source_watermarks, sin lectura de PII ni acceso a otras tablas.
--
-- GRANT ... TO authenticator es obligatorio: sin ello PostgREST no puede SET ROLE y
-- todo request con ese JWT falla con "permission denied".
--
-- Contexto: aportes y source_watermarks tenían RLS ON sin ninguna policy (0002 y 0008
-- las dejan explícitamente vacías: escritura reservada para service_role). Con RLS ON
-- y sin policy, un rol NOBYPASSRLS ve deny-by-default aunque tenga el GRANT, así que
-- se crean las policies mínimas aquí.

do $$ begin
  create role scraper_ingest nologin noinherit nobypassrls;
exception when duplicate_object then null;
end $$;
grant scraper_ingest to authenticator;

grant usage on schema public to scraper_ingest;

-- sources: solo lectura — el exporter resuelve el source_id a partir del slug.
-- La policy de 0002 (sources_select_owner_or_admin) es TO authenticated y depende de
-- auth.uid(), que un JWT de máquina no tiene; se crea una policy propia.
grant select on public.sources to scraper_ingest;
drop policy if exists sources_ingest_select on public.sources;
create policy sources_ingest_select on public.sources
  for select to scraper_ingest using (true);

-- aportes: insert (nuevos registros) + update (on_conflict merge-duplicates) +
-- select (PostgREST necesita leer la fila existente para resolver el conflict).
-- Update solo para filas aún no consolidadas: blast-radius acotado a staging.
grant insert, update, select on public.aportes to scraper_ingest;
drop policy if exists aportes_ingest_insert on public.aportes;
create policy aportes_ingest_insert on public.aportes
  for insert to scraper_ingest with check (true);
drop policy if exists aportes_ingest_update on public.aportes;
create policy aportes_ingest_update on public.aportes
  for update to scraper_ingest using (consolidated_at is null) with check (true);
drop policy if exists aportes_ingest_select on public.aportes;
create policy aportes_ingest_select on public.aportes
  for select to scraper_ingest using (true);

-- source_watermarks: insert (primera vez) + update (avanzar marca) +
-- select (leer la marca actual antes de cada corrida).
grant insert, update, select on public.source_watermarks to scraper_ingest;
drop policy if exists watermarks_ingest_insert on public.source_watermarks;
create policy watermarks_ingest_insert on public.source_watermarks
  for insert to scraper_ingest with check (true);
drop policy if exists watermarks_ingest_update on public.source_watermarks;
create policy watermarks_ingest_update on public.source_watermarks
  for update to scraper_ingest using (true) with check (true);
drop policy if exists watermarks_ingest_select on public.source_watermarks;
create policy watermarks_ingest_select on public.source_watermarks
  for select to scraper_ingest using (true);

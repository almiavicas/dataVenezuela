-- Rol dedicado para el pipeline de consolidación (VZLA_DEDUP consolidation job).
-- Mismo patrón de auth que 0014 (scraper_ingest): NOLOGIN NOINHERIT NOBYPASSRLS +
-- JWT firmado con claim {"role": "consolidation_job"} (SUPABASE_CONSOLIDATION_JWT).
-- Reemplaza el service_role que el job usaba como workaround en PR #208 de VZLA_DEDUP.
--
-- Blast-radius separado de scraper_ingest:
--   * ingest  → aportes + source_watermarks
--   * consolidación → aportes.consolidated_at + events + acopio_centers +
--                     dedup_candidates + dedup_decisions
--
-- Nota sobre las policies de 0005 (events / acopio_centers):
--   events_insert_ingest y acopio_centers_insert_ingest son TO authenticated y usan
--   can_ingest() → auth_role() → SELECT profiles WHERE id = auth.uid(). Un JWT de
--   máquina no tiene fila en profiles, así que auth_role() devuelve NULL y can_ingest()
--   devuelve false. Se crean policies propias TO consolidation_job que no dependen de
--   profiles.

do $$ begin
  create role consolidation_job nologin noinherit nobypassrls;
exception when duplicate_object then null;
end $$;
grant consolidation_job to authenticator;

grant usage on schema public to consolidation_job;

-- aportes: leer pendientes + marcar como consolidados.
-- update restringido a la columna consolidated_at (column-level grant): el job solo
-- debe poder estampar esa marca, no reescribir el payload de ingest.
grant select, update (consolidated_at) on public.aportes to consolidation_job;
drop policy if exists aportes_consolidation_select on public.aportes;
create policy aportes_consolidation_select on public.aportes
  for select to consolidation_job using (consolidated_at is null);
drop policy if exists aportes_consolidation_update on public.aportes;
create policy aportes_consolidation_update on public.aportes
  for update to consolidation_job using (consolidated_at is null) with check (true);

-- events: leer + upsert (on_conflict dedup_hash → merge atómico, ver 0009).
-- 0005 expone SELECT solo a anon/authenticated; se agrega policy propia.
grant select, insert, update on public.events to consolidation_job;
drop policy if exists events_consolidation_select on public.events;
create policy events_consolidation_select on public.events
  for select to consolidation_job using (true);
drop policy if exists events_consolidation_insert on public.events;
create policy events_consolidation_insert on public.events
  for insert to consolidation_job with check (true);
drop policy if exists events_consolidation_update on public.events;
create policy events_consolidation_update on public.events
  for update to consolidation_job using (true) with check (true);

-- acopio_centers: mismo patrón que events.
grant select, insert, update on public.acopio_centers to consolidation_job;
drop policy if exists acopio_centers_consolidation_select on public.acopio_centers;
create policy acopio_centers_consolidation_select on public.acopio_centers
  for select to consolidation_job using (true);
drop policy if exists acopio_centers_consolidation_insert on public.acopio_centers;
create policy acopio_centers_consolidation_insert on public.acopio_centers
  for insert to consolidation_job with check (true);
drop policy if exists acopio_centers_consolidation_update on public.acopio_centers;
create policy acopio_centers_consolidation_update on public.acopio_centers
  for update to consolidation_job using (true) with check (true);

-- dedup_candidates: gestionar la cola de pares para revisión humana.
-- 0009 solo define select a authenticated/is_admin; se agrega insert/update para el job.
grant select, insert, update on public.dedup_candidates to consolidation_job;
drop policy if exists dedup_candidates_consolidation_select on public.dedup_candidates;
create policy dedup_candidates_consolidation_select on public.dedup_candidates
  for select to consolidation_job using (true);
drop policy if exists dedup_candidates_consolidation_insert on public.dedup_candidates;
create policy dedup_candidates_consolidation_insert on public.dedup_candidates
  for insert to consolidation_job with check (true);
drop policy if exists dedup_candidates_consolidation_update on public.dedup_candidates;
create policy dedup_candidates_consolidation_update on public.dedup_candidates
  for update to consolidation_job using (true) with check (true);

-- dedup_decisions: solo append (auditoría de decisiones; no se modifica).
grant insert on public.dedup_decisions to consolidation_job;
drop policy if exists dedup_decisions_consolidation_insert on public.dedup_decisions;
create policy dedup_decisions_consolidation_insert on public.dedup_decisions
  for insert to consolidation_job with check (true);

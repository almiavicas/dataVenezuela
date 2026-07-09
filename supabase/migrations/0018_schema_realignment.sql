-- Sincroniza las migraciones con el estado actual de la BD.
-- Idempotente: seguro correr sobre BD que ya tiene el nuevo schema.
--
-- FIXME antes de hacer supabase db reset en producción:
--   Verificar los valores de los enums marcados con "FIXME: verify".
--   Si la BD ya tiene los tipos, CREATE TYPE IF NOT EXISTS es no-op; el riesgo
--   es solo en un reset limpio donde los valores incorrectos generarían un schema
--   diferente al de producción.

-- ============================================================
-- SECTION 1: Enum types
-- ============================================================

-- trust_tier: A=oficial · B=verificado · C=comunitario · D=anónimo
do $$ begin
  create type public.trust_tier as enum ('A', 'B', 'C', 'D');
exception when duplicate_object then null;
end $$;

-- pii_scan_status (sustituye el CHECK de 0012)
do $$ begin
  create type public.pii_scan_status as enum ('unscanned', 'redacted', 'no_pii_found', 'failed');
exception when duplicate_object then null;
end $$;

-- entity_type (person | acopio | event)
do $$ begin
  create type public.entity_type as enum ('person', 'acopio', 'event');
exception when duplicate_object then null;
end $$;

-- event_status (sustituye CHECK de 0004)
do $$ begin
  create type public.event_status as enum ('active', 'monitoring', 'closed');
exception when duplicate_object then null;
end $$;

-- acopio_status (sustituye CHECK de 0004)
do $$ begin
  create type public.acopio_status as enum ('active', 'full', 'closed', 'unverified');
exception when duplicate_object then null;
end $$;

-- person_status (sustituye CHECK de 0004)
do $$ begin
  create type public.person_status as enum ('missing', 'found', 'injured', 'deceased', 'unknown');
exception when duplicate_object then null;
end $$;

-- dedup_confidence
do $$ begin
  create type public.dedup_confidence as enum ('low', 'medium', 'high');
exception when duplicate_object then null;
end $$;

-- identity_kind — FIXME: verify ('none' confirmed; resto inferido del dominio)
do $$ begin
  create type public.identity_kind as enum ('none', 'cedula', 'rif', 'passport', 'other');
exception when duplicate_object then null;
end $$;

-- pii_provenance — FIXME: verify ('cleartext' confirmed; resto inferido)
do $$ begin
  create type public.pii_provenance as enum ('cleartext', 'hmac', 'masked');
exception when duplicate_object then null;
end $$;

-- cedula_partial_pattern — FIXME: verify tipo y valores
do $$ begin
  create type public.cedula_partial_pattern as enum ('last4', 'last6', 'suffix');
exception when duplicate_object then null;
end $$;

-- dedup_decision (sustituye CHECK de 0009)
do $$ begin
  create type public.dedup_decision as enum ('pending', 'merged', 'rejected', 'deferred');
exception when duplicate_object then null;
end $$;

-- verification_status (sustituye CHECK de 0004 / 0009)
do $$ begin
  create type public.verification_status as enum ('unverified', 'pending', 'verified', 'conflicting');
exception when duplicate_object then null;
end $$;

-- actor_kind — FIXME: verify valores
do $$ begin
  create type public.actor_kind as enum ('pipeline', 'human', 'system');
exception when duplicate_object then null;
end $$;

-- gold_action — FIXME: verify nombre del tipo y valores
do $$ begin
  create type public.gold_action as enum ('created', 'merged', 'member_added', 'member_removed', 'superseded', 'verified');
exception when duplicate_object then null;
end $$;

-- review_status para quarantined_records (sustituye CHECK de 0011)
do $$ begin
  create type public.review_status as enum (
    'pending', 'in_review', 'approved_for_staging',
    'needs_manual_redaction', 'rejected', 'destroyed'
  );
exception when duplicate_object then null;
end $$;

-- risk_level — FIXME: verify si es tipo nativo o reutiliza uno existente
do $$ begin
  create type public.risk_level as enum ('low', 'medium', 'high');
exception when duplicate_object then null;
end $$;

-- quarantine_reason_code — FIXME: verify nombre del tipo y valores
do $$ begin
  create type public.quarantine_reason_code as enum (
    'pii_detected', 'malformed', 'duplicate',
    'blocked_domain', 'schema_error', 'manual'
  );
exception when duplicate_object then null;
end $$;

-- ============================================================
-- SECTION 2: Limpiar tablas legacy que bloquean el realignment
-- ============================================================

-- dedup_decisions — FK a public.aportes(id); se elimina (no está en el nuevo schema)
drop table if exists public.dedup_decisions cascade;

-- source_watermarks — FK a sources(slug); sustituida por sources.watermark_at
drop table if exists public.source_watermarks cascade;

-- quarantine_records (0011) — sustituida por quarantined_records (nueva)
drop table if exists public.quarantine_records cascade;

-- dedup_candidates (0009) — se recrea solo si tiene la estructura vieja (referencia persons)
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'dedup_candidates'
      and column_name = 'left_person'
  ) then
    drop table public.dedup_candidates;
  end if;
end $$;

-- ============================================================
-- SECTION 3: sources — restructure
-- (id → source_id, name → display_name, columnas crawler)
-- ============================================================

-- Borrar policies que referencian columnas que desaparecen
drop policy if exists sources_select_owner_or_admin on public.sources;
drop policy if exists sources_admin_write on public.sources;
drop policy if exists sources_ingest_select on public.sources;

-- FK de raw_artifacts hacia sources(slug) bloquea el drop de slug
do $$ begin
  if exists (
    select 1 from information_schema.table_constraints
    where constraint_name = 'raw_artifacts_source_slug_fkey'
      and table_schema = 'public'
  ) then
    alter table public.raw_artifacts drop constraint raw_artifacts_source_slug_fkey;
  end if;
end $$;

-- Renombrar id → source_id (Postgres actualiza FKs pendientes automáticamente)
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'sources' and column_name = 'id'
  ) then
    alter table public.sources rename column id to source_id;
  end if;
end $$;

-- Renombrar name → display_name
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'sources' and column_name = 'name'
  ) then
    alter table public.sources rename column name to display_name;
  end if;
end $$;

-- Columnas crawler nuevas (todas idempotentes)
alter table public.sources
  add column if not exists governed_tier    public.trust_tier not null default 'D',
  add column if not exists tier_set_by      uuid,
  add column if not exists tier_set_at      timestamptz,
  add column if not exists active           boolean not null default true,
  add column if not exists url              text,
  add column if not exists source_type      text,
  add column if not exists required_keywords text[] not null default '{}',
  add column if not exists refresh_minutes  integer,
  add column if not exists allowed_domains  text[],
  add column if not exists page_size        integer,
  add column if not exists cursor_field     text,
  add column if not exists full_scan        boolean not null default false,
  add column if not exists rate_limit_per_minute  integer,
  add column if not exists timeout_seconds  real,
  add column if not exists max_retries      integer,
  add column if not exists probe_limit      integer,
  add column if not exists max_concurrent_pages   integer,
  add column if not exists max_concurrent_posts   integer,
  add column if not exists bulk_size        integer,
  add column if not exists watermark_at     timestamptz;

-- Columnas legacy que desaparecen
alter table public.sources
  drop column if exists slug,
  drop column if exists website,
  drop column if exists owner_id,
  drop column if exists updated_at;

-- ============================================================
-- SECTION 4: scrape_runs (tabla nueva)
-- ============================================================

create table if not exists public.scrape_runs (
  run_id      uuid primary key default gen_random_uuid(),
  source_id   uuid not null references public.sources(source_id),
  started_at  timestamptz not null default current_timestamp,
  finished_at timestamptz,
  stats       jsonb,
  constraint scrape_runs_source_fk foreign key (source_id) references public.sources(source_id)
);

-- ============================================================
-- SECTION 5: raw_artifacts — restructure
-- ============================================================

-- Columnas legacy que salen
alter table public.raw_artifacts
  drop column if exists source_slug,
  drop column if exists content_type,
  drop column if exists content_hash,
  drop column if exists raw_record_hash,
  drop column if exists r2_url,
  drop column if exists byte_size,
  drop column if exists parser_version,
  drop column if exists pii_findings_summary,
  drop column if exists ingestion_status;

-- Columnas nuevas
alter table public.raw_artifacts
  add column if not exists raw_text   text,
  add column if not exists body_hash  varchar not null default '',
  add column if not exists page       integer;

-- Añadir FK run_id → scrape_runs si no existe todavía
do $$ begin
  if not exists (
    select 1 from information_schema.table_constraints
    where constraint_name = 'raw_artifacts_run_id_foreign'
      and table_schema = 'public'
  ) then
    alter table public.raw_artifacts
      add constraint raw_artifacts_run_id_foreign
      foreign key (run_id) references public.scrape_runs(run_id);
  end if;
end $$;

-- pii_status: cambiar de text CHECK a enum pii_scan_status
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'raw_artifacts'
      and column_name = 'pii_status'
      and data_type = 'text'
  ) then
    alter table public.raw_artifacts
      alter column pii_status type public.pii_scan_status
        using pii_status::public.pii_scan_status,
      alter column pii_status set default 'unscanned'::public.pii_scan_status;
  end if;
end $$;

-- ============================================================
-- SECTION 6: aportes → aportes_olc (snapshot del modelo anterior)
--            + nuevo aportes con schema limpio
-- ============================================================

-- Primero limpiar las FK que apuntan a la tabla aportes vieja desde aportes_olc
-- no aplica (nadie apuntaba a aportes desde afuera antes del nuevo schema).

-- Renombrar aportes → aportes_olc solo si aportes_olc todavía no existe
do $$ begin
  if not exists (
    select 1 from information_schema.tables
    where table_schema = 'public' and table_name = 'aportes_olc'
  ) and exists (
    select 1 from information_schema.tables
    where table_schema = 'public' and table_name = 'aportes'
  ) then
    alter table public.aportes rename to aportes_olc;
    -- Columnas extra que aportes_olc tiene vs las de 0017
    alter table public.aportes_olc
      add column if not exists source_slug    text not null default '',
      add column if not exists person_record_id uuid,
      add column if not exists event_id        uuid;
    -- run_id era uuid en 0008; en aportes_olc es text. Cambiar si aún es uuid.
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public'
        and table_name = 'aportes_olc'
        and column_name = 'run_id'
        and data_type = 'uuid'
    ) then
      alter table public.aportes_olc
        alter column run_id type text using run_id::text,
        alter column run_id set default '';
    end if;
    -- block_keys era text[] en 0008/0013; en aportes_olc es jsonb
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public'
        and table_name = 'aportes_olc'
        and column_name = 'block_keys'
        and data_type = 'ARRAY'
    ) then
      alter table public.aportes_olc
        alter column block_keys type jsonb using to_jsonb(block_keys);
    end if;
    -- trust_tier era smallint en 0016; en aportes_olc es character
    if exists (
      select 1 from information_schema.columns
      where table_schema = 'public'
        and table_name = 'aportes_olc'
        and column_name = 'trust_tier'
        and data_type = 'smallint'
    ) then
      alter table public.aportes_olc
        alter column trust_tier type character(1)
          using case trust_tier
            when 1 then 'A'
            when 2 then 'B'
            when 3 then 'C'
            when 4 then 'D'
            else null
          end::character(1);
    end if;
  end if;
end $$;

-- Nuevo aportes (schema limpio que reemplaza el anterior)
create table if not exists public.aportes (
  id                  uuid primary key default gen_random_uuid(),
  entity_type         public.entity_type not null,
  raw_json            jsonb not null,
  artifact_id         uuid not null,
  source_record_id    text,
  external_id         text not null,
  dedup_hash          varchar,
  dedup_version       text not null,
  block_keys          jsonb not null default '[]'::jsonb,
  content_hash        varchar not null,
  normalizer_version  text,
  created_at          timestamptz not null default current_timestamp,
  source_id           uuid not null,
  constraint aportes_source_fk          foreign key (source_id)   references public.sources(source_id),
  constraint aportes_artifact_id_foreign foreign key (artifact_id) references public.raw_artifacts(artifact_id)
);

-- ============================================================
-- SECTION 7: events — restructure
-- ============================================================

-- event_type: varchar check → integer
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'events'
      and column_name = 'event_type'
      and data_type in ('character varying', 'text')
  ) then
    -- Mapeo: earthquake→1, flood→2, landslide→3, other→4
    alter table public.events
      alter column event_type type integer
        using case event_type
          when 'earthquake' then 1
          when 'flood'      then 2
          when 'landslide'  then 3
          else 4
        end;
  end if;
end $$;

-- status: varchar check → enum event_status
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'events'
      and column_name = 'status'
      and data_type in ('character varying', 'text')
  ) then
    alter table public.events
      alter column status type public.event_status
        using status::public.event_status,
      alter column status set default 'active'::public.event_status;
  end if;
end $$;

alter table public.events
  add column if not exists description   text,
  add column if not exists location_text text,
  add column if not exists created_at    timestamptz not null default current_timestamp;

alter table public.events
  drop column if exists name,
  drop column if exists external_ids,
  drop column if exists dedup_hash;

-- ============================================================
-- SECTION 8: persons — restructure
-- ============================================================

-- FK persons.person_record_id → aportes(id) (nuevo en este schema)
do $$ begin
  if not exists (
    select 1 from information_schema.table_constraints
    where constraint_name = 'persons_person_record_id_foreign'
      and table_schema = 'public'
  ) then
    alter table public.persons
      add constraint persons_person_record_id_foreign
      foreign key (person_record_id) references public.aportes(id);
  end if;
end $$;

-- event_id era NOT NULL en 0004; en el nuevo schema puede ser nullable
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'persons'
      and column_name = 'event_id'
      and is_nullable = 'NO'
  ) then
    alter table public.persons alter column event_id drop not null;
  end if;
end $$;

-- sex: varchar check → integer
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'persons'
      and column_name = 'sex'
      and data_type in ('character varying', 'text')
  ) then
    alter table public.persons
      alter column sex type integer
        using case sex when 'M' then 1 when 'F' then 2 else null end;
  end if;
end $$;

-- status: varchar check → enum person_status
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'persons'
      and column_name = 'status'
      and data_type in ('character varying', 'text')
  ) then
    alter table public.persons
      alter column status type public.person_status
        using status::public.person_status,
      alter column status set default 'missing'::public.person_status;
  end if;
end $$;

alter table public.persons
  add column if not exists entity_type          public.entity_type,
  add column if not exists cedula_partial        varchar,
  add column if not exists cedula_partial_pattern public.cedula_partial_pattern,
  add column if not exists identity_kind         public.identity_kind not null default 'none',
  add column if not exists pii_provenance        public.pii_provenance not null default 'cleartext',
  add column if not exists name_truncated        boolean not null default false,
  add column if not exists trust_tier            public.trust_tier not null default 'D',
  add column if not exists dedup_confidence      public.dedup_confidence not null default 'low';

alter table public.persons
  drop column if exists verification_status,
  drop column if exists source_url;

-- full_name era NOT NULL en 0004; ahora nullable
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'persons'
      and column_name = 'full_name'
      and is_nullable = 'NO'
  ) then
    alter table public.persons alter column full_name drop not null;
  end if;
end $$;

-- ============================================================
-- SECTION 9: acopio_centers — restructure
-- ============================================================

-- FK acopio_centers.acopio_id → aportes(id) (nuevo)
do $$ begin
  if not exists (
    select 1 from information_schema.table_constraints
    where constraint_name = 'acopio_centers_acopio_id_foreign'
      and table_schema = 'public'
  ) then
    alter table public.acopio_centers
      add constraint acopio_centers_acopio_id_foreign
      foreign key (acopio_id) references public.aportes(id);
  end if;
end $$;

-- entity_type
alter table public.acopio_centers
  add column if not exists entity_type  public.entity_type,
  add column if not exists location_text text,
  add column if not exists coordinates  jsonb,
  add column if not exists trust_tier   public.trust_tier not null default 'D',
  add column if not exists contact_public text;

-- status: varchar check → enum acopio_status
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'acopio_centers'
      and column_name = 'status'
      and data_type in ('character varying', 'text')
  ) then
    alter table public.acopio_centers
      alter column status type public.acopio_status
        using status::public.acopio_status,
      alter column status set default 'unverified'::public.acopio_status;
  end if;
end $$;

alter table public.acopio_centers
  drop column if exists location,
  drop column if exists needs,
  drop column if exists last_verified_at,
  drop column if exists contact_hmac,
  drop column if exists contact_masked,
  drop column if exists capacity,
  drop column if exists dedup_hash;

-- event_id: era NOT NULL en 0004; ahora nullable
do $$ begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'acopio_centers'
      and column_name = 'event_id'
      and is_nullable = 'NO'
  ) then
    alter table public.acopio_centers alter column event_id drop not null;
  end if;
end $$;

-- ============================================================
-- SECTION 10: acopio_needs (tabla nueva)
-- ============================================================

create table if not exists public.acopio_needs (
  need_id    uuid primary key default gen_random_uuid(),
  acopio_id  uuid not null references public.acopio_centers(acopio_id),
  type       text not null,
  amount     jsonb,
  received   numeric,
  created_at timestamptz not null default current_timestamp,
  constraint acopio_needs_acopio_id_foreign foreign key (acopio_id) references public.acopio_centers(acopio_id)
);

-- ============================================================
-- SECTION 11: dedup_candidates — nuevo schema (referencia aportes no persons)
-- ============================================================

create table if not exists public.dedup_candidates (
  candidate_id    uuid primary key default gen_random_uuid(),
  left_aporte_id  uuid not null references public.aportes(id),
  right_aporte_id uuid not null references public.aportes(id),
  blocking_key    text not null,
  score           numeric not null,
  reasons         jsonb,
  priority        integer not null,
  touches_gold    boolean not null,
  decision        public.dedup_decision not null default 'pending',
  resolved_by     uuid,
  second_reviewer uuid,
  created_at      timestamptz not null default current_timestamp,
  resolved_at     timestamptz,
  constraint dedup_candidates_left_aporte_id_foreign  foreign key (left_aporte_id)  references public.aportes(id),
  constraint dedup_candidates_right_aporte_id_foreign foreign key (right_aporte_id) references public.aportes(id)
);

-- ============================================================
-- SECTION 12: gold_entities, gold_members, gold_history (tablas nuevas)
-- ============================================================

create table if not exists public.gold_entities (
  gold_id               uuid primary key default gen_random_uuid(),
  entity_type           public.entity_type not null,
  canonical_aporte_id   uuid not null,
  verification_status   public.verification_status not null default 'unverified',
  verified_by           uuid,
  verified_at           timestamptz,
  confidence_score      numeric not null,
  superseded_by         uuid references public.gold_entities(gold_id),
  created_at            timestamptz not null default current_timestamp,
  updated_at            timestamptz not null default current_timestamp,
  last_deduplicated_at  timestamptz,
  constraint gold_entities_superseded_by_foreign foreign key (superseded_by) references public.gold_entities(gold_id)
);

create table if not exists public.gold_members (
  gold_id      uuid not null references public.gold_entities(gold_id),
  aporte_id    uuid not null references public.aportes(id),
  via_candidate uuid references public.dedup_candidates(candidate_id),
  added_at     timestamptz not null default current_timestamp,
  primary key (gold_id, aporte_id),
  constraint gold_members_gold_id_foreign      foreign key (gold_id)      references public.gold_entities(gold_id),
  constraint gold_members_aporte_id_foreign    foreign key (aporte_id)    references public.aportes(id),
  constraint gold_members_via_candidate_foreign foreign key (via_candidate) references public.dedup_candidates(candidate_id)
);

create sequence if not exists public.gold_history_history_id_seq;

create table if not exists public.gold_history (
  history_id   bigint primary key default nextval('public.gold_history_history_id_seq'),
  gold_id      uuid not null references public.gold_entities(gold_id),
  action       public.gold_action not null,
  detail       jsonb,
  actor_kind   public.actor_kind not null,
  actor_id     uuid,
  via_candidate uuid references public.dedup_candidates(candidate_id),
  at           timestamptz not null default current_timestamp,
  constraint gold_history_gold_id_foreign       foreign key (gold_id)      references public.gold_entities(gold_id),
  constraint gold_history_via_candidate_foreign  foreign key (via_candidate) references public.dedup_candidates(candidate_id)
);

-- ============================================================
-- SECTION 13: quarantined_records (reemplaza quarantine_records de 0011)
-- ============================================================

create table if not exists public.quarantined_records (
  id                       uuid primary key default gen_random_uuid(),
  run_id                   uuid references public.scrape_runs(run_id),
  source_slug              text not null,
  source_url               text,
  reason_code              public.quarantine_reason_code not null,
  reason_detail            text,
  risk_level               public.risk_level not null,
  payload_preview_redacted text,
  payload_hash             varchar,
  pii_findings_summary     jsonb,
  review_status            public.review_status not null default 'pending',
  review_decision          text,
  retention_until          timestamptz,
  approved_at              timestamptz,
  quarantined_at           timestamptz not null default current_timestamp,
  constraint quarantined_records_run_id_foreign foreign key (run_id) references public.scrape_runs(run_id)
);

-- ============================================================
-- SECTION 14: reporter_contacts (tabla nueva — PII hash de denunciantes)
-- ============================================================

create table if not exists public.reporter_contacts (
  reporter_contact_id uuid primary key default gen_random_uuid(),
  person_record_id    uuid not null references public.persons(person_record_id),
  name_hmac           varchar,
  phone_hmac          varchar,
  email_hmac          varchar,
  cedula_hmac         varchar,
  retention_until     timestamptz not null,
  created_at          timestamptz not null default current_timestamp,
  constraint reporter_person_fk foreign key (person_record_id) references public.persons(person_record_id)
);

-- ============================================================
-- SECTION 15: Grants y RLS para roles existentes
-- Los grants de 0015 se perdieron cuando las tablas se restructuraron
-- fuera del sistema de migraciones. Se re-aplican aquí.
-- ============================================================

-- RLS en tablas nuevas (las restructuradas ya lo tenían; las nuevas no)
alter table public.aportes          enable row level security;
alter table public.dedup_candidates enable row level security;
alter table public.gold_entities    enable row level security;
alter table public.gold_members     enable row level security;
alter table public.gold_history     enable row level security;

-- -------------------------------------------------------
-- scraper_ingest
-- -------------------------------------------------------
grant select on public.sources         to scraper_ingest;
grant select on public.scrape_runs     to scraper_ingest;
grant select on public.raw_artifacts   to scraper_ingest;
grant insert, update, select on public.aportes to scraper_ingest;

drop policy if exists sources_ingest_select on public.sources;
drop policy if exists aportes_ingest_insert on public.aportes;
drop policy if exists aportes_ingest_update on public.aportes;
drop policy if exists aportes_ingest_select on public.aportes;

create policy sources_ingest_select on public.sources
  for select to scraper_ingest using (true);
create policy aportes_ingest_insert on public.aportes
  for insert to scraper_ingest with check (true);
create policy aportes_ingest_update on public.aportes
  for update to scraper_ingest using (true) with check (true);
create policy aportes_ingest_select on public.aportes
  for select to scraper_ingest using (true);

-- -------------------------------------------------------
-- consolidation_job — lectura
-- -------------------------------------------------------
grant select on public.aportes        to consolidation_job;
grant select on public.persons        to consolidation_job;
grant select on public.events         to consolidation_job;
grant select on public.acopio_centers to consolidation_job;
grant select on public.scrape_runs    to consolidation_job;
grant select on public.raw_artifacts  to consolidation_job;

-- consolidation_job — escritura consolidación
grant select, insert, update on public.dedup_candidates to consolidation_job;
grant select, insert, update on public.gold_entities    to consolidation_job;
grant select, insert, update on public.gold_members     to consolidation_job;
grant select, insert         on public.gold_history     to consolidation_job;
grant select, insert         on public.acopio_needs     to consolidation_job;
grant select, insert         on public.quarantined_records to consolidation_job;

-- RLS policies para consolidation_job (0015 las tenía sobre las tablas viejas)
drop policy if exists aportes_consolidation_select        on public.aportes;
drop policy if exists events_consolidation_select         on public.events;
drop policy if exists events_consolidation_insert         on public.events;
drop policy if exists events_consolidation_update         on public.events;
drop policy if exists acopio_centers_consolidation_select on public.acopio_centers;
drop policy if exists acopio_centers_consolidation_insert on public.acopio_centers;
drop policy if exists acopio_centers_consolidation_update on public.acopio_centers;
drop policy if exists dedup_candidates_consolidation_select on public.dedup_candidates;
drop policy if exists dedup_candidates_consolidation_insert on public.dedup_candidates;
drop policy if exists dedup_candidates_consolidation_update on public.dedup_candidates;

create policy aportes_consolidation_select on public.aportes
  for select to consolidation_job using (true);

create policy events_consolidation_select on public.events
  for select to consolidation_job using (true);
create policy events_consolidation_insert on public.events
  for insert to consolidation_job with check (true);
create policy events_consolidation_update on public.events
  for update to consolidation_job using (true) with check (true);

create policy acopio_centers_consolidation_select on public.acopio_centers
  for select to consolidation_job using (true);
create policy acopio_centers_consolidation_insert on public.acopio_centers
  for insert to consolidation_job with check (true);
create policy acopio_centers_consolidation_update on public.acopio_centers
  for update to consolidation_job using (true) with check (true);

create policy dedup_candidates_consolidation_select on public.dedup_candidates
  for select to consolidation_job using (true);
create policy dedup_candidates_consolidation_insert on public.dedup_candidates
  for insert to consolidation_job with check (true);
create policy dedup_candidates_consolidation_update on public.dedup_candidates
  for update to consolidation_job using (true) with check (true);

create policy gold_entities_consolidation_all on public.gold_entities
  for all to consolidation_job using (true) with check (true);
create policy gold_members_consolidation_all on public.gold_members
  for all to consolidation_job using (true) with check (true);
create policy gold_history_consolidation_insert on public.gold_history
  for insert to consolidation_job with check (true);

-- -------------------------------------------------------
-- service_role: acceso total a todas las tablas nuevas/restructuradas
-- -------------------------------------------------------
grant all privileges on public.scrape_runs                 to service_role;
grant all privileges on public.aportes                     to service_role;
grant all privileges on public.aportes_olc                 to service_role;
grant all privileges on public.gold_entities               to service_role;
grant all privileges on public.gold_members                to service_role;
grant all privileges on public.gold_history                to service_role;
grant all privileges on public.gold_history_history_id_seq to service_role;
grant all privileges on public.quarantined_records         to service_role;
grant all privileges on public.acopio_needs                to service_role;
grant all privileges on public.reporter_contacts           to service_role;

-- ============================================================
-- SECTION 16: Reload schema cache de PostgREST
-- ============================================================

notify pgrst, 'reload schema';

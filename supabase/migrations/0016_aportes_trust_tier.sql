-- Columnas de calidad de fuente en aportes para el winner-selection del consolidation
-- job (VZLA_DEDUP#91): menor trust_tier gana; desempate por fetched_at más reciente
-- y luego confidence_score mayor.
--
-- Mapeo A/B/C/D ↔ numérico (único en todo el sistema):
--   1 = A — fuente oficial (gobierno, institución pública)
--   2 = B — fuente verificada (ONG reconocida, medio de comunicación)
--   3 = C — fuente comunitaria / social
--   4 = D — fuente anónima / sin verificar
--
-- Compatibilidad con person_sources.trust_tier (0004):
--   person_sources usa {1, 2, 3} = {oficial, ONG, social/anónimo} — coincide con A/B/C.
--   aportes agrega D=4 para cubrir el caso anónimo/sin verificar del ingest.
--
-- Todas las columnas son nullable: compatibilidad hacia atrás con filas ya existentes
-- y con aportes que no vienen del pipeline de ingest (e.g., enviados por scrapers
-- personales sin trust_tier definido).

do $$ begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'aportes' and column_name = 'trust_tier'
  ) then
    alter table public.aportes
      add column trust_tier smallint check (trust_tier in (1, 2, 3, 4));
  end if;
end $$;

do $$ begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'aportes' and column_name = 'fetched_at'
  ) then
    alter table public.aportes
      add column fetched_at timestamptz;
  end if;
end $$;

do $$ begin
  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'aportes' and column_name = 'confidence_score'
  ) then
    alter table public.aportes
      add column confidence_score numeric(4, 3)
                                   check (confidence_score >= 0 and confidence_score <= 1);
  end if;
end $$;

comment on column public.aportes.trust_tier is
  '1=A oficial · 2=B verificado · 3=C comunitario · 4=D anónimo; menor = mayor confianza';
comment on column public.aportes.fetched_at is
  'Timestamp en que el scraper obtuvo el registro de la fuente (desempate en winner-selection)';
comment on column public.aportes.confidence_score is
  'Score de confianza del parser/normalizador (0.000–1.000); mayor = más confiable en el desempate';

-- Índice para el winner-selection: GROUP BY block_keys, ORDER BY trust_tier, fetched_at DESC, confidence_score DESC.
create index if not exists aportes_winner_selection_idx
  on public.aportes (entity_type, trust_tier, fetched_at desc, confidence_score desc)
  where consolidated_at is null;

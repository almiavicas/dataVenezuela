-- Índice UNIQUE no-parcial en aportes(source_id, external_id) para que el upsert
-- del ingest deduplique correctamente vía PostgREST.
--
-- Problema que resuelve:
--   El único índice único existente (aportes_scraper_external_unique_idx, 0001) es
--   PARCIAL: WHERE scraper_id IS NOT NULL AND external_id IS NOT NULL. PostgREST no
--   puede usar índices parciales en el Prefer: resolution=merge-duplicates; sin un
--   índice full, el upsert inserta duplicados silenciosamente y el watermark pierde
--   la garantía at-least-once (VZLA_DEDUP#39, VZLA_DEDUP#200).
--
-- Por qué no el índice existente:
--   aportes_scraper_external_unique_idx usa (scraper_id, external_id), donde scraper_id
--   es el UUID del perfil del scraper (0001). El nuevo patrón de ingest identifica la
--   fuente por source_id (FK a sources, 0001) — columna diferente, rol diferente.
--
-- Comportamiento con NULLs:
--   En Postgres, UNIQUE trata NULL como distinto de NULL, así que (NULL, 'foo') puede
--   coexistir con otro (NULL, 'foo'). El índice solo deduplica cuando ambos valores
--   son non-null, que es exactamente el contrato del exporter (siempre envía source_id
--   y external_id).
--
-- Uso en PostgREST:
--   POST /rest/v1/aportes?on_conflict=source_id,external_id
--   con Prefer: resolution=merge-duplicates

create unique index if not exists aportes_source_external_uniq
  on public.aportes (source_id, external_id);

comment on index public.aportes_source_external_uniq is
  'Dedup del ingest vía PostgREST on_conflict=source_id,external_id. NULLs múltiples permitidos; solo deduplica cuando ambos son non-null.';

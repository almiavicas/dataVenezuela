<!-- BEGIN:nextjs-agent-rules -->
# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` before writing any code. Heed deprecation notices.
<!-- END:nextjs-agent-rules -->

# Regla de oro: Spec-Driven Development

Cada cambio nace de un **spec pequeno** y se entrega en un **PR facil de leer** (un
proposito, pocos archivos). Antes de codear una feature:

1. Escribe/lee su spec en `docs/specs/` (plantilla en `docs/specs/TEMPLATE.md`).
2. Implementa en una rama `feat/<kebab>` (o `docs/<kebab>`), con
   **Conventional Commits** (`feat(scope): ...`).
3. El PR **referencia su spec** y cierra cumpliendo sus criterios de aceptacion,
   con tests.

Si una feature no cabe en un PR legible, partela en varios specs. Ver
`docs/specs/README.md`.

# Credenciales de roles de máquina (JWTs)

Los pipelines externos se autentican con JWTs firmados con el JWT Secret de Supabase
(HS256). Cada rol tiene su propio JWT de larga duración almacenado como GitHub Secret.
Para regenerar un JWT usá `node scripts/gen-consolidation-jwt.mjs` (o el equivalente
para cada rol) con `SUPABASE_JWT_SECRET` del dashboard de Supabase
(Settings → API → JWT Settings).

| Rol | GitHub Secret | Permisos |
|---|---|---|
| `scraper_ingest` | `SUPABASE_INGEST_JWT` | INSERT/UPDATE en `aportes`; SELECT en `sources` |
| `consolidation_job` | `SUPABASE_CONSOLIDATION_JWT` | SELECT en `aportes`, `persons`, `events`, `acopio_centers`; SELECT/INSERT/UPDATE en `dedup_candidates`, `gold_entities`, `gold_members`; SELECT/INSERT en `gold_history` |

Los grants y políticas RLS de cada rol están en:
- `scraper_ingest` → `supabase/migrations/0014_role_scraper_ingest.sql`
- `consolidation_job` → `supabase/migrations/0015_role_consolidation_job.sql` + `0018_schema_realignment.sql`

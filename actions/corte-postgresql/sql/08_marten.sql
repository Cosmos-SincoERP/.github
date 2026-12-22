-- 08_marten.sql · Event store de Marten por esquema: eventos, streams, archivados, tenants,
-- último valor de mt_events_sequence y número de proyecciones registradas.
-- Busca mt_events y mt_streams en todos los esquemas (cubre el multi-tenant por esquema).
-- Solo lectura. PG 13 a 18. Requiere psql (\gexec). Las columnas opcionales (is_archived,
-- tenant_id, seq_id) se usan solo si existen; si no, la celda sale vacía.
-- mt_events puede estar particionada (Marten 7+ con particionado de archivados): se cuenta la tabla
-- padre, que incluye todas sus particiones.
WITH tablas AS (
  SELECT n.nspname::text AS esquema, c.relname::text AS tabla, c.oid,
         has_table_privilege(c.oid, 'SELECT')
           AND NOT coalesce(row_security_active(c.oid), false) AS legible
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p')
     AND NOT c.relispartition
     AND c.relpersistence <> 't'
     AND c.relname IN ('mt_events', 'mt_streams', 'mt_event_progression')
),
esquemas AS (
  SELECT e.esquema,
         ev.oid AS ev_oid, coalesce(ev.legible, false) AS ev_ok,
         st.oid AS st_oid, coalesce(st.legible, false) AS st_ok,
         pr.oid AS pr_oid, coalesce(pr.legible, false) AS pr_ok
    FROM (SELECT DISTINCT esquema FROM tablas WHERE tabla IN ('mt_events', 'mt_streams')) AS e
    LEFT JOIN tablas ev ON ev.esquema = e.esquema AND ev.tabla = 'mt_events'
    LEFT JOIN tablas st ON st.esquema = e.esquema AND st.tabla = 'mt_streams'
    LEFT JOIN tablas pr ON pr.esquema = e.esquema AND pr.tabla = 'mt_event_progression'
),
columnas AS (
  SELECT a.attrelid AS oid, a.attname::text AS columna
    FROM pg_attribute a
   WHERE a.attrelid IN (SELECT oid FROM tablas) AND a.attnum > 0 AND NOT a.attisdropped
),
consultas AS (
  SELECT s.esquema, format(
    'SELECT %L::text AS esquema, %s::bigint AS eventos, %s::bigint AS max_seq_id, %s::bigint AS eventos_archivados, '
    '%s::bigint AS tenants_en_eventos, %s::bigint AS streams, %s::bigint AS streams_archivados, '
    '%s::bigint AS secuencia_last_value, %s::bigint AS proyecciones, %L::text AS nota',
    s.esquema,
    CASE WHEN s.ev_ok THEN format('(SELECT count(*) FROM %I.mt_events)', s.esquema) ELSE 'NULL' END,
    CASE WHEN s.ev_ok AND EXISTS (SELECT 1 FROM columnas WHERE oid = s.ev_oid AND columna = 'seq_id')
         THEN format('(SELECT max(seq_id) FROM %I.mt_events)', s.esquema) ELSE 'NULL' END,
    CASE WHEN s.ev_ok AND EXISTS (SELECT 1 FROM columnas WHERE oid = s.ev_oid AND columna = 'is_archived')
         THEN format('(SELECT count(*) FROM %I.mt_events WHERE is_archived)', s.esquema) ELSE 'NULL' END,
    CASE WHEN s.ev_ok AND EXISTS (SELECT 1 FROM columnas WHERE oid = s.ev_oid AND columna = 'tenant_id')
         THEN format('(SELECT count(DISTINCT tenant_id) FROM %I.mt_events)', s.esquema) ELSE 'NULL' END,
    CASE WHEN s.st_ok THEN format('(SELECT count(*) FROM %I.mt_streams)', s.esquema) ELSE 'NULL' END,
    CASE WHEN s.st_ok AND EXISTS (SELECT 1 FROM columnas WHERE oid = s.st_oid AND columna = 'is_archived')
         THEN format('(SELECT count(*) FROM %I.mt_streams WHERE is_archived)', s.esquema) ELSE 'NULL' END,
    format('(SELECT last_value FROM pg_sequences WHERE schemaname = %L AND sequencename = %L)',
           s.esquema, 'mt_events_sequence'),
    CASE WHEN s.pr_ok THEN format('(SELECT count(*) FROM %I.mt_event_progression)', s.esquema) ELSE 'NULL' END,
    nullif(concat_ws('; ',
      CASE WHEN s.ev_oid IS NULL THEN 'sin mt_events'
           WHEN NOT s.ev_ok THEN 'mt_events sin permiso SELECT o con RLS' END,
      CASE WHEN s.st_oid IS NULL THEN 'sin mt_streams'
           WHEN NOT s.st_ok THEN 'mt_streams sin permiso SELECT o con RLS' END,
      CASE WHEN s.pr_oid IS NOT NULL AND NOT s.pr_ok
           THEN 'mt_event_progression sin permiso SELECT o con RLS' END), '')
  ) AS q
  FROM esquemas s
)
SELECT coalesce(
  'SELECT * FROM (' || string_agg(q, E'\nUNION ALL\n' ORDER BY esquema) || E'\n) AS marten ORDER BY esquema',
  $q$SELECT NULL::text AS esquema, NULL::bigint AS eventos, NULL::bigint AS max_seq_id,
            NULL::bigint AS eventos_archivados, NULL::bigint AS tenants_en_eventos, NULL::bigint AS streams,
            NULL::bigint AS streams_archivados, NULL::bigint AS secuencia_last_value, NULL::bigint AS proyecciones,
            'no hay mt_events ni mt_streams en esta base'::text AS nota$q$)
FROM consultas
\gexec

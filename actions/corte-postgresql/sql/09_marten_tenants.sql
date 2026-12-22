-- 09_marten_tenants.sql · Eventos y streams de Marten por esquema y tenant_id (multi-tenant conjoined).
-- Solo usa las mt_events y mt_streams que tienen columna tenant_id y que el rol puede leer: si una
-- de las dos no es legible, su columna sale en 0 aquí y 08_marten lo dice en la nota.
-- Solo lectura. PG 13 a 18. Requiere psql (\gexec).
WITH tablas AS (
  SELECT n.nspname::text AS esquema, c.relname::text AS tabla
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p')
     AND NOT c.relispartition
     AND c.relpersistence <> 't'
     AND c.relname IN ('mt_events', 'mt_streams')
     AND has_table_privilege(c.oid, 'SELECT')
     AND NOT coalesce(row_security_active(c.oid), false)
     AND EXISTS (SELECT 1 FROM pg_attribute a
                  WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND a.attnum > 0 AND NOT a.attisdropped)
)
SELECT coalesce(
  E'SELECT esquema, tenant_id, sum(eventos)::bigint AS eventos, sum(streams)::bigint AS streams, NULL::text AS nota FROM (\n'
  || string_agg(
       CASE tabla
         WHEN 'mt_events' THEN
           format('SELECT %L::text AS esquema, tenant_id::text AS tenant_id, count(*)::bigint AS eventos, 0::bigint AS streams FROM %I.mt_events GROUP BY tenant_id',
                  esquema, esquema)
         ELSE
           format('SELECT %L::text AS esquema, tenant_id::text AS tenant_id, 0::bigint AS eventos, count(*)::bigint AS streams FROM %I.mt_streams GROUP BY tenant_id',
                  esquema, esquema)
       END,
       E'\nUNION ALL\n' ORDER BY esquema, tabla)
  || E'\n) AS x GROUP BY esquema, tenant_id ORDER BY esquema, tenant_id',
  $q$SELECT NULL::text AS esquema, NULL::text AS tenant_id, NULL::bigint AS eventos, NULL::bigint AS streams,
            'no hay mt_events ni mt_streams con tenant_id legibles en esta base'::text AS nota$q$)
FROM tablas
\gexec

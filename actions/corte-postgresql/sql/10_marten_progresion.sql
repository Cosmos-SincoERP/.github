-- 10_marten_progresion.sql · Progreso de las proyecciones asíncronas de Marten (mt_event_progression)
-- por esquema: nombre y último seq_id procesado. Después del restore, last_seq_id no debe pasar de
-- max_seq_id (08_marten) ni retroceder.
-- Solo lectura. PG 13 a 18. Requiere psql (\gexec). last_updated se lee con to_jsonb() porque no
-- existe en todas las versiones de Marten.
WITH tablas AS (
  SELECT n.nspname::text AS esquema
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p')
     AND NOT c.relispartition
     AND c.relpersistence <> 't'
     AND c.relname = 'mt_event_progression'
     AND has_table_privilege(c.oid, 'SELECT')
     AND NOT coalesce(row_security_active(c.oid), false)
)
SELECT coalesce(
  'SELECT * FROM (' || string_agg(
    format('SELECT %L::text AS esquema, p.name::text AS proyeccion, p.last_seq_id::bigint AS last_seq_id, '
           '(to_jsonb(p) ->> %L) AS ultima_actualizacion, NULL::text AS nota FROM %I.mt_event_progression p',
           esquema, 'last_updated', esquema),
    E'\nUNION ALL\n' ORDER BY esquema)
  || E'\n) AS progresion ORDER BY esquema, proyeccion',
  $q$SELECT NULL::text AS esquema, NULL::text AS proyeccion, NULL::bigint AS last_seq_id,
            NULL::text AS ultima_actualizacion,
            'no hay mt_event_progression legible en esta base'::text AS nota$q$)
FROM tablas
\gexec

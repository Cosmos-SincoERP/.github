-- 06_conteo_filas.sql · Conteo exacto (count(*)) de filas de cada tabla, por esquema.
-- Solo lectura. PG 13 a 18. Requiere psql (\gexec): la primera consulta arma un único SELECT con
-- UNION ALL a partir de pg_catalog y \gexec lo ejecuta, así sale un solo resultado.
-- Cuenta las tablas ordinarias, incluidas las particiones (es_particion = true); las tablas
-- particionadas padre no se cuentan para no duplicar. Una tabla sin permiso SELECT o con RLS
-- activo para el rol sale con filas vacías y la nota, en vez de contar de menos.
-- Las tablas grandes se recorren completas: córrelo fuera de horas pico o con el origen en solo lectura.
SELECT coalesce(
  'SELECT * FROM (' || string_agg(
    CASE
      WHEN NOT has_table_privilege(c.oid, 'SELECT') THEN
        format('SELECT %L::text AS esquema, %L::text AS tabla, %L::boolean AS es_particion, NULL::bigint AS filas, %L::text AS nota',
               n.nspname, c.relname, c.relispartition, 'sin permiso SELECT')
      WHEN coalesce(row_security_active(c.oid), false) THEN
        format('SELECT %L::text AS esquema, %L::text AS tabla, %L::boolean AS es_particion, NULL::bigint AS filas, %L::text AS nota',
               n.nspname, c.relname, c.relispartition, 'RLS activo para el rol: no se cuenta')
      ELSE
        format('SELECT %L::text AS esquema, %L::text AS tabla, %L::boolean AS es_particion, count(*)::bigint AS filas, NULL::text AS nota FROM %I.%I',
               n.nspname, c.relname, c.relispartition, n.nspname, c.relname)
    END,
    E'\nUNION ALL\n' ORDER BY n.nspname, c.relname)
  || E'\n) AS conteo ORDER BY esquema, tabla',
  $q$SELECT NULL::text AS esquema, NULL::text AS tabla, NULL::boolean AS es_particion, NULL::bigint AS filas,
            'la base no tiene tablas de usuario'::text AS nota$q$)
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relkind = 'r'
  AND c.relpersistence <> 't'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
  AND n.nspname !~ '^pg_(temp|toast_temp)_'
\gexec

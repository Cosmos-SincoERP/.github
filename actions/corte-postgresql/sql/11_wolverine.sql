-- 11_wolverine.sql · Sobres de Wolverine en cada esquema donde estén sus tablas:
--   inbox        wolverine_incoming_envelopes  total y por status (Incoming, Scheduled, Handled)
--   outbox       wolverine_outgoing_envelopes  total
--   dead letters wolverine_dead_letters        total y por message_type
-- Lo pendiente es el inbox que no está en Handled, todo el outbox y los dead letters.
-- Solo lectura. PG 13 a 18. Requiere psql (\gexec). No lee el cuerpo de los mensajes.
WITH tablas AS (
  SELECT n.nspname::text AS esquema, c.relname::text AS tabla, c.oid,
         has_table_privilege(c.oid, 'SELECT')
           AND NOT coalesce(row_security_active(c.oid), false) AS legible,
         CASE c.relname
           WHEN 'wolverine_incoming_envelopes' THEN 'inbox'
           WHEN 'wolverine_outgoing_envelopes' THEN 'outbox'
           ELSE 'dead letters'
         END AS rol,
         CASE c.relname
           WHEN 'wolverine_incoming_envelopes' THEN 'status'
           WHEN 'wolverine_dead_letters' THEN 'message_type'
         END AS columna_detalle
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p')
     AND NOT c.relispartition
     AND c.relpersistence <> 't'
     AND c.relname IN ('wolverine_incoming_envelopes', 'wolverine_outgoing_envelopes', 'wolverine_dead_letters')
),
consultas AS (
  SELECT t.esquema, t.tabla,
    CASE
      WHEN NOT t.legible THEN
        format('SELECT %L::text AS esquema, %L::text AS tabla, %L::text AS rol, NULL::text AS detalle, NULL::bigint AS filas, %L::text AS nota',
               t.esquema, t.tabla, t.rol, 'sin permiso SELECT o con RLS')
      ELSE
        format('SELECT %L::text AS esquema, %L::text AS tabla, %L::text AS rol, %L::text AS detalle, count(*)::bigint AS filas, NULL::text AS nota FROM %I.%I',
               t.esquema, t.tabla, t.rol, '(total)', t.esquema, t.tabla)
        || CASE WHEN EXISTS (SELECT 1 FROM pg_attribute a
                              WHERE a.attrelid = t.oid AND a.attname = t.columna_detalle
                                AND a.attnum > 0 AND NOT a.attisdropped)
             THEN format(E'\nUNION ALL\nSELECT %L::text, %L::text, %L::text, %s::text, count(*)::bigint, NULL::text FROM %I.%I GROUP BY %s',
                         t.esquema, t.tabla, t.rol,
                         format('%L || coalesce(%I::text, %L)', t.columna_detalle || '=', t.columna_detalle, '(nulo)'),
                         t.esquema, t.tabla, quote_ident(t.columna_detalle))
             ELSE '' END
    END AS q
  FROM tablas t
)
SELECT coalesce(
  'SELECT * FROM (' || string_agg(q, E'\nUNION ALL\n' ORDER BY esquema, tabla)
  || E'\n) AS wolverine ORDER BY esquema, tabla, detalle',
  $q$SELECT NULL::text AS esquema, NULL::text AS tabla, NULL::text AS rol, NULL::text AS detalle,
            NULL::bigint AS filas, 'no hay tablas de Wolverine en esta base'::text AS nota$q$)
FROM consultas
\gexec

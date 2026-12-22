-- 14_indices_texto.sql · Columnas y expresiones de índices que llevan collation (texto), con la
-- collation y la clase de operadores. Es lo que el catálogo dice sobre el orden de texto: las
-- consultas con ORDER BY no están en el catálogo (ver README).
-- depende_del_orden = true: índice btree cuyo orden cambia con la collation ("default" toma
-- datcollate de la base). No dependen del orden: C/POSIX/ucs_basic/pg_c_utf8, *_pattern_ops, hash, gin, gist.
-- Solo lectura. PG 13 a 18.
SELECT
  n.nspname                                    AS esquema,
  t.relname                                    AS tabla,
  ic.relname                                   AS indice,
  k.pos                                        AS posicion,
  pg_get_indexdef(i.indexrelid, k.pos, true)   AS columna_o_expresion,
  (i.indkey[k.pos - 1] = 0)                    AS es_expresion,
  co.collname                                  AS collation,
  opc.opcname                                  AS clase_operadores,
  am.amname                                    AS metodo,
  i.indisunique                                AS unico,
  i.indisprimary                               AS primaria,
  (am.amname = 'btree'
     AND co.collname NOT IN ('C', 'POSIX', 'ucs_basic', 'pg_c_utf8')
     AND opc.opcname NOT LIKE '%pattern_ops')  AS depende_del_orden
FROM pg_index i
JOIN pg_class ic     ON ic.oid = i.indexrelid
JOIN pg_class t      ON t.oid = i.indrelid
JOIN pg_namespace n  ON n.oid = t.relnamespace
JOIN pg_am am        ON am.oid = ic.relam
CROSS JOIN LATERAL generate_series(1, i.indnkeyatts) AS k(pos)
JOIN pg_collation co ON co.oid = i.indcollation[k.pos - 1]
LEFT JOIN pg_opclass opc ON opc.oid = i.indclass[k.pos - 1]
WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
  AND n.nspname !~ '^pg_(temp|toast_temp)_'
  AND t.relpersistence <> 't'
ORDER BY n.nspname, t.relname, ic.relname, k.pos;

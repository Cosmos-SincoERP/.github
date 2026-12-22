-- 00_base.sql · Identidad de la base: encoding, datcollate, datctype, proveedor de locale y tamaño.
-- Solo lectura. PG 13 a 18. Las columnas que no existen en todas las versiones
-- (datlocprovider, datlocale, datcollversion) se leen con to_jsonb() y salen vacías si no existen.
SELECT
  d.datname                                              AS base,
  pg_encoding_to_char(d.encoding)                        AS encoding,
  d.datcollate::text                                     AS datcollate,
  d.datctype::text                                       AS datctype,
  to_jsonb(d) ->> 'datlocprovider'                       AS datlocprovider,
  coalesce(to_jsonb(d) ->> 'datlocale',
           to_jsonb(d) ->> 'daticulocale')               AS datlocale,
  to_jsonb(d) ->> 'datcollversion'                       AS datcollversion,
  pg_get_userbyid(d.datdba)                              AS dueno,
  pg_database_size(d.oid)                                AS tamano_bytes,
  pg_size_pretty(pg_database_size(d.oid))                AS tamano,
  current_setting('server_version')                      AS version_servidor,
  current_setting('server_version_num')::int             AS version_num,
  current_setting('default_transaction_read_only')       AS sesion_solo_lectura,
  current_user::text                                     AS rol_inventario,
  to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS tomado_utc
FROM pg_database d
WHERE d.datname = current_database();

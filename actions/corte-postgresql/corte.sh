#!/usr/bin/env bash
# corte.sh · Mueve las bases de un contexto de su servidor PostgreSQL de origen al consolidado.
# Lo llama la acción compuesta `corte-postgresql` (action.yml), en el runner self-hosted del
# contexto. El procedimiento completo, con los pasos humanos (flag, redeploy, pruebas de humo),
# está en el runbook de corte de la épica de consolidación PostgreSQL de la plataforma.
#
# Fases:
#   ensayo            Pasos 4–6 hacia bases <prefijo_ensayo><destino>. No detiene servicios ni
#                     toca el origen; las diferencias de la validación son avisos.
#   migrar            Pasos 1–6: servicios a 0, drenado de Wolverine, origen en solo lectura,
#                     inventario del origen, dump, restore y validación. Cualquier diferencia falla.
#   verificar-origen  Después del redeploy: el origen no tiene conexiones de aplicaciones (A05)
#                     y sigue en solo lectura.
#   reabrir-origen    Rollback: quita el solo lectura del origen (A17).
#
# Credenciales: se leen del Key Vault con la identidad administrada de la VM, se enmascaran en el
# log y viajan a los contenedores solo por variables de entorno. Nunca se imprimen.
set -euo pipefail

: "${FASE:?}" "${ORIGEN_SERVIDOR:?}" "${ORIGEN_USUARIO:?}" "${ORIGEN_KEY_VAULT:?}" "${ORIGEN_SECRETO:?}"
: "${DESTINO_SERVIDOR:?}" "${DESTINO_ROL:?}" "${DESTINO_KEY_VAULT:?}" "${DESTINO_SECRETO:?}"
: "${BASES:?}" "${IMAGEN_POSTGRES:=postgres:18}" "${PREFIJO_ENSAYO:=ensayo_}" "${BORRAR_ENSAYO:=true}"
: "${SERVICIOS:=}" "${DIR_SCRIPTS:?}"

ORIGEN_HOST="${ORIGEN_SERVIDOR}.postgres.database.azure.com"
DESTINO_HOST="${DESTINO_SERVIDOR}.postgres.database.azure.com"
RESUMEN="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
TRABAJO="$(mktemp -d)"
chmod 700 "$TRABAJO"

# Los contenedores corren con el uid del runner, así que todo lo de $TRABAJO se borra sin sudo.
limpiar() {
  # Los dumps y los inventarios pueden tener datos: no quedan en el runner.
  rm -rf "$TRABAJO"
  unset PGPASSWORD_ORIGEN PGPASSWORD_DESTINO
}
trap limpiar EXIT

nombre_valido='^[A-Za-z0-9_.-]+$'
declare -a ORIGENES=() DESTINOS=()
for par in $BASES; do
  o="${par%%:*}"; d="${par#*:}"
  [[ "$o" =~ $nombre_valido && "$d" =~ $nombre_valido && "$par" == *:* ]] \
    || { echo "::error::Par de bases no válido: '$par' (formato origen:destino)."; exit 2; }
  ORIGENES+=("$o"); DESTINOS+=("$d")
done
[ "${#ORIGENES[@]}" -gt 0 ] || { echo "::error::No hay bases."; exit 2; }

# ─── Tiempos ────────────────────────────────────────────────────────────────
declare -a PASOS=()
paso_inicio=""
paso() { paso_inicio="$(date -u +%H:%M:%S)"; paso_t0=$(date +%s); echo "::group::$1"; paso_nombre="$1"; }
fin_paso() {
  local dur=$(( $(date +%s) - paso_t0 ))
  PASOS+=("| ${paso_nombre} | ${paso_inicio} | $(date -u +%H:%M:%S) | $((dur / 60))m $((dur % 60))s | ${1:-ok} |")
  echo "::endgroup::"
}
escribir_resumen() {
  {
    echo "### Corte PostgreSQL · fase \`${FASE}\`"
    echo
    echo "Origen \`${ORIGEN_SERVIDOR}\` → destino \`${DESTINO_SERVIDOR}\` como \`${DESTINO_ROL}\`. Horas en UTC."
    echo
    echo "| Paso | Inicio | Fin | Duración | Resultado |"
    echo "|---|---|---|---|---|"
    printf '%s\n' "${PASOS[@]}"
    echo
    if [ -f "$TRABAJO/validacion.md" ]; then cat "$TRABAJO/validacion.md"; fi
  } >> "$RESUMEN"
}
trap 'escribir_resumen; limpiar' EXIT

# ─── Credenciales ───────────────────────────────────────────────────────────
# secreto <variable> <key vault> <nombre>: deja el valor en la variable y lo enmascara. El valor no
# pasa por una sustitución de comandos: todo lo que la función escribe en stdout quedaría dentro.
secreto() {
  local -n destino_var="$1"
  destino_var="$(az keyvault secret show --vault-name "$2" --name "$3" --query value -o tsv)"
  [ -n "$destino_var" ] || { echo "::error::El secreto $3 de $2 está vacío o no se pudo leer."; exit 1; }
  echo "::add-mask::$destino_var"
}
paso "Credenciales del Key Vault"
az login --identity --output none
PGPASSWORD_ORIGEN=""; PGPASSWORD_DESTINO=""
secreto PGPASSWORD_ORIGEN "$ORIGEN_KEY_VAULT" "$ORIGEN_SECRETO"
secreto PGPASSWORD_DESTINO "$DESTINO_KEY_VAULT" "$DESTINO_SECRETO"
export PGPASSWORD_ORIGEN PGPASSWORD_DESTINO
docker pull -q "$IMAGEN_POSTGRES" >/dev/null
fin_paso

# ─── Cliente PostgreSQL en contenedor ───────────────────────────────────────
# pg <origen|destino> <comando...>: corre psql, pg_dump o pg_restore del cliente 18 con la
# contraseña de ese lado. La carpeta de trabajo es /w y los scripts de validación están en /sql.
pg() {
  local lado="$1"; shift
  local host usuario pass
  if [ "$lado" = origen ]; then host="$ORIGEN_HOST"; usuario="$ORIGEN_USUARIO"; pass="PGPASSWORD_ORIGEN"
  else host="$DESTINO_HOST"; usuario="$DESTINO_ROL"; pass="PGPASSWORD_DESTINO"; fi
  PGPASSWORD="${!pass}" docker run --rm --network host \
    --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e PGPASSWORD -e PGHOST="$host" -e PGUSER="$usuario" -e PGSSLMODE=require \
    -e PGCONNECT_TIMEOUT=20 -e PGAPPNAME="corte-postgresql" -e PGOPTIONS="${PGOPTIONS_EXTRA:-}" \
    -v "$TRABAJO:/w" -v "$DIR_SCRIPTS/sql:/sql:ro" -w /w "$IMAGEN_POSTGRES" "$@"
}
sql_origen()  { pg origen  psql -X -w -q -v ON_ERROR_STOP=1 -A -t -d "$1" -c "$2"; }
sql_destino() { pg destino psql -X -w -q -v ON_ERROR_STOP=1 -A -t -d "$1" -c "$2"; }

destino_de() { # nombre de la base de destino según la fase
  if [ "$FASE" = ensayo ]; then echo "${PREFIJO_ENSAYO}$1"; else echo "$1"; fi
}

# ─── Pasos ──────────────────────────────────────────────────────────────────
detener_servicios() {
  paso "1 · Servicios a 0 réplicas"
  [ -n "$SERVICIOS" ] || { echo "::error::La fase migrar necesita la lista de servicios."; exit 2; }
  for s in $SERVICIOS; do
    docker service inspect "$s" >/dev/null || { echo "::error::No existe el servicio $s."; exit 1; }
  done
  # En orden: el primero de la lista se detiene primero (Buzón en OPP, A12).
  for s in $SERVICIOS; do
    echo "Escalando $s a 0"
    docker service scale --detach "$s=0" >/dev/null
    for _ in $(seq 1 60); do
      [ -z "$(docker service ps "$s" --filter desired-state=running -q)" ] \
        && [ -z "$(docker ps -q --filter "label=com.docker.swarm.service.name=$s")" ] && break
      sleep 5
    done
    [ -z "$(docker ps -q --filter "label=com.docker.swarm.service.name=$s")" ] \
      || { echo "::error::$s sigue con contenedores después de 5 minutos."; exit 1; }
  done
  docker service ls --format '{{.Name}} {{.Replicas}}' | grep -F -f <(printf '%s\n' $SERVICIOS)
  fin_paso
}

verificar_drenado() {
  paso "2 · Drenado de Wolverine"
  local pendientes=0
  for o in "${ORIGENES[@]}"; do
    pg origen psql -X -w -q -v ON_ERROR_STOP=1 --csv -d "$o" -f /sql/11_wolverine.sql -o "/w/drenado_$o.csv"
    # Columnas: esquema,tabla,rol,detalle,filas,nota. Pendiente = outbox, o inbox en Incoming.
    local n
    n="$(awk -F, 'NR>1 && (($3=="outbox" && $4=="(total)") || ($3=="inbox" && $4=="status=Incoming")) {s+=$5} END {print s+0}' "$TRABAJO/drenado_$o.csv")"
    echo "$o: $n sobres pendientes"
    pendientes=$((pendientes + n))
  done
  [ "$pendientes" -eq 0 ] || { echo "::error::Quedan $pendientes sobres sin enviar. Sube el servicio, deja que drene y vuelve a correr."; fin_paso "falló: $pendientes pendientes"; exit 1; }
  fin_paso "outbox 0, inbox Incoming 0"
}

origen_solo_lectura() {
  paso "3 · Origen en solo lectura"
  for o in "${ORIGENES[@]}"; do
    sql_origen postgres "ALTER DATABASE \"$o\" SET default_transaction_read_only = on" >/dev/null
    sql_origen postgres "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE datname = '$o' AND pid <> pg_backend_pid()" \
      | sed "s/^/$o: conexiones cerradas: /"
    [ "$(sql_origen "$o" 'SHOW default_transaction_read_only')" = on ] \
      || { echo "::error::$o no quedó en solo lectura."; exit 1; }
  done
  fin_paso
}

inventario() { # inventario <origen|destino> <etiqueta> <bases...>
  local lado="$1" etiqueta="$2"; shift 2
  if ! pg "$lado" bash /sql/inventario.sh -e "$etiqueta" -o /w/inventario "$@"; then
    # Los .err tienen el mensaje de libpq o del SQL (sin contraseñas): se muestran antes de fallar.
    find "$TRABAJO/inventario/$etiqueta" -name '*.err' -exec sh -c 'echo "--- $1"; head -5 "$1"' _ {} \;
    echo "::error::El inventario de $lado falló."; exit 1
  fi
}

dump() {
  paso "4 · Dump con cliente $(docker run --rm "$IMAGEN_POSTGRES" pg_dump --version | awk '{print $3}')"
  for o in "${ORIGENES[@]}"; do
    pg origen pg_dump -Fc --no-owner --no-acl -d "$o" -f "/w/$o.dump"
    echo "$o: $(du -h "$TRABAJO/$o.dump" | cut -f1)"
  done
  fin_paso
}

restaurar() {
  paso "5 · Restore sin --create"
  for i in "${!ORIGENES[@]}"; do
    local o="${ORIGENES[$i]}" d; d="$(destino_de "${DESTINOS[$i]}")"
    # La base la creó Terraform (o el administrador, en el ensayo) y debe estar vacía.
    local objetos
    objetos="$(sql_destino "$d" "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname NOT IN ('pg_catalog','information_schema') AND n.nspname NOT LIKE 'pg_toast%'
        AND NOT EXISTS (SELECT 1 FROM pg_depend e WHERE e.classid = 'pg_class'::regclass AND e.objid = c.oid AND e.deptype = 'e')")"
    [ "$objetos" = 0 ] || { echo "::error::$d no está vacía ($objetos objetos). No se restaura encima."; exit 1; }
    # Las extensiones las creó el administrador (roles.sql); se omiten del dump.
    pg destino sh -c "pg_restore -l '/w/$o.dump' | grep -v -E ' EXTENSION - | COMMENT - EXTENSION ' > '/w/$o.lista'"
    pg destino pg_restore --no-owner --no-acl --exit-on-error --single-transaction \
      -L "/w/$o.lista" -d "$d" "/w/$o.dump"
    sql_destino "$d" "ANALYZE" >/dev/null
    echo "$o → $d: restaurada"
  done
  fin_paso
}

validar() { # validar <estricto: true|false>
  paso "6 · Validación contra el inventario"
  local estricto="$1" diferencias=0
  local -a destinos_reales=()
  for d in "${DESTINOS[@]}"; do destinos_reales+=("$(destino_de "$d")"); done
  inventario destino destino "${destinos_reales[@]}"
  {
    echo "#### Validación"
    echo
    echo "| Origen → destino | datcollate / datctype | 06 | 08 | 09 | 10 | 11 | 14 |"
    echo "|---|---|---|---|---|---|---|---|"
  } > "$TRABAJO/validacion.md"
  for i in "${!ORIGENES[@]}"; do
    local o="${ORIGENES[$i]}" d="${destinos_reales[$i]}" fila coll
    coll="$(awk -F, 'NR==2 {print $3" / "$4}' "$TRABAJO/inventario/destino/$d/00_base.csv")"
    [ "$coll" = "es_ES.utf8 / es_ES.utf8" ] || { diferencias=$((diferencias + 1)); coll="**$coll**"; }
    fila="| \`$o\` → \`$d\` | $coll |"
    for n in 06 08 09 10 11 14; do
      local a b
      a="$(ls "$TRABAJO/inventario/origen/$o/${n}_"*.csv)"; b="$(ls "$TRABAJO/inventario/destino/$d/${n}_"*.csv)"
      if diff -q <(sort "$a") <(sort "$b") >/dev/null; then fila+=" igual |"
      else
        local lineas; lineas="$(diff <(sort "$a") <(sort "$b") | grep -c '^[<>]' || true)"
        fila+=" **difiere ($lineas)** |"; diferencias=$((diferencias + 1))
      fi
    done
    echo "$fila" >> "$TRABAJO/validacion.md"
  done
  cat "$TRABAJO/validacion.md"
  if [ "$diferencias" -gt 0 ]; then
    if [ "$estricto" = true ]; then
      fin_paso "falló: $diferencias diferencias"
      echo "::error::La validación encontró $diferencias diferencias. No actives el flag: rollback (runbook, sección 7)."
      exit 1
    fi
    echo "::warning::$diferencias diferencias. En el ensayo el origen sigue recibiendo escrituras entre el inventario y el dump, así que pueden ser esperables: revísalas."
    fin_paso "$diferencias diferencias (aviso)"
  else
    fin_paso "sin diferencias"
  fi
}

borrar_ensayo() {
  paso "Borrar las bases de ensayo"
  for d in "${DESTINOS[@]}"; do
    sql_destino postgres "DROP DATABASE IF EXISTS \"${PREFIJO_ENSAYO}${d}\" WITH (FORCE)" >/dev/null
    echo "${PREFIJO_ENSAYO}${d}: borrada"
  done
  fin_paso
}

# ─── Fases ──────────────────────────────────────────────────────────────────
case "$FASE" in
  ensayo)
    paso "Inventario del origen"; inventario origen origen "${ORIGENES[@]}"; fin_paso
    dump
    restaurar
    validar false
    if [ "$BORRAR_ENSAYO" = true ]; then borrar_ensayo; fi
    ;;
  migrar)
    detener_servicios
    verificar_drenado
    origen_solo_lectura
    paso "Inventario del origen en solo lectura"; inventario origen origen "${ORIGENES[@]}"; fin_paso
    dump
    restaurar
    validar true
    ;;
  verificar-origen)
    paso "Origen sin conexiones de aplicaciones (A05)"
    lista="$(printf "'%s'," "${ORIGENES[@]}")"; lista="${lista%,}"
    conexiones="$(sql_origen postgres "SELECT coalesce(string_agg(datname || ' · ' || usename || ' · ' || coalesce(nullif(application_name,''),'(sin nombre)'), E'\n'), '')
      FROM pg_stat_activity WHERE datname IN ($lista) AND backend_type = 'client backend' AND pid <> pg_backend_pid()")"
    for o in "${ORIGENES[@]}"; do
      [ "$(sql_origen "$o" 'SHOW default_transaction_read_only')" = on ] || { echo "::error::$o ya no está en solo lectura."; exit 1; }
    done
    if [ -n "$conexiones" ]; then
      echo "$conexiones"; fin_paso "falló: hay conexiones"
      echo "::error::El origen todavía tiene conexiones. Falta redesplegar algún stack (A05)."; exit 1
    fi
    echo "Sin conexiones de clientes en ${ORIGENES[*]}; todas en solo lectura."
    fin_paso "sin conexiones; sigue en solo lectura"
    ;;
  reabrir-origen)
    paso "Rollback · quitar el solo lectura del origen"
    for o in "${ORIGENES[@]}"; do
      sql_origen postgres "ALTER DATABASE \"$o\" RESET default_transaction_read_only" >/dev/null
      echo "$o: default_transaction_read_only = $(sql_origen "$o" 'SHOW default_transaction_read_only')"
    done
    fin_paso
    ;;
  *) echo "::error::Fase no válida: $FASE"; exit 2 ;;
esac

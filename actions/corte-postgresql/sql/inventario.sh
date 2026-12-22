#!/usr/bin/env bash
# inventario.sh · Corre los .sql de esta carpeta contra una lista de bases, en solo lectura.
# Cosmos-SincoERP/Plataforma#61.
#
# La conexión sale solo de las variables de entorno de libpq: PGHOST, PGPORT, PGUSER y
# PGPASSWORD o PGPASSFILE (o PGSERVICE). Este script no recibe ni guarda credenciales ni hosts.
# PGSSLMODE es require si no viene definido.
set -euo pipefail

uso() {
  cat <<'TXT'
Uso: inventario.sh -e ETIQUETA [-o CARPETA] [-f csv|texto] [-l ARCHIVO] [BASE ...]

  -e ETIQUETA  Nombre de la corrida, sin host real. Ej.: dev-opp, prod-contabilidad.
  -o CARPETA   Carpeta de resultados. Por defecto: ./resultados
  -f FORMATO   csv (por defecto) o texto.
  -l ARCHIVO   Archivo con una base por línea (las líneas vacías y las que empiezan con # se ignoran).
  BASE ...     Bases a inventariar; se suman a las de -l.

Resultado: CARPETA/ETIQUETA/BASE/NN_categoria.csv (o .txt), y CARPETA/ETIQUETA/resumen.txt.
Las bases de un mismo servidor van en una corrida; cada servidor es otra corrida con su PGHOST.
TXT
}

dir_sql="$(cd "$(dirname "$0")" && pwd)"
etiqueta=""
carpeta="./resultados"
formato="csv"
lista=""
bases=()

while getopts ":e:o:f:l:h" opt; do
  case "$opt" in
    e) etiqueta="$OPTARG" ;;
    o) carpeta="$OPTARG" ;;
    f) formato="$OPTARG" ;;
    l) lista="$OPTARG" ;;
    h) uso; exit 0 ;;
    *) uso >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))

if [ -n "$lista" ]; then
  [ -r "$lista" ] || { echo "No se puede leer la lista: $lista" >&2; exit 2; }
  while IFS= read -r linea || [ -n "$linea" ]; do
    linea="${linea%%#*}"
    linea="$(printf '%s' "$linea" | tr -d '[:space:]')"
    [ -n "$linea" ] && bases+=("$linea")
  done < "$lista"
fi
if [ "$#" -gt 0 ]; then
  bases+=("$@")
fi

nombre_valido='^[A-Za-z0-9_.-]+$'
[ -n "$etiqueta" ] || { echo "Falta -e ETIQUETA." >&2; uso >&2; exit 2; }
[[ "$etiqueta" =~ $nombre_valido ]] || { echo "Etiqueta no válida: usa letras, números, punto, guion o guion bajo." >&2; exit 2; }
[ "${#bases[@]}" -gt 0 ] || { echo "No hay bases para inventariar." >&2; uso >&2; exit 2; }
for b in "${bases[@]}"; do
  # Un nombre con "=" o "://" haría que psql lo tome como cadena de conexión.
  [[ "$b" =~ $nombre_valido ]] || { echo "Nombre de base no válido: $b" >&2; exit 2; }
done
case "$formato" in
  csv)   ext="csv"; opciones_formato=(--csv) ;;
  texto) ext="txt"; opciones_formato=(-P pager=off -P null='(nulo)') ;;
  *) echo "Formato no válido: $formato (csv o texto)." >&2; exit 2 ;;
esac
if [ -z "${PGHOST:-}" ] && [ -z "${PGSERVICE:-}" ]; then
  echo "Define PGHOST (o PGSERVICE) y las demás variables de libpq antes de correr." >&2
  exit 2
fi
command -v psql >/dev/null || { echo "No se encontró psql en el PATH." >&2; exit 2; }
version_psql="$(psql --version | awk '{print $3}')"
if [ "${version_psql%%.*}" -lt 12 ] 2>/dev/null; then
  echo "Se necesita psql 12 o superior (tienes $version_psql)." >&2
  exit 2
fi

export PGSSLMODE="${PGSSLMODE:-require}"
export PGCONNECT_TIMEOUT="${PGCONNECT_TIMEOUT:-15}"
export PGAPPNAME="inventario-postgresql"
# Toda transacción de la sesión es de solo lectura; cualquier escritura falla en el servidor.
export PGOPTIONS="${PGOPTIONS:-} -c default_transaction_read_only=on -c search_path=pg_catalog"

shopt -s nullglob
archivos_sql=("$dir_sql"/[0-9][0-9]_*.sql)
[ "${#archivos_sql[@]}" -gt 0 ] || { echo "No hay archivos .sql en $dir_sql" >&2; exit 2; }

destino="$carpeta/$etiqueta"
mkdir -p "$destino"
resumen="$destino/resumen.txt"
{
  echo "etiqueta: $etiqueta"
  echo "inicio_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "psql: $version_psql"
  echo "formato: $formato"
  echo
} > "$resumen"

fallas=0
for base in "${bases[@]}"; do
  echo "== $base"
  dir_base="$destino/$base"
  mkdir -p "$dir_base"

  # Antes de leer nada, confirma que la sesión quedó en solo lectura.
  if ! ro="$(psql -X -w -q -A -t -d "$base" -c 'SHOW default_transaction_read_only' 2>"$dir_base/conexion.err")"; then
    echo "   no se pudo conectar (ver $dir_base/conexion.err)"
    echo "$base conexion ERROR" >> "$resumen"
    fallas=$((fallas + 1))
    continue
  fi
  rm -f "$dir_base/conexion.err"
  if [ "$ro" != "on" ]; then
    echo "   la sesión no quedó en solo lectura (default_transaction_read_only=$ro); se omite"
    echo "$base solo_lectura ERROR" >> "$resumen"
    fallas=$((fallas + 1))
    continue
  fi

  for sql in "${archivos_sql[@]}"; do
    nombre="$(basename "$sql" .sql)"
    salida="$dir_base/$nombre.$ext"
    errores="$dir_base/$nombre.err"
    if psql -X -w -q -v ON_ERROR_STOP=1 "${opciones_formato[@]}" -d "$base" -f "$sql" -o "$salida" 2>"$errores"; then
      estado="ok"
    else
      estado="ERROR"
      fallas=$((fallas + 1))
    fi
    [ -s "$errores" ] || rm -f "$errores"
    printf '   %-28s %s\n' "$nombre" "$estado"
    echo "$base $nombre $estado" >> "$resumen"
  done
done

echo >> "$resumen"
echo "fin_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$resumen"
echo "fallas: $fallas" >> "$resumen"
echo "Resultados en $destino (fallas: $fallas)"
[ "$fallas" -eq 0 ]

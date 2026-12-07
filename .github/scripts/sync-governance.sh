#!/usr/bin/env bash
# Sync governance: propaga dependabot.yml y referencias `uses:` a repos consumidores.
# Invocado por .github/workflows/sync-governance.yml.
#
# Variables de entorno requeridas:
#   GH_TOKEN     — token con contents:write + pull-requests:write en los repos destino
#   SYNC_SHA     — SHA del commit en este repo que disparó el sync
#   DRY_RUN      — "true" para no abrir PRs (default false)
#   TARGET_REPO  — nombre de repo (sin owner) para filtrar; vacío = todos
#   ONLY         — all | dependabot | uses | security-checks

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-render.sh
source "$SCRIPT_DIR/lib-render.sh"

# ─── Config ──────────────────────────────────────────────────────────────────
ORG="Cosmos-SincoERP"
SELF_REPO="$ORG/.github"
OLD_REUSABLES="$ORG/Cosmos.PlatformWorkflows"
NEW_REUSABLES="$SELF_REPO"
MANIFEST="docs/repos-manifest.yml"
TEMPLATES_DIR="docs/templates"
# Una sola rama por repo consumidor, reescrita desde main en cada sync: el sync
# escribe el estado deseado completo, así que el PR más nuevo siempre contiene a
# los anteriores. Con una rama por SHA cada sync abría un PR nuevo y ninguno se
# cerraba; los que quedan de ese esquema (prefijo LEGACY) se cierran al procesar
# el repo. Cuando main ya está al día, el PR abierto se cierra y la rama se borra.
BRANCH_NAME="chore/sync-governance"
LEGACY_BRANCH_PREFIX="chore/sync-governance-"
COMMIT_MSG_BASE="chore(governance): sync from $SELF_REPO@${SYNC_SHA:0:7}"
WORK_DIR="/tmp/sync-governance-work"

DRY_RUN="${DRY_RUN:-false}"
TARGET_REPO="${TARGET_REPO:-}"
ONLY="${ONLY:-all}"

# ─── Estadísticas ────────────────────────────────────────────────────────────
declare -i COUNT_PROCESSED=0
declare -i COUNT_PR_OPENED=0
declare -i COUNT_PR_UPDATED=0
declare -i COUNT_PR_CLOSED=0
declare -i COUNT_UP_TO_DATE=0
declare -i COUNT_FAILED=0
declare -a FAILED_REPOS=()

# ─── Funciones de utilidad ───────────────────────────────────────────────────

log()    { echo "[$(date +%H:%M:%S)] $*"; }
fail()   { log "ERROR: $*" >&2; }
section(){ echo; echo "═══ $* ═══"; }

# ─── Ciclo de vida de los PRs del sync ───────────────────────────────────────

sync_link() { echo "[\`$SELF_REPO@${SYNC_SHA:0:7}\`](https://github.com/$SELF_REPO/commit/$SYNC_SHA)"; }

comment_up_to_date() {
  echo "Cerrado por el sync de gobernanza: \`main\` ya refleja $(sync_link), así que este PR no aporta cambios."
}

comment_superseded() {
  echo "Reemplazado por #$1: el sync de gobernanza mantiene un solo PR por repo, en la rama \`$BRANCH_NAME\`, con el estado completo de las plantillas."
}

# Borra una rama del bot en el repo destino. Que ya no exista (borrada al
# mergear, o nunca creada) no es un error.
delete_branch() {
  local owner_repo="$1" branch="$2"
  gh api -X DELETE "repos/$owner_repo/git/refs/heads/$branch" >/dev/null 2>&1 || true
}

# Cierra un PR del sync con un comentario y borra su rama.
# En DRY_RUN solo informa (y cuenta) lo que cerraría.
# Args: owner_repo, pr_number, branch, comment
close_sync_pr() {
  local owner_repo="$1" pr="$2" branch="$3" comment="$4"
  if [ "$DRY_RUN" = "true" ]; then
    log "  → DRY-RUN: cerraría PR #$pr ($branch)"
    COUNT_PR_CLOSED+=1
    return 0
  fi
  if gh pr close "$pr" --repo "$owner_repo" --comment "$comment" >/dev/null 2>&1; then
    delete_branch "$owner_repo" "$branch"
    log "  ✓ PR #$pr cerrado ($branch)"
    COUNT_PR_CLOSED+=1
  else
    fail "No se pudo cerrar el PR #$pr en $owner_repo"
    COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (close PR #$pr failed)")
  fi
}

# Cierra los PRs abiertos del esquema anterior, una rama por SHA.
# Args: owner_repo, comment
close_legacy_prs() {
  local owner_repo="$1" comment="$2" legacy pr branch
  if ! legacy="$(gh pr list --repo "$owner_repo" --state open --limit 500 \
        --json number,headRefName \
        --jq ".[] | select(.headRefName | startswith(\"$LEGACY_BRANCH_PREFIX\")) | \"\(.number) \(.headRefName)\"" 2>&1)"; then
    fail "No se pudieron listar los PRs de $owner_repo: $legacy"
    COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (list legacy PRs failed)")
    return 0
  fi
  while read -r pr branch; do
    [ -z "$pr" ] && continue
    close_sync_pr "$owner_repo" "$pr" "$branch" "$comment"
  done <<< "$legacy"
}

# main ya refleja las plantillas: cierra el PR de la rama fija si sigue abierto
# y borra la rama (también la que quedó tras un merge sin auto-delete).
# Args: owner_repo
close_current_pr() {
  local owner_repo="$1" pr
  pr="$(gh pr list --repo "$owner_repo" --head "$BRANCH_NAME" --state open \
        --json number --jq '.[0].number // empty' 2>/dev/null || true)"
  if [ -n "$pr" ]; then
    close_sync_pr "$owner_repo" "$pr" "$BRANCH_NAME" "$(comment_up_to_date)"
  elif [ "$DRY_RUN" != "true" ]; then
    delete_branch "$owner_repo" "$BRANCH_NAME"
  fi
}

# render_dependabot, fetch_remote_file y list_remote_workflows viven en
# lib-render.sh (source-eada arriba), compartidas con drift-check y create-repo.

# ─── Lógica principal por repo ───────────────────────────────────────────────

# Procesa un repo: detecta cambios necesarios y aplica si !DRY_RUN.
# Args: name, stack, consumes (csv), terraform_directory, docker_dirs_csv
process_repo() {
  local name="$1" stack="$2" consumes="$3" terraform_directory="$4" docker_dirs_csv="${5:-}"
  local owner_repo="$ORG/$name"

  section "$owner_repo (stack=$stack, consumes=[$consumes])"

  # Verificar acceso al repo
  if ! gh api "repos/$owner_repo" --jq '.name' >/dev/null 2>&1; then
    fail "No accesible: $owner_repo (¿token con permisos? ¿repo existe?)"
    COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (no accesible)")
    return 0
  fi

  local repo_workdir="$WORK_DIR/$name"
  rm -rf "$repo_workdir"
  mkdir -p "$repo_workdir"

  local has_changes=false
  local change_summary=()

  # ─ Cambio 1: dependabot.yml ──────────────────────────────────────────────
  if [[ ",$consumes," == *,dependabot,* ]] && [[ "$ONLY" == "all" || "$ONLY" == "dependabot" ]]; then
    local desired current
    desired="$(render_dependabot "$stack" "$terraform_directory" "$docker_dirs_csv")" || { COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (template error)"); return 0; }
    current="$(fetch_remote_file "$owner_repo" ".github/dependabot.yml")"

    if [ "$desired" != "$current" ]; then
      mkdir -p "$repo_workdir/.github"
      echo "$desired" > "$repo_workdir/.github/dependabot.yml"
      has_changes=true
      change_summary+=("- \`.github/dependabot.yml\`: adopted managed template (stack=\`$stack\`)")
      log "  ✎ dependabot.yml difiere — marcado para cambio"
    else
      log "  ✓ dependabot.yml al día"
    fi
  fi

  # ─ Cambio 2: security-checks.yml ─────────────────────────────────────────
  # Cuando un repo consume reusables, debe tener el workflow security-checks
  # (que invoca dependency-review + secret-scan). Es un archivo fijo, idéntico
  # en todos los repos; se trata como template gestionado.
  if [[ ",$consumes," == *,reusables,* ]] && [[ "$ONLY" == "all" || "$ONLY" == "security-checks" ]]; then
    local desired_sec current_sec
    desired_sec="$(cat "$TEMPLATES_DIR/security-checks.yml")"
    current_sec="$(fetch_remote_file "$owner_repo" ".github/workflows/security-checks.yml")"

    if [ "$desired_sec" != "$current_sec" ]; then
      mkdir -p "$repo_workdir/.github/workflows"
      echo "$desired_sec" > "$repo_workdir/.github/workflows/security-checks.yml"
      has_changes=true
      change_summary+=("- \`.github/workflows/security-checks.yml\`: adopted managed template")
      log "  ✎ security-checks.yml difiere — marcado para cambio"
    else
      log "  ✓ security-checks.yml al día"
    fi
  fi

  # ─ Cambio 3: uses: en workflows ──────────────────────────────────────────
  if [[ ",$consumes," == *,reusables,* ]] && [[ "$ONLY" == "all" || "$ONLY" == "uses" ]]; then
    local workflows
    workflows="$(list_remote_workflows "$owner_repo")"

    while IFS= read -r wf; do
      [ -z "$wf" ] && continue
      local content updated
      content="$(fetch_remote_file "$owner_repo" ".github/workflows/$wf")"
      [ -z "$content" ] && continue

      # Reemplazo: Cosmos-SincoERP/Cosmos.PlatformWorkflows/ → Cosmos-SincoERP/.github/
      updated="$(echo "$content" | sed "s|$OLD_REUSABLES/.github/workflows/|$NEW_REUSABLES/.github/workflows/|g")"

      if [ "$content" != "$updated" ]; then
        mkdir -p "$repo_workdir/.github/workflows"
        echo "$updated" > "$repo_workdir/.github/workflows/$wf"
        has_changes=true
        change_summary+=("- \`.github/workflows/$wf\`: reusables path → \`$NEW_REUSABLES\`")
        log "  ✎ $wf difiere — marcado para cambio"
      fi
    done <<< "$workflows"
  fi

  # ─ Aplicar cambios ───────────────────────────────────────────────────────
  if ! $has_changes; then
    log "  → ya al día (sin cambios pendientes)"
    close_current_pr "$owner_repo"
    close_legacy_prs "$owner_repo" "$(comment_up_to_date)"
    COUNT_UP_TO_DATE+=1
    COUNT_PROCESSED+=1
    return 0
  fi

  if [ "$DRY_RUN" = "true" ]; then
    log "  → DRY-RUN: ${#change_summary[@]} cambio(s) detectado(s), no se abre PR"
    for line in "${change_summary[@]}"; do log "      $line"; done
    close_legacy_prs "$owner_repo" "(dry-run)"
    COUNT_PROCESSED+=1
    return 0
  fi

  apply_changes "$owner_repo" "$repo_workdir" "${change_summary[@]}"
  COUNT_PROCESSED+=1
}

# Clona, escribe, commitea, pushea y abre/actualiza PR.
# Args: owner_repo, workdir, ...summary_lines
apply_changes() {
  local owner_repo="$1"; shift
  local workdir="$1"; shift
  local summary=("$@")

  local clone_dir="$workdir/.clone"
  rm -rf "$clone_dir"

  # Clone (depth 1 para velocidad; el bot solo necesita HEAD).
  # Captura output con stderr para reportar errores reales (no usar pipe
  # con grep porque genera falsos negativos cuando clone tiene éxito).
  local clone_log
  if ! clone_log="$(git clone --depth 1 --branch main \
        "https://x-access-token:$GH_TOKEN@github.com/$owner_repo.git" \
        "$clone_dir" 2>&1)"; then
    fail "Clone falló para $owner_repo:"
    printf '%s\n' "$clone_log" | sed 's/^/      /'
    COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (clone failed)")
    return 0
  fi

  cd "$clone_dir"
  git config user.email "governance-sync@cosmos-sincoerp.local"
  git config user.name "cosmos-governance-sync[bot]"

  # La rama sale siempre de main y se reescribe con push forzado: lo que tuviera
  # antes (un sync anterior, un "Update branch" desde la UI) queda reemplazado.
  git checkout -b "$BRANCH_NAME"

  # Copiar archivos desde el workdir staged sobre el clone
  if [ -d "$workdir/.github" ]; then
    mkdir -p .github
    cp -r "$workdir/.github/." .github/
  fi

  git add -A
  if git diff --cached --quiet; then
    log "  → sin diff efectivo tras clone (cambios ya en main); skip"
    close_current_pr "$owner_repo"
    close_legacy_prs "$owner_repo" "$(comment_up_to_date)"
    cd - >/dev/null
    return 0
  fi

  git commit -m "$COMMIT_MSG_BASE"

  if ! git push --force origin "$BRANCH_NAME"; then
    fail "Push falló para $owner_repo"
    COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (push failed)")
    cd - >/dev/null
    return 0
  fi

  # Crear o actualizar PR
  local pr_body
  pr_body="$(cat <<EOF
Sync automático de gobernanza desde [\`$SELF_REPO@${SYNC_SHA:0:7}\`](https://github.com/$SELF_REPO/commit/$SYNC_SHA).

## Cambios

$(printf '%s\n' "${summary[@]}")

## ¿Por qué?

Este repo es **gestionado** vía el sync workflow de \`$SELF_REPO\`. Cuando una plantilla o referencia cambia ahí, esta PR refleja el efecto sobre este repo.

## ¿Cómo proceder?

- Si los checks pasan: mergear (auto-merge si está habilitado).
- Si algo falla: ver logs del check; en caso de bug del sync, abrir issue en [\`$SELF_REPO\`](https://github.com/$SELF_REPO/issues).
- No editar este PR a mano: cada sync reescribe la rama \`$BRANCH_NAME\` desde \`main\`, y si \`main\` ya refleja las plantillas lo cierra solo.

> Generado por sync-governance.yml
EOF
)"

  local existing_pr current_pr=""
  existing_pr="$(gh pr list --repo "$owner_repo" --head "$BRANCH_NAME" --state open --json number --jq '.[0].number // empty' 2>/dev/null || echo "")"

  if [ -n "$existing_pr" ]; then
    # El título lleva el SHA del sync: se actualiza junto con el cuerpo.
    if gh pr edit "$existing_pr" --repo "$owner_repo" \
        --title "$COMMIT_MSG_BASE" --body "$pr_body" >/dev/null; then
      log "  ✓ PR #$existing_pr actualizado en $owner_repo"
      COUNT_PR_UPDATED+=1
    else
      # El push ya dejó la rama al día; solo quedaron viejos el título y el cuerpo.
      fail "PR #$existing_pr: no se pudo actualizar título/cuerpo en $owner_repo"
      COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (PR edit failed)")
    fi
    current_pr="$existing_pr"
  else
    # No usar --label aquí: si la label no existe en el repo destino, gh
    # aborta la creación entera (no solo la asignación de label). Crearla
    # primero y verificar el exit code de pr create real.
    gh label create "governance-sync" --repo "$owner_repo" \
      --color "0e8a16" --description "PR generado por el sync de gobernanza" \
      >/dev/null 2>&1 || true

    local pr_output
    if pr_output="$(gh pr create --repo "$owner_repo" \
        --base main --head "$BRANCH_NAME" \
        --title "$COMMIT_MSG_BASE" \
        --body "$pr_body" \
        --label "governance-sync" 2>&1)"; then
      log "  ✓ PR abierto: $pr_output"
      COUNT_PR_OPENED+=1
      # gh imprime la URL del PR en la última línea (antes puede haber avisos);
      # el número es su último segmento.
      current_pr="$(printf '%s\n' "$pr_output" | tail -n 1)"
      current_pr="${current_pr##*/}"
      [[ "$current_pr" =~ ^[0-9]+$ ]] || current_pr=""
    else
      fail "PR create falló para $owner_repo:"
      printf '%s\n' "$pr_output" | sed 's/^/      /'
      COUNT_FAILED+=1; FAILED_REPOS+=("$owner_repo (PR create failed)")
    fi
  fi

  # Los PRs del esquema anterior se cierran solo si hay un PR vigente que los
  # reemplace: si el create falló, siguen siendo lo único que lleva el cambio.
  if [ -n "$current_pr" ]; then
    close_legacy_prs "$owner_repo" "$(comment_superseded "$current_pr")"
  fi

  cd - >/dev/null
}

# ─── Main ────────────────────────────────────────────────────────────────────

main() {
  if [ ! -f "$MANIFEST" ]; then
    fail "Manifest no encontrado: $MANIFEST"
    exit 1
  fi

  # Con una sola rama por repo, un sync parcial reescribiría el PR sin el resto
  # de las plantillas. ONLY queda para inspeccionar en dry-run; TARGET_REPO sí
  # vale en un sync real, porque escribe el estado completo de ese repo.
  if [ "$DRY_RUN" != "true" ] && [ "$ONLY" != "all" ]; then
    fail "ONLY=$ONLY solo se admite con DRY_RUN=true: un sync real escribe todas las plantillas"
    exit 1
  fi

  log "Configuración: DRY_RUN=$DRY_RUN, ONLY=$ONLY, TARGET_REPO=${TARGET_REPO:-<all>}"
  log "Templates dir: $TEMPLATES_DIR"
  log "Branch destino: $BRANCH_NAME"

  rm -rf "$WORK_DIR"
  mkdir -p "$WORK_DIR"

  # Parse manifest a JSON para iterar
  local repos_json
  repos_json="$(yq eval -o=json '.repos' "$MANIFEST")"

  local total
  total="$(echo "$repos_json" | jq 'length')"
  log "Manifest contiene $total repo(s) (sin skip:)"

  # Iterar (uso process substitution para no perder vars por subshell)
  while IFS= read -r entry; do
    local name stack consumes td dd
    name="$(echo "$entry" | jq -r '.name')"
    stack="$(echo "$entry" | jq -r '.stack')"
    consumes="$(echo "$entry" | jq -r '.consumes | join(",")')"
    td="$(echo "$entry" | jq -r '.overrides.terraform_directory // "/"')"
    dd="$(echo "$entry" | jq -r '.overrides.docker_directories // [] | join(",")')"

    if [ -n "$TARGET_REPO" ] && [ "$name" != "$TARGET_REPO" ]; then
      continue
    fi

    process_repo "$name" "$stack" "$consumes" "$td" "$dd" || true
  done < <(echo "$repos_json" | jq -c '.[]')

  # Resumen
  section "Resumen"
  log "Procesados:    $COUNT_PROCESSED"
  log "Al día:        $COUNT_UP_TO_DATE"
  log "PRs abiertos:  $COUNT_PR_OPENED"
  log "PRs actualiz:  $COUNT_PR_UPDATED"
  log "PRs cerrados:  $COUNT_PR_CLOSED"
  log "Fallidos:      $COUNT_FAILED"
  if [ ${#FAILED_REPOS[@]} -gt 0 ]; then
    log "Detalles de fallidos:"
    for r in "${FAILED_REPOS[@]}"; do log "  - $r"; done
  fi

  # GitHub Actions step summary
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "# Sync governance — resumen"
      echo
      echo "- Procesados: **$COUNT_PROCESSED**"
      echo "- Al día: **$COUNT_UP_TO_DATE**"
      echo "- PRs abiertos: **$COUNT_PR_OPENED**"
      echo "- PRs actualizados: **$COUNT_PR_UPDATED**"
      echo "- PRs cerrados: **$COUNT_PR_CLOSED**"
      echo "- Fallidos: **$COUNT_FAILED**"
      if [ "$DRY_RUN" = "true" ]; then
        echo
        echo "> ⚠️ DRY-RUN — no se abrieron ni cerraron PRs reales; los cerrados son los que cerraría."
      fi
    } >> "$GITHUB_STEP_SUMMARY"
  fi

  # Exit code: si hay fallidos, no fail (no queremos romper el workflow por
  # un repo inaccesible). Pero exit != 0 si hubo configuración inválida.
  return 0
}

main "$@"

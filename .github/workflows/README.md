# Workflows reusables — Plataforma CI/CD

> **Migrado desde `Cosmos-SincoERP/Cosmos.PlatformWorkflows`** (ver ADR 0002 §D.7), repo origen ya renombrado a `Cosmos-SincoERP/Cosmos.AgentSkills`. Los reusables viven ahora en este repo `.github` org-wide; el repo de skills conserva solo `onboard-dotnet-repo` y `provision-bc-infra` con sus templates.

Este directorio contiene los **workflows reutilizables (`_reusable-*.yml`)** que componen la maquinaria compartida de CI/CD del ecosistema Cosmos. Todos los repos del plane (aplicativos, infraestructura, fronts) los consumen para tests, build y push de imágenes Docker, deploy a Swarm/Storage, y publicación NuGet.

Patrón de consumo desde cada repo consumidor:

```yaml
jobs:
  tests:
    uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-tests-dotnet.yml@v1
    with:
      # ver inputs específicos en la sección "Reusables disponibles" más abajo
```

El tag `@v1` es mutable: avanza con cada release no-breaking. Breaking changes publican un nuevo major (`@v2`, `@v3`). La promoción del tag está **automatizada a partir de una decisión explícita por PR** (ver [Versionado de los reusables](#versionado-de-los-reusables) abajo): no se mueve a mano.

---

## Versionado de los reusables

Los 15 reusables y las acciones compuestas de [`actions/`](../../actions) se versionan **como un solo conjunto** con un único **major móvil**
(`v1`, `v2`, …). La promoción del tag se decide **por PR mediante una etiqueta** y se
aplica **automáticamente al mergear** — no hay que mover tags a mano.

| Etiqueta del PR | Cuándo | Efecto al mergear |
| --- | --- | --- |
| `release:move` | Cambio **no-breaking** (fix, mejora interna, input nuevo opcional) | **Mueve `vN`** al merge commit. Lo reciben **todos** los consumidores `@vN` en su próximo run. |
| `release:major` | Cambio **breaking** (renombrar un check name, cambiar/eliminar un input, cualquier cambio de contrato) | **Crea `v(N+1)`**; `vN` no se mueve. Los consumidores siguen en `vN` hasta migrar deliberadamente. |
| _(ninguna)_ | El PR no toca ningún `_reusable-*.yml` ni nada bajo `actions/` | No-op. |

Dos workflows internos implementan esto:

- **`release-label-check.yml`** — check **requerido** `Release label check`. Si el PR toca
  un reusable, exige exactamente una de las dos etiquetas; si falta (o hay dos), deja el PR
  en rojo y bloquea el merge. Así el olvido de promover el tag es imposible.
- **`release-reusables.yml`** — el tagger. Corre al cerrar el PR (`merged == true`), lee la
  etiqueta y mueve/crea el tag con la App `cosmos-governance-sync`. Tiene un
  `workflow_dispatch` (`action: move|major`, `target_sha`) como escotilla de
  recuperación/bootstrap.

> ⚠️ `release:move` mueve `vN` para **todos** los consumidores de inmediato. Ante la duda
> sobre si un cambio es breaking, usa `release:major`.
>
> Crear `v(N+1)` **no** migra a los consumidores: el `@ref` vive en cada repo consumidor y en
> `docs/templates/security-checks.yml`. Migrar a `@v(N+1)` es un paso deliberado aparte.

---

## Checks expuestos (para Rulesets de repos consumidores)

Cada reusable expone un **nombre de check** estable —declarado en su clave `name:` de nivel raíz— que es el identificador exacto que GitHub muestra en la UI de PRs y, sobre todo, el string que los repos consumidores deben usar al marcar checks como **required** en sus Rulesets de branch protection (ADR [`0002`](../../docs/adr/0002-politicas-repositorios-desarrollo.md), decisiones **B.4** y **D.1**).

Mantener estos nombres estables es contrato público: cambiarlos rompe los Rulesets aguas abajo y debe tratarse como breaking change con bump de major (`@v1` → `@v2`), etiquetando el PR con `release:major` (ver [Versionado de los reusables](#versionado-de-los-reusables)).

| Workflow file | Check name | Propósito | Inputs principales |
| --- | --- | --- | --- |
| `_reusable-bump-and-tag.yml` | `Bump SemVer + tag (reusable)` | Calcula siguiente SemVer consultando nuget.org, crea y empuja tag git, opcionalmente abre GitHub Release. | `package_id`, `tag_prefix`, `bump_type`, `initial_version`, `create_github_release` |
| `_reusable-cleanup-acr-pr.yml` | `Cleanup ACR — tags de PR (reusable)` | Borra tags `pr-*` huérfanos en ACR (modo dirigido por PR cerrado, o barrido por edad). | `acr_name`, `repository_prefix`, `runner_group`, `repositories_json`, `pr_number`, `keep_sha7`, `runner_group_prod` |
| `_reusable-dependency-review.yml` | `Dependency Review (trivy)` | Bloquea PRs cuyas dependencias tienen CVEs de la severidad configurada, con Trivy OSS (ADR 0002 E.4). | `severity`, `scan-type`, `ignore-unfixed`, `scanners` (default `vuln`; un repo solo de IaC pasa `misconfig`, si no queda en verde sin escanear) |
| `_reusable-deploy-front.yml` | `Deploy Front estático (reusable)` | Despliega SPA Bun a Storage Account `$web` con activación atómica y env.js generado desde Key Vault. | `app_name`, `environment`, `storage_account_name`, `web_endpoint`, `key_vault_name`, `runner_group`, `github_packages`, `run_test`, `app_base_files`, `authorized_actor_team` + secret `ACTOR_GATE_TOKEN` |
| `_reusable-deploy-swarm.yml` | `Deploy a Docker Swarm (reusable)` | Despliega un stack Compose a un Docker Swarm self-hosted inyectando tags por servicio. Valida coherencia ambiente↔recursos y, opt-in, el gate A5 de actor autorizado. | `stack_file`, `stack_name`, `image_tag`, `image_tags_json`, `acr_name`, `stack_environment`, `runner_group`, `authorized_actor_team` + secret `ACTOR_GATE_TOKEN` |
| `_reusable-docker-build-push.yml` | `Build & Push Docker (reusable)` | Build multi-imagen contra ACR con alias mutables derivados del contexto (PR / main / manual). | `images_json`, `acr_name`, `repository_prefix`, `buildx_builder_name`, `runner_group`, `ref_context_override`, `mutable_alias_override` |
| `_reusable-nuget-publish.yml` | `NuGet publish (reusable)` | **En retiro** (reemplazado por `actions/nuget-publish`). Empaqueta un `.csproj` y publica al feed NuGet configurado (default nuget.org). | `project_path`, `package_version`, `dotnet_version`, `nuget_source` + secret `NUGET_API_KEY` |
| `_reusable-nuget-lockstep-version.yml` | `NuGet lockstep version (reusable)` | Primera mitad del release NuGet lockstep: calcula la versión única, crea el tag `v<X>` y el Release y devuelve los proyectos del catálogo. **No publica**: el push lo hace el job del llamante con [`actions/nuget-publish`](#acción-actionsnuget-publish-trusted-publishing). | `bump_type`, `version`, `tag_prefix`, `catalog_path`, `create_github_release` |
| `_reusable-nuget-publish-batch.yml` | `NuGet publish batch (reusable)` | **En retiro** (depende de `NUGET_API_KEY`; reemplazado por `_reusable-nuget-lockstep-version.yml` + `actions/nuget-publish`). Release NuGet lockstep: publica todos los paquetes del catálogo con UNA versión (un tag `v<X>`), en paralelo. Sin anclas de dependencias internas. | `bump_type`, `version`, `tag_prefix`, `catalog_path`, `create_github_release` + secret `NUGET_API_KEY` |
| `_reusable-npm-publish.yml` | `Publicar a <registro> (reusable)` | Publica una librería npm (no versiona): `build` + `changeset publish` (idempotente). Soporta npm público (secret `NPM_TOKEN`) y GitHub Packages (con el `GITHUB_TOKEN` del workflow). | `working_directory`, `bun_version`, `npm_registry`, `publish_command` + secret opcional `NPM_TOKEN` |
| `_reusable-secret-scan.yml` | `Secret Scan (trufflehog)` | Mitigación open-source de secret scanning (TruffleHog OSS) para repos privados sin GHAS (ADR 0002 E.6). | `base`, `extra-args` |
| `_reusable-tests-dotnet.yml` | `Tests .NET (reusable)` | Restore + build + test de soluciones .NET, con exclusión de proyectos opcional. Sirve los dos dialectos de `dotnet test` (VSTest y Microsoft Testing Platform), eligiendo según el `global.json` del consumidor. | `solution_path`, `working_directory`, `dotnet_version`, `configuration`, `excluded_projects`, `test_runner`, `mtp_test_args` |
| `_reusable-ci-front.yml` | `CI Front (reusable)` | Lint + test + build de fronts SPA (Bun), cada step togglable. | `working_directory`, `bun_version`, `run_lint`, `run_test`, `run_build`, `github_packages` |
| `_reusable-terraform-plan.yml` | `Terraform plan (reusable)` | Ciclo `terraform plan` de los `*.Infraestructura`: job `validate` sin secretos (corre en todo PR, incl. Dependabot) + job `plan` autenticado (OIDC, GitHub Environment del caller) que comenta el resultado en el PR. | `bounded_context`, `environment`, `extra_tf_vars_json`, `tf_version`, `working_directory`, `comment_on_pr` + `secrets: inherit` |
| `_reusable-terraform-apply.yml` | `Terraform apply (reusable)` | `terraform apply` de los `*.Infraestructura` (OIDC + backend + GitHub Environment del caller); en prod exige gate de actor autorizado (team + `ACTOR_GATE_TOKEN`) y correr desde `main` por `workflow_dispatch`; `concurrency` por BC y ambiente, no cancelable. | `bounded_context`, `environment`, `authorized_actor_team`, `extra_tf_vars_json`, `tf_version`, `working_directory`, `apply_lock_timeout` + `secrets: inherit` |

> Ejemplo de Ruleset (en el repo consumidor): para hacer required el check de un PR que invoca `_reusable-dependency-review.yml`, el repo debe listar exactamente el string **`Dependency Review`** en `required_status_checks`. El mismo principio aplica para los demás reusables.

---

## 1. Visión general

```
┌──────────────────────────────────────────────────────────────────────────┐
│  Cada repo de aplicación define en .github/workflows/ un workflow corto │
│  por evento (PR, push a main, cierre de PR, schedule). Esos workflows   │
│  invocan los reusables de este repo:                                     │
│                                                                          │
│   PR open/sync   ──▶ _reusable-tests-* (hosted)                          │
│                  ──▶ _reusable-docker-build-push (self-hosted)           │
│                  ──▶ _reusable-cleanup-acr-pr   (self-hosted) [intra-PR] │
│                                                                          │
│   push a main    ──▶ _reusable-tests-* (hosted)                          │
│                  ──▶ _reusable-docker-build-push (self-hosted)           │
│                  ──▶ _reusable-deploy-swarm (self-hosted)                │
│                                                                          │
│   push a main    ──▶ _reusable-deploy-front (self-hosted, MI)           │
│   (frontends)                                                            │
│                                                                          │
│   PR closed      ──▶ _reusable-cleanup-acr-pr (self-hosted) [pr_number]  │
│                                                                          │
│   schedule       ──▶ _reusable-cleanup-acr-pr (self-hosted) [barrido]    │
└──────────────────────────────────────────────────────────────────────────┘
```

### División de runners

| Tipo de trabajo | Runner | Motivo |
|---|---|---|
| Lint, tests unitarios, build de código (`dotnet`, `bun`) | `ubuntu-latest` (hosted) | Gratis, paralelo entre PRs concurrentes, sin tocar la VM productiva. |
| `docker build`, `docker push` al ACR | `[self-hosted, azure, swarm-deploy]` | Usa la **Managed Identity** de la VM (cero secretos en GitHub) y aprovecha el cache de capas Docker local. |
| `docker stack deploy` al Swarm | `[self-hosted, azure, swarm-deploy]` | El Swarm corre en la misma VM; el deploy es un comando local. |
| Cleanup del ACR | `[self-hosted, azure, swarm-deploy]` | Reaprovecha el `az login --identity` del entorno. |
| Build + deploy de SPAs estáticos a Storage | `[self-hosted, azure, swarm-deploy]` | Reaprovecha `az login --identity` y los roles RBAC ya asignados a la MI de la VM (KV + Storage). Sin GH Actions secrets de Azure. |

---

## 2. Catálogo de reusables

### `_reusable-tests-dotnet.yml`

Build + test de una solución .NET en runner hosted.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `solution_path` | string | (descubre `*.sln`) | Ruta a `.sln` o `.csproj`. |
| `working_directory` | string | `.` | Directorio donde se ejecuta `dotnet`. |
| `dotnet_version` | string | `10.0.x` | Versión del SDK. |
| `configuration` | string | `Release` | `Debug` o `Release`. |
| `excluded_projects` | string | `""` | Proyectos a excluir del step Test, uno por línea. |
| `test_runner` | string | `auto` | `auto` \| `vstest` \| `mtp`. Ver abajo. |
| `mtp_test_args` | string | `--report-xunit-trx` | Argumentos por módulo de test (tras `--`), solo en modo MTP. |

#### VSTest y Microsoft Testing Platform

`dotnet test` tiene dos dialectos de línea de comando incompatibles y el reusable sirve
los dos. **No hace falta declarar cuál**: con `test_runner: auto` (el default) el workflow
lee `test.runner` del `global.json` del consumidor —la mitad local del opt-in oficial de
MTP— subiendo desde `working_directory` hasta el primer `global.json`, igual que hace el
SDK. `DOTNET_TEST_RUNNER` (≥ .NET 11 P6) tiene precedencia, también igual que en el SDK.

|  | VSTest (default) | MTP |
|---|---|---|
| Target | posicional | `--solution` / `--project` |
| TRX | `--logger "trx;LogFileName=…"` | `mtp_test_args`, tras `--` |
| Cero tests | exit 0 | exit 8 → el reusable pasa `--ignore-exit-code 8` |
| Proyecto no-test en el bucle de exclusión | no-op | exit 1 → el reusable filtra por `IsTestingPlatformApplication` |

`test_runner: vstest|mtp` fuerza el dialecto; es una escotilla, no la vía normal.

**Para migrar un repo a MTP** basta con su mitad local — el reusable se entera solo:

```jsonc
// global.json del repo consumidor
{
  "sdk": { "version": "10.0.100", "rollForward": "latestFeature" },
  "test": { "runner": "Microsoft.Testing.Platform" }
}
```

y quitar el pin `xunit.v3.mtp-off` si el repo lo tiene (ese paquete saca `Microsoft.Testing.*`
del grafo y es justo lo que impide MTP).

Tres trampas que aparecieron migrando Reconocimiento, Impuestos y Radicacion:

1. **`<OutputType>Exe</OutputType>` explícito.** Al sacar `Microsoft.NET.Test.Sdk` —que es el
   host de VSTest y no hace falta bajo MTP— se pierde el `OutputType` que ponía. xunit v3 falla
   el build pidiéndolo, porque en v3 el proyecto de test **es** un ejecutable.
2. **`dotnet test <archivo.sln>` deja de funcionar.** En MTP la solución va por `--solution`; la
   ruta suelta se rechaza. Revisá los hooks de git y los workflows propios del repo, no solo los
   que llaman al reusable — Radicacion tenía un `pre-push` que se habría roto para todos.
3. **`--filter` y `--logger` son de VSTest.** El trait pasa a `--filter-trait` y el TRX a
   `--report-xunit-trx [--report-xunit-trx-filename X]`, y ambos van **después del `--`** porque
   son argumentos del módulo de test. Si algo aguas abajo lee el TRX por nombre, fijá el nombre:
   el default lleva usuario, host y timestamp.

El esquema del TRX no cambia: mismo namespace y mismos contadores `total`/`executed`/`passed`/
`failed`, así que las compuertas que parsean el TRX siguen sirviendo sin tocarlas.

> ⚠️ El default de `mtp_test_args` es el TRX de **xunit v3**. `--report-trx` (MSTest/NUnit)
> exige referenciar `Microsoft.Testing.Extensions.TrxReport`, que xunit v3 **no** trae
> —solo `.Abstractions`—; sin la extensión el módulo rechaza la opción con **exit code 5**.

### `_reusable-ci-front.yml`

Lint + test + build del front SPA con Bun en runner hosted (el CI completo del front).

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `working_directory` | string | `.` | Donde está `package.json`. |
| `bun_version` | string | `latest` | Versión de Bun. |
| `run_lint`, `run_test`, `run_build` | boolean | `true` | Activar/desactivar etapas. |
| `github_packages` | boolean | `false` | Si el front consume paquetes del org desde GitHub Packages (p. ej. `@cosmos-sincoerp/asistente`). En `true`, escribe un `.npmrc` autenticado con el `GITHUB_TOKEN` antes de `bun install`. En `false` el comportamiento es idéntico al actual. |

> **Consumir `@cosmos-sincoerp/*` desde GitHub Packages:** poné `github_packages: true` y agregá un `.npmrc` al repo del front (mapea el scope a `npm.pkg.github.com`). El reusable declara `packages: read`; el caller no necesita configurar secrets (usa el `GITHUB_TOKEN`). Ver el skill `publish-npm-library` para el lado productor.

### `_reusable-docker-build-push.yml`

Construye una matriz de imágenes Docker en self-hosted y las publica al ACR vía Managed Identity. **Es la única fuente de verdad de los tags publicados**: expone outputs y, para eventos `pull_request`, sube un artifact `pr-{N}-images-manifest` que el deploy a main consume sin recalcular SHAs.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `images_json` | string (JSON) | **requerido** | Array `[{name, dockerfile, context}]`. |
| `acr_name` | string | **requerido** | Nombre del ACR del BC (ej. `croxpdeveus2001`). |
| `repository_prefix` | string | **requerido** | Prefijo del repo en ACR (ej. `oxp`). |
| `buildx_builder_name` | string | **requerido** | Nombre del builder buildx reutilizable (ej. `oxp-builder`). Uno por BC: varios BCs pueden compartir VM. |
| `runner_group` | string | **requerido** | Runner group self-hosted del BC donde corre el build/push (ej. `swarm-deploy-oxp`). |
| `ref_context_override` | string | `""` (auto) | Forzar contexto del tag inmutable. |
| `mutable_alias_override` | string | `""` (auto) | Forzar alias mutable. `none` deshabilita. |

> `acr_name`, `repository_prefix`, `buildx_builder_name` y `runner_group` **no tienen default**: son valores del BC (ver [§9](#9-decisión-de-plataforma-vs-decisión-de-bounded-context)), no de la plataforma. Un caller que omita alguno no llega a correr: GitHub rechaza el run como `startup_failure`, sin log de job que diga cuál falta.

| Output | Descripción |
|---|---|
| `ref_context` | Contexto del ref (`pr-{n}`, `main`, `manual`). |
| `sha7` | Primeros 7 chars del SHA del commit cuyo build se pushó. Para `pull_request` es la HEAD del PR (no la merge-ref sintética que GitHub usa por default en `GITHUB_SHA`); para `push`/`workflow_dispatch`/`schedule` es el commit del ref. |
| `image_tags_json` | Mapa `{ "<name>": "<ref_context>-<sha7>" }` con el tag inmutable publicado por imagen. Los wrappers deben consumirlo en lugar de derivar tags por su cuenta. |

**Tags publicados** (ver §3):
- Inmutable: `{acr}.azurecr.io/{prefix}/{name}:{ref_context}-{sha7}`
- Alias (si aplica): `{acr}.azurecr.io/{prefix}/{name}:{mutable_alias}`

**Artifact (sólo `pull_request`)**: `pr-{N}-images-manifest` con `manifest.json` (`pr_number`, `head_sha`, `head_sha7`, `ref_context`, `image_tags_json`, `images_json`). Lo consume `main-deploy-dev.yml` al detectar el merge para reusar exactamente esos tags al promover a `main-{merge_sha7}`.

### `_reusable-deploy-swarm.yml`

Despliega un stack a Docker Swarm.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `stack_file` | string | **requerido** | Ruta al compose. |
| `stack_name` | string | **requerido** | Nombre del stack en Swarm. |
| `image_tag` | string | `""` | Tag global para `${IMAGE_TAG}` (modo legado). Ignorado si se da `image_tags_json`. |
| `image_tags_json` | string (JSON) | `{}` | Mapa `{servicio: tag}`. Cada servicio expone `IMAGE_TAG_<UPPER_SNAKE>`. Servicios omitidos toman el tag actual desplegado. Con `{}` y `image_tag=""` el reusable hace resync del stack file con todos los tags actuales de Swarm (útil para refrescar replicas/healthchecks sin cambios de imagen). |
| `acr_name` | string | **requerido** | Para `az acr login`. |
| `repository_prefix` | string | **requerido** | Inyectado como `${REPOSITORY_PREFIX}`. |
| `env_vars_json` | string (JSON) | `{}` | Variables extra para el compose. |
| `stack_environment` | string | `dev` | Ambiente objetivo (`dev`\|`prod`). Etiqueta el step summary **y** alimenta el gate de coherencia (abajo). |
| `key_vault_name` | string | **requerido** | KV desde donde leer secretos. |
| `secret_names` | string | `""` | Lista separada por espacios de nombres KV a materializar. Vacío deshabilita. |
| `swarm_secret_prefix` | string | **requerido** | Prefijo del nombre del Swarm secret (`<prefix>_<snake>_v<sha8>`). Usado también para identificar secrets propios al hacer GC. |
| `runner_group` | string | **requerido** | Runner group self-hosted donde corre el job. El aislamiento por BC se hace exclusivamente por aquí. |
| `authorized_actor_team` | string | `""` | Slug de un team de la org. Poblado ⇒ activa el gate A5 de actor autorizado (abajo). Vacío ⇒ sin gate **solo fuera de prod**: con `stack_environment: prod` el gate es obligatorio y su ausencia falla el job. |

| Secret | Requerido | Descripción |
|---|---|---|
| `ACTOR_GATE_TOKEN` | no | Token con `Organization members: Read` para validar la membresía en el team. Obligatorio cuando `authorized_actor_team` viene poblado; el gate falla cerrado si falta. El `GITHUB_TOKEN` del run **no** sirve. |

**Los dos gates corren en un job propio (`gate`, runner hospedado) del que
depende el job de deploy**, no como primeros steps de este. El job de deploy
tiene steps con `if: always()` —el GC de Swarm secrets, que ejecuta
`docker secret rm`— que se ejecutarían igual tras un gate denegado: el run
quedaría rojo pero habría tocado el Swarm. Con el gate aparte, un veredicto
negativo deja `deploy` en *skipped* y nada llega al runner self-hosted.

**Gate de coherencia ambiente↔recursos (fail-closed).** El reusable
despliega dev y prod con el mismo código: todo el aislamiento vive en los inputs
del caller, así que un caller que dice `prod` pero pasa el Key Vault y el runner
de dev materializaría secretos de dev en la VM de dev y se reportaría como prod.
El gate lo impide antes de tocar Azure o el Swarm, con la misma forma que el gate
A5 de `_reusable-terraform-plan.yml` (match en minúsculas):

- `stack_environment: prod` exige marcador `prod` en `stack_file`, `key_vault_name`
  y `runner_group`.
- Cualquier otro `stack_environment` los exige **sin** marcador `prod`.

`acr_name` queda fuera a propósito: por la decisión **D-ACR** prod no tiene
registry propio y reusa `cr<bc>deveus2001` —con marcador `dev`— también en prod.

<a id="gate-a5"></a>
**Gate A5 de actor autorizado (opt-in, fail-closed).** Mismo control que
`_reusable-terraform-apply.yml`: con `authorized_actor_team` poblado, el job
`gate` valida —antes de que el deploy llegue siquiera al runner— que
`github.actor` y, en un re-run, también `github.triggering_actor` sean miembros
**activos** del team; y
si el ambiente es `prod`, que el run venga por `workflow_dispatch` desde
`refs/heads/main`. Requiere el secret `ACTOR_GATE_TOKEN`; sin él deniega.

**Invariante `prod ⇒ gate`.** El gate se activa con el input **o** con el ambiente
en `prod`: un caller prod que olvide `authorized_actor_team` no despliega sin gate,
el propio step deniega (fail-closed). Es el mismo criterio que el gemelo de Terraform.

Nació opt-in —solo con el input— porque los callers prod llevaban el gate como
réplica manual en un job propio (un job `uses:` no admite `steps:`) y ninguno pasaba
el secret al reusable. Migrados los 32, el invariante ya no rompe a nadie.

Los callers de swarm **conservan** su job `gate` replicado, y no por inercia: es lo
único que protege al job propio del caller (`leer-tags-dev` / `prep`), que corre en
runner self-hosted **antes** del reusable. Un caller no puede poner `needs:` a un job
interno de un reusable, así que el gate nativo no puede cubrirlo. Los de front, que no
tienen jobs propios, sí lo retiraron. Donde conviven, ambos evalúan el mismo predicado
con el mismo veredicto.

Forma de uso en el caller (idéntica a la de los apply prod de infra):

```yaml
with:
  authorized_actor_team: prod-infra-approvers
secrets: inherit
```

### `_reusable-deploy-front.yml`

Build + test + deploy de un SPA al Storage Account static website. Sigue el patrón **build once, deploy anywhere**: bundle inmutable bajo `$web/<app_name>/releases/<sha>/`, `env.js` runtime en `$web/<app_name>/env.js` con `Cache-Control: no-cache`, swap atómico del `<app_name>/index.html`. El prefijo `<app_name>/` permite hospedar todos los fronts del plane en un único Storage Account compartido (`stfrontappldeveus2001`). Corre en runner self-hosted (`[self-hosted, azure, swarm-deploy]`) y autentica con `az login --identity` reutilizando la Managed Identity de la VM — el mismo patrón que `_reusable-deploy-swarm.yml`. **Sin OIDC, sin GH Actions secrets de Azure.**

**Archivos de contrato en el app-base (`app_base_files`).** El bundle se sirve versionado bajo `releases/<sha>/`, pero algunos archivos son **contrato de descubrimiento**: otra app los consume por una URL fija y **sin SHA**, así que no pueden vivir solo bajo el path versionado. El caso de hoy es el **asistente transversal**, que desde el registro de su gateway lee `<app_base>/intenciones.json` y carga `<app_base>/remoteEntry.js` (Module Federation) de cada módulo del ERP. Listándolos en `app_base_files` el reusable los copia (server-side, mismo patrón que el swap de `index.html`) a la raíz del front con `Cache-Control: no-cache` y el `Content-Type` derivado por extensión, manteniendo además la copia inmutable del release. Default vacío → no-op para fronts sin contratos.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `app_name` | string | **requerido** | Identificador corto (2-8 chars). Se usa para derivar el nombre de los secrets en KV (`front-<app>-...`). |
| `environment` | string | **requerido** | Ambiente lógico (dev/qa/prod). Es además el **GitHub Environment del caller** que declara el job `deploy`: sus variables alimentan el `env.js` (ver «Fuente `vars`»). GitHub lo crea vacío si no existe. |
| `storage_account_name` | string | **requerido** | SA compartido de fronts del plane para el ambiente (ej. en dev: `stfrontappldeveus2001`, RG `rg-appl-dev-eus2-001`, infra de ApplicationPlane). |
| `web_endpoint` | string | **requerido** | URL del web endpoint con el prefijo del front (ej. `https://stfrontappldeveus2001.z20.web.core.windows.net/<app_name>/`). Usado para smoke test. |
| `key_vault_name` | string | **requerido** | KV del BC y del ambiente con los secretos de configuración del `env.js` (ej. `kv-oxp-dev-eus2-001`). |
| `runner_group` | string | **requerido** | Runner group self-hosted del BC donde corre el job `deploy` (ej. `swarm-deploy-oxp`). |
| `bun_version` | string | `latest` | Versión de Bun a instalar. |
| `working_directory` | string | `.` | Directorio donde está `package.json` (y, debajo de él, `.deploy/env.js.tmpl`). |
| `github_packages` | boolean | `false` | Si el front consume paquetes del org desde GitHub Packages. En `true`, el job `build` escribe un `.npmrc` autenticado con el `GITHUB_TOKEN` antes de `bun install` (el reusable declara `packages: read`). En `false`, sin cambios. |
| `run_test` | boolean | `true` | Ejecutar `bun run test` en el job `build`. Ponerlo en `false` cuando la rama de deploy ya está gateada por un required check de CI que corre la suite completa (el Test del deploy sería redundante) o cuando la suite no cabe en el `timeout-minutes: 10` del job `build`. Default `true` → sin cambios para los fronts existentes. |
| `app_base_files` | string | `""` | Lista separada por espacios de archivos del bundle a publicar también en la **raíz estable del front** (`$web/<app_name>/<archivo>`) con `no-cache`, además de su copia inmutable bajo `releases/<sha>/`. Para **archivos de contrato de descubrimiento** que otra app consume por URL fija sin SHA (ej. `intenciones.json` + `remoteEntry.js` del asistente transversal). Vacío → no-op. Rutas relativas a `dist/`; sin ruta absoluta ni `..`. |
| `authorized_actor_team` | string | `""` | Slug de un team de la org. Poblado ⇒ activa el **gate A5 de actor autorizado**, idéntico al de `_reusable-deploy-swarm.yml` ([detalle](#gate-a5)): primer step del job `build`, antes del checkout y de cualquier build o publicación. Aquí no hace falta job aparte: `deploy` hace `needs: build`, así que un gate denegado deja el job self-hosted en *skipped*, y `build` no tiene steps con `always()`. Requiere el secret `ACTOR_GATE_TOKEN` (`required: false`; sin él el gate deniega). Vacío ⇒ sin gate **solo fuera de prod**: con `environment: prod` el gate es obligatorio. |

| Secret | Requerido | Descripción |
|---|---|---|
| `ACTOR_GATE_TOKEN` | no | Igual que en `_reusable-deploy-swarm.yml`. Obligatorio cuando el gate está activo. |

**Plantilla del `env.js`: propiedad de cada front**, en `<working_directory>/.deploy/env.js.tmpl` del repo del front. El reusable es **agnóstico al shape** del template: extrae los placeholders `${VAR_NAME}` con grep, deriva el nombre del secret en KV por convención y resuelve con `envsubst`.

| Mecanismo | Comportamiento |
|---|---|
| **Convención de naming** | `${VAR_NAME}` → `front-<app_name>-var-name` (lowercase, `_` → `-`). Ej: `${API_BASE_URL}` con `app_name: oxp` → `front-oxp-api-base-url`. |
| **Escape hatch** | Archivo opcional `<working_directory>/.deploy/env.map` con `VAR=secret-name` por línea (soporta `#` comentarios). Permite mapear una var a un nombre de secret distinto del que daría la convención (ej. para reusar un secret compartido entre varios fronts). |
| **Fuente `vars`** | Si un placeholder `${VAR_NAME}` existe como variable de configuración visible al caller (Environment `environment` del repo del front, repo u org, con la precedencia de GitHub), su valor **gana** sobre el KV y el secret no se consulta. El log muestra la fuente de cada placeholder (`← vars` / `→ <secret>`), nunca el valor. Requiere `jq` en el runner; sin `jq`, un placeholder presente en `vars` aborta. ⚠️ Ninguna variable de org o de repo debe llamarse como un placeholder salvo que se quiera ese efecto (en org, afecta a todos los fronts). Ver [la trampa del valor de dev en prod](#precedencia-vars). |
| **Validación de sintaxis** | Si `node` está disponible en el runner, corre `node --check env.js` después del envsubst. Atrapa típos del template (ej. un valor no numérico que rompe un literal sin comillas). |
| **Failure modes** | Sin `.deploy/env.js.tmpl` → falla con mensaje claro. Secret no existe en KV → falla en el `az keyvault secret show`. Valor de `vars` vacío o con `"` `\` `&` `$` backtick o salto de línea → falla (fail-closed; el runner prod no tiene `node`). Placeholder en `vars` sin `jq` en el runner → falla. Sintaxis inválida → falla en `node --check`. |

<a id="precedencia-vars"></a>
#### Precedencia `vars` > Key Vault — la trampa del valor de dev en prod

Cada placeholder `${VAR_NAME}` del template se resuelve así, y la primera fuente que responde gana:

1. **Variable de GitHub** con ese nombre, con la precedencia de GitHub: Environment del caller → repo → org.
2. Si no hay variable: secret del KV cuyo nombre sale de `.deploy/env.map`, si el archivo mapea esa variable…
3. …o, si no, de la convención `front-<app_name>-<var-kebab>`.

Que `vars` le gane al KV es deliberado: permite configurar un front sin tocar el KV. El costo es una trampa **silenciosa**: la precedencia de GitHub cae del Environment al repo cuando el Environment no define la variable. Una variable **a nivel repo** con el valor de dev que falta en el Environment `prod` se resuelve **al valor de dev en un deploy de producción**. El job queda verde y el log dice `← vars`, que es exactamente lo que diría con el valor correcto; el fallo solo se ve cuando el front de producción llama a una URL de dev.

Ejemplo: un front con `API_BASE_URL` definida a nivel repo apuntando a la API de dev (quizás de antes de que existiera el Environment `prod`). El Environment `prod` define `SIGNALR_HUB_URL` pero no `API_BASE_URL`. El deploy a prod publica un `env.js` con la API de prod para el hub y la de dev para todo lo demás, sin un solo error.

La misma trampa aplica a la convención `TFVAR_*` de `_reusable-terraform-plan.yml` / `_reusable-terraform-apply.yml`, que lee `vars` con la misma precedencia: un `TFVAR_STORAGE_CORS_ALLOWED_ORIGINS` a nivel repo con el origen de dev sale como `TF_VAR_` en el plan de prod, y el plan se ve perfecto.

**Regla operativa** (ADR [`0003`](../../docs/adr/0003-politicas-repositorios-produccion.md), A9): todo valor que difiera por ambiente vive en el **Environment** (`dev` y `prod`, con el mismo nombre en ambos), **nunca a nivel repo ni org**. A nivel repo u org solo van valores idénticos en todos los ambientes. Al migrar una variable de repo al Environment, sembrar ambos Environments primero y validar con un plan/deploy de dev antes de vaciar el nivel repo: borrarla antes deja al caller sin valor.

**Roles RBAC requeridos sobre la MI de la VM** (`module.vm.identity_principal_id`):

| Rol | Recurso | Estado |
|---|---|---|
| `Key Vault Secrets User` | KV del BC y del ambiente (ej. `kv-oxp-dev-eus2-001`) | ✅ Asignado por `module.key_vault.vm_secrets_user` |
| `Storage Blob Data Contributor` | SA compartido de fronts del plane (ej. en dev: `stfrontappldeveus2001`, RG `rg-appl-dev-eus2-001`) | ⚠️ **Pendiente** — hoy ese rol lo tiene el SP de tfops, no la MI de la VM del BC. Asignarlo manualmente vía `az role assignment create` antes del primer deploy de cada BC (ver §5b paso 2). |

### Acción `actions/nuget-publish` (trusted publishing)

Empaqueta uno o varios `.csproj` y los publica en nuget.org con **trusted publishing**: el
paso `NuGet/login` cambia el token OIDC del job por una API key que dura una hora. No hay
API key guardada en secretos, así que no hay nada que vencer ni que rotar.

Es una **acción compuesta**, no un reusable, por una restricción de nuget.org: la política
valida que el claim `job_workflow_ref` sea un workflow **del mismo repo** que la declara, y
un reusable de este repo firma como `Cosmos-SincoERP/.github/...` (401). Los pasos de una
acción compuesta corren dentro del job del llamante, así que firma el workflow del llamante.

```yaml
jobs:
  publicar:
    runs-on: ubuntu-latest
    environment: nuget            # el que exige la política de nuget.org
    permissions:
      contents: read
      id-token: write             # sin esto no hay token OIDC
    steps:
      - uses: actions/checkout@v7
      - uses: Cosmos-SincoERP/.github/actions/nuget-publish@v1
        with:
          project_paths: src/Foo.Contratos/Foo.Contratos.csproj
          package_version: 1.2.3
          nuget_user: ${{ vars.NUGET_USER }}
```

| Input | Default | Descripción |
|---|---|---|
| `project_paths` | **requerido** | Uno o varios `.csproj`, uno por línea. |
| `package_version` | **requerido** | SemVer sin `v`. |
| `nuget_user` | **requerido** | Usuario de nuget.org que **creó** la política (no la organización). La org lo publica en la variable `NUGET_USER`. |
| `version_property` | `PackageVersion` | `Version` para lockstep: fija también la versión de las dependencias internas. |
| `dotnet_version` | `10.0.x` | SDK para `setup-dotnet`; se ignora si se da `global_json`. |
| `global_json` | `""` | Ruta al `global.json`. |
| `nuget_source` | `https://api.nuget.org/v3/index.json` | Feed destino. |

**Alta de un repo** (una vez por repo):

1. En nuget.org, con la cuenta de `NUGET_USER` (administradora de la organización dueña de
   los paquetes): *Trusted Publishing* → política con owner = esa organización, repository
   owner `Cosmos-SincoERP`, el repo, el **nombre** del archivo del workflow (sin ruta) y
   environment `nuget`.
2. En el repo: environment `nuget` con *deployment branches* limitado a `main`.
3. Correr el workflow una vez. La primera corrida fija la política a los IDs del repo y del
   owner; un push omitido por `--skip-duplicate` también cuenta.

**Release lockstep** (varios paquetes, una sola versión por tag `v<X>`): el job `version`
usa `_reusable-nuget-lockstep-version.yml`, que crea el tag y devuelve `projects`, y el
job de publicación pasa `project_paths: ${{ needs.version.outputs.projects }}` con
`version_property: Version`. Ver el caller de ejemplo en la cabecera del reusable.

**Release con `_reusable-bump-and-tag.yml`** (versión calculada desde nuget.org): igual, el
job de publicación toma `needs.bump-and-tag.outputs.new_version`. Varios paquetes de la
misma familia van en un solo job, listados en `project_paths` en orden de dependencia.

> La política queda a nombre de quien la crea: si esa persona deja la organización en
> nuget.org, la política se desactiva y el publish falla con 401.

### `_reusable-nuget-publish.yml`

> **En retiro**: depende del secret `NUGET_API_KEY`. Los repos migran a la acción
> [`actions/nuget-publish`](#acción-actionsnuget-publish-trusted-publishing).

Empaqueta un `.csproj` y publica el `.nupkg` resultante a un feed NuGet (por default `nuget.org`). Corre en runner hosted (`ubuntu-latest`) porque no necesita Managed Identity ni acceso al ACR — la auth al feed es por API key. Usa `setup-dotnet@v4` y `--skip-duplicate` para que un re-disparo de un tag ya publicado no rompa el job.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `project_path` | string | **requerido** | Ruta al `.csproj` a empaquetar (relativa al checkout). |
| `package_version` | string | **requerido** | SemVer del paquete (sin `v`). Ej: `1.2.3`. |
| `dotnet_version` | string | `10.0.x` | Versión del SDK .NET para `setup-dotnet`. |
| `nuget_source` | string | `https://api.nuget.org/v3/index.json` | Feed destino. |

| Secret | Descripción |
|---|---|
| `NUGET_API_KEY` | API key con permiso de push al feed. Los wrappers pasan `secrets: inherit`. |

**Notas de diseño** que difieren de los otros reusables:

- **Sin `runner_group`**: corre en `ubuntu-latest`. No toca la VM productiva ni el ACR.
- **`secrets` declarado** explícitamente — `NUGET_API_KEY` es `required: true`.
- **`--skip-duplicate`** evita fallar si alguien re-dispara un tag accidentalmente.

### `_reusable-npm-publish.yml`

Publica una **librería npm** del org. **No versiona**: el bump (`changeset version` o edición manual de `package.json`) se hace en el **PR del cambio**, no en este workflow. El reusable solo **publica** la versión vigente de `main` con `changeset publish`, que es **idempotente** (si la versión ya está en el registro, no hace nada). Corre en runner hosted (`ubuntu-latest`).

Soporta dos registros vía el input `npm_registry`:

- **npm público** (`https://registry.npmjs.org`, default): autentica con el secret **`NPM_TOKEN`** (requerido en este caso).
- **GitHub Packages** (`https://npm.pkg.github.com`): autentica con el **`GITHUB_TOKEN`** del propio workflow — **no requiere `NPM_TOKEN`**. El scope del paquete debe ser el **nombre del org en minúsculas** (`@cosmos-sincoerp`) y el caller debe conceder `permissions: packages: write`.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `working_directory` | string | `.` | Directorio del `package.json`. |
| `bun_version` | string | `latest` | Versión de Bun. |
| `npm_registry` | string | `https://registry.npmjs.org` | Registro destino (npm público o `https://npm.pkg.github.com`). |
| `publish_command` | string | `bun run release` | Comando que buildea y publica (`build` + `changeset publish`). |

| Secret | Descripción |
|---|---|
| `NPM_TOKEN` | **Opcional.** Token de publish; requerido solo para registros que no sean GitHub Packages. Los callers pasan `secrets: inherit`. |

**Notas de diseño:**

- **No declara `concurrency`** — eso es responsabilidad del caller (compartir el `concurrency.group` entre caller y reusable provoca un deadlock que GitHub cancela).
- **Sin acciones de terceros** (política `allowed_actions` del org): usa el CLI de changesets (devDependency) + `git`.
- **No abre "Version Packages" PR**: el versionado vive en el PR del cambio (modelo "el reusable solo publica").

**Patrón de consumo** (workflow `release.yml` del repo librería, publicando a GitHub Packages):

```yaml
on: { push: { branches: [main] } }
permissions: { contents: read, packages: write }
concurrency: { group: release-${{ github.workflow }}, cancel-in-progress: false }
jobs:
  release:
    uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-npm-publish.yml@v1
    with:
      npm_registry: https://npm.pkg.github.com
    secrets: inherit
```

### `_reusable-bump-and-tag.yml`

Calcula la siguiente versión SemVer de un paquete NuGet consultando `nuget.org`, crea y empuja el tag git correspondiente y, opcionalmente, abre un GitHub Release con notas autogeneradas. **No publica el paquete**: eso lo hace `_reusable-nuget-publish.yml`. El caller tipicamente los encadena en el mismo run (`workflow_dispatch` con dropdowns) porque un tag creado con `GITHUB_TOKEN` no dispara otros workflows del mismo repo.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `package_id` | string | **requerido** | ID del paquete en nuget.org. Ej: `ObligacionesPorPagar.Notificaciones.Contratos`. Se hace lowercase antes de consultar el feed (la API `v3-flatcontainer` es case-insensitive en el path). |
| `tag_prefix` | string | **requerido** | Prefijo del tag git, sin la versión. Ej: `notificaciones-contratos-v` → produce `notificaciones-contratos-v1.2.3`. |
| `bump_type` | string | **requerido** | `patch`, `minor` o `major`. |
| `initial_version` | string | `0.1.0` | Versión a usar si el paquete nunca fue publicado (404 en nuget.org). |
| `create_github_release` | boolean | `false` | Si es `true`, abre un GitHub Release con `--generate-notes` apuntando al tag recién creado. |
| `nuget_source_base` | string | `https://api.nuget.org/v3-flatcontainer` | Base del feed en formato `v3-flatcontainer`. Cambiar solo para feeds privados con misma API. |

| Output | Descripción |
|---|---|
| `previous_version` | Última versión estable publicada en nuget.org antes del bump (`none` si no había ninguna). |
| `new_version` | Versión calculada por el bump (sin `v`). |
| `new_tag` | Tag completo creado (`tag_prefix + new_version`). |

**Notas de diseño:**

- **Filtra pre-releases**: la API de nuget.org incluye versiones con sufijo (`-beta`, `-rc`). El reusable filtra cualquier versión que contenga `-` antes de calcular el último estable.
- **Validación contra colisión**: aborta si el tag calculado ya existe en el repo. Detecta race conditions o tags creados manualmente fuera de banda.
- **Tag anotado**: `git tag -a` con mensaje informativo (paquete, tag, versión previa). Compatible con `gh release create --verify-tag`.
- **GitHub Release opcional**: usa `--generate-notes` para autogenerar el changelog desde el tag anterior. El primer Release de un paquete listará todos los PRs/commits del repo desde el inicio (ruido inevitable la primera vez).
- **Permisos**: requiere `contents: write` tanto en el reusable como en el caller (los permisos del caller acotan al token).
- **Sin `runner_group`**: corre en `ubuntu-latest`. Solo consume la API de nuget.org y empuja un tag.

**Patrón de consumo** desde el repo aplicativo (workflow `release-nuget.yml` con dropdown de paquete y bump):

```yaml
jobs:
  resolver:
    runs-on: ubuntu-latest
    outputs:
      package_id:   ${{ steps.map.outputs.package_id }}
      tag_prefix:   ${{ steps.map.outputs.tag_prefix }}
      project_path: ${{ steps.map.outputs.project_path }}
    steps:
      - id: map
        run: |
          # Mapea inputs.package (contratos|wolverine|...) a package_id, tag_prefix, project_path

  bump-and-tag:
    needs: resolver
    uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-bump-and-tag.yml@v1
    with:
      package_id: ${{ needs.resolver.outputs.package_id }}
      tag_prefix: ${{ needs.resolver.outputs.tag_prefix }}
      bump_type:  ${{ inputs.bump_type }}
      create_github_release: true

  publish:
    needs: [resolver, bump-and-tag]
    uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-nuget-publish.yml@v1
    with:
      project_path:    ${{ needs.resolver.outputs.project_path }}
      package_version: ${{ needs.bump-and-tag.outputs.new_version }}
    secrets: inherit
```

### `_reusable-nuget-publish-batch.yml`

**Estándar de release NuGet del org (versionado lockstep).** Publica **todos** los paquetes del repo con **una misma versión** por release (un solo tag `v<X>`), empaquetando en paralelo. Es la base para todos los repos de paquetes NuGet.

Por qué lockstep: como todos los paquetes comparten la versión `X`, las **dependencias internas** entre ellos se resuelven solas (todas apuntan a `X`) y el pack con `-p:Version=X` (propiedad global) es correcto. Así **no hay que mantener anclas** de versiones de dependencias internas (ej. el antiguo `Directory.Build.targets`). El costo es la "inflación" de versión (un paquete sin cambios igual sube), aceptable para familias de librerías cohesivas.

Internamente:

- **Job `resolver`**: lee el catálogo del repo (`catalog_path`), calcula **una** versión (último tag `<tag_prefix>*` + `bump_type`, o `version` explícita en el primer release), crea/empuja el tag y, opcional, abre el GitHub Release. Idempotente: si el tag ya existe, entra en modo reintento.
- **Job `publish`** (matriz, `fail-fast: false`): `dotnet pack <proj> -p:Version=X` + `dotnet nuget push --skip-duplicate` de cada proyecto **en paralelo**.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `bump_type` | string | `minor` | `patch`/`minor`/`major`. Deriva la versión del último tag. Ignorado si se da `version`. |
| `version` | string | `""` | Versión explícita `X.Y.Z`. **Obligatoria en el primer release** (aún no hay tag). |
| `tag_prefix` | string | `v` | Prefijo del tag de versión del repo (`v` → `v1.2.3`). |
| `catalog_path` | string | `.github/paquetes-nuget.yml` | Catálogo con `.paquetes[].project_path`. |
| `nuget_source` | string | `https://api.nuget.org/v3/index.json` | Feed destino del push. |
| `global_json` | string | `global.json` | `global.json` para `setup-dotnet`. |
| `create_github_release` | boolean | `true` | Crea un GitHub Release del tag con notas autogeneradas. |
| `release_ref` | string | `refs/heads/main` | Ref desde el cual se permite liberar. |

| Output | Descripción |
|---|---|
| `version` | Versión publicada (sin prefijo). |
| `tag` | Tag creado (`tag_prefix` + versión). |

| Secret | Descripción |
|---|---|
| `NUGET_API_KEY` | **Requerido.** API key con permiso de push al feed. Los callers pasan `secrets: inherit`. |

**Notas de diseño:**

- **No declara `concurrency`** — lo hace el caller (compartir el grupo entre caller y reusable provoca deadlock; misma lección que `_reusable-npm-publish.yml`). El caller usa `cancel-in-progress: false`.
- **Permisos por job**: `resolver` con `contents: write` (empuja tag / abre Release); `publish` con `contents: read`. El caller concede `contents: write`.
- **Primer release**: como aún no hay tag `<tag_prefix>*`, hay que pasar `version` explícita (ej. `1.0.0`). Después se usa `bump_type` (deriva del último tag).
- **Lockstep ≠ single-package**: este reusable versiona y publica TODO el repo junto. Para versionado independiente por paquete siguen disponibles `_reusable-bump-and-tag.yml` + `_reusable-nuget-publish.yml`.

**Patrón de consumo** desde el repo de paquetes — catálogo + caller mínimo. El reusable lee el catálogo, así que el caller no necesita un job `resolver`:

```yaml
# .github/paquetes-nuget.yml  (única fuente de verdad de QUÉ se publica)
paquetes:
  - package_id: Foo.Contratos
    project_path: src/Foo.Contratos/Foo.Contratos.csproj
  - package_id: Foo.Wolverine
    project_path: src/Foo.Wolverine/Foo.Wolverine.csproj
```

```yaml
# .github/workflows/release-nuget.yml
name: Release NuGet
on:
  workflow_dispatch:
    inputs:
      bump_type:
        description: "Bump de la versión del repo (desde el último tag v*)"
        type: choice
        options: [patch, minor, major]
        default: minor
      version:
        description: "Versión explícita X.Y.Z (obligatoria en el primer release)"
        type: string
        default: ""
      crear_github_release:
        description: "Crear GitHub Release del tag"
        type: boolean
        default: true

permissions:
  contents: write
concurrency:
  group: release-nuget-${{ github.workflow }}
  cancel-in-progress: false

jobs:
  release:
    uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-nuget-publish-batch.yml@v1
    with:
      bump_type: ${{ inputs.bump_type }}
      version: ${{ inputs.version }}
      create_github_release: ${{ inputs.crear_github_release }}
    secrets: inherit
```

> Repo nuevo de paquetes: agrega `.github/paquetes-nuget.yml` (lista de `project_path`) + el caller de arriba, y declara el secret `NUGET_API_KEY`. El **primer release** se hace con `version` explícita (ej. `1.0.0`); luego `bump_type` deriva del último tag.

### `_reusable-cleanup-acr-pr.yml`

Quita tags `pr-*` del ACR. Dos modos:

- **Dirigido** (`pr_number` provisto): quita `pr-{N}` y `pr-{N}-*` en cada repo. El caller (workflow `pull_request: closed`) ya sabe que el PR cerró. Combinado con `keep_sha7`, se usa también para **cleanup intra-PR** desde el wrapper `pr-imagen-docker.yml`: cada push borra los `pr-{N}-{shaPrev}` obsoletos preservando el alias y el SHA recién publicado.
- **Barrido** (sin `pr_number`): consulta el estado de cada PR contra la API de GitHub y quita los cerrados hace más de `min_age_days`. Además purga los manifests huérfanos (ver abajo).

**Retención garantizada.** Sobre ambos modos rige un piso que ninguna otra regla levanta: cada repositorio conserva su **última imagen `pr-*`** y sus **3 últimas `main-*`** (con sus alias mutables `pr-{N}` y `main-latest`, que apuntan al mismo manifest). El skip se evalúa antes que `keep_sha7` y antes de consultar el estado del PR, y una aserción al final del job falla el run si la garantía no se cumplió. Consecuencia buscada: al cerrar un PR sin merge, si su `pr-{N}-{sha7}` es el más reciente del repositorio, se conserva hasta que otro PR lo reemplace.

**Tolerante a fallos transitorios.** Cada `untag` y cada **lectura del ACR de la que depende la purga** (`show-tags`, `manifest list-metadata`, `manifest show`) se reintentan 3 veces con backoff lineal. Si aun así falla, el tag se anota y el barrido **sigue con el resto**; el job falla al final, con la lista de lo que quedó pendiente y el recuento de lo que sí se limpió. Cinco fallos seguidos cortocircuitan el barrido: si el ACR no responde, reintentar tag por tag sólo consume el timeout de 30 minutos. Antes cualquier error abortaba el job en el acto, y como el barrido es semanal volvía a morir en el mismo punto siete días después — `ObligacionesPorPagar.Radicacion` encadenó cuatro semanas así por fallos de resolución DNS en el runner, con el registry en 495 GB sobre una cuota de 10 GB.

**Borra por tag, no por manifest.** Usa `az acr repository untag`, no `az acr repository delete --image repo:tag` — este último borra el manifest y **todos** los tags que lo referencian. Importa porque el promote a main re-taguea el mismo manifest (`docker pull pr-{N}-{sha7}` → `docker push main-{X}`): borrar por manifest se llevaba en cascada el `main-{X}` que el deploy tenía vivo.

**Purga de huérfanos.** Como `untag` no libera bytes, el modo barrido borra por digest los manifests que llevan más de **7 días** sin ningún tag **y** que ningún manifest etiquetado referencia. Esa segunda condición no es opcional: las imágenes se publican como índices OCI multi-plataforma, y los manifests hijos del índice no llevan tag propio — un filtro por `tags == null` los vería como huérfanos y purgarlos rompería el `main-<sha7>` que el índice etiqueta. El margen existía en 30 días para el caso en que un digest importa por sí mismo —Swarm lo fija al desplegar y lo reusa si una tarea necesita re-pull—; con el conjunto desplegado protegido por su tag, un manifest sin tag ya no puede ser el de un servicio vivo, así que el margen sólo tiene que cubrir operaciones en vuelo y baja a 7 días.

La lista de digests referenciados sale de **un solo inventario** (`az acr manifest list-metadata`) leído **después** del bucle de untag —`tags_desc` es de antes y ya no describe la realidad— del que salen las dos mitades de la decisión: los manifests **con** tag, que hay que resolver con `az acr manifest show` para no purgar a sus hijos, y los **sin** tag, que son los candidatos. Al venir del mismo snapshot no hay ventana entre una lectura y la otra.

La resolución va **por digest, no por tag**: varios tags apuntan al mismo índice —en `croxpdeveus2001`, 1.526 tags sobre 729 manifests—, así que resolver por tag duplica las llamadas y con ellas las oportunidades de tropezar con la guarda. Si una falla después de sus 3 intentos (throttling del ACR, red, token vencido a mitad del run), los hijos de ESE índice quedan fuera de la lista y se verían como huérfanos. Un índice que desapareció entre el inventario y su resolución no cuenta como fallo: es una carrera con otro run, no hay índice vivo que proteger y sus hijos son huérfanos de verdad.

Los reintentos existen porque **el ACR Basic falla transitoriamente aun con red sana**: en la limpieza manual de `croxpdeveus2001` fallaron 4 de 1.526 verificaciones con `manifest show` y 4 de 6.718 borrados, y los 8 resolvieron al primer reintento — del orden del 0,2%. Sobre los cientos de lecturas de un barrido completo, esa tasa basta para que la guarda se dispare casi siempre, y entonces el barrido desetiqueta **sin liberar un solo byte** mientras el log dice que corrió. Así llegó `croxpdeveus2001` a 538,57 GB sobre los 10 GB del tier Basic, y hubo que limpiarlo fuera de banda (6.718 huérfanos, hasta 26,1 GB).

El borrado va en **dos fases**: primero se decide qué purgar, secuencialmente y dejando cada descarte explicado en el log; después se borra en paralelo (`-P 4`, por debajo del `-P 6` del recorrido, porque esta fase borra y aquella sólo lee). El borrado era el 85% del tiempo del job —1047 purgas secuenciales a ~1,5 s consumieron 26 de los 30 minutos del timeout en el primer barrido real de Contabilidad, que murió sin terminar—, y como los manifests son independientes entre sí, paralelizarlo no cambia ninguna decisión. Un borrado que falla no pierde nada: el manifest sigue ahí, se avisa con un `::warning::` y el barrido siguiente lo reintenta. Por eso la purga es **fail-closed por repositorio**: si el inventario no se pudo leer, o algún índice no se pudo resolver, el job emite un `::warning::` y **omite la purga en ese repositorio**, dejando el untag de `pr-*` intacto. Se pierde espacio hasta el barrido siguiente; no se pierde una imagen desplegada, que es irrecuperable.

Y como esa omisión significa que ahí el barrido **no liberó bytes**, el resumen del job la dice en voz alta: lista los repositorios que quedaron sin purgar con su motivo, y si el barrido purgó **cero** manifests avisa explícitamente que no se liberó espacio. Un barrido que desetiqueta mucho y purga nada no debe leerse como exitoso.

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `acr_name` | string | **requerido** | ACR del BC (ej. `croxpdeveus2001`). |
| `repository_prefix` | string | **requerido** | Prefijo del repo en ACR (ej. `oxp`). |
| `runner_group` | string | **requerido** | Runner group self-hosted del BC donde corre el cleanup (ej. `swarm-deploy-oxp`). |
| `repositories_json` | string (JSON) | `[]` | Si vacío, descubre todos. |
| `pr_number` | string | `""` | Modo dirigido si se da. |
| `keep_sha7` | string | `""` | Sólo en modo dirigido. Preserva `pr-{N}` y `pr-{N}-{keep_sha7}`; borra el resto. Para cleanup intra-PR. |
| `min_age_days` | number | `7` | Solo en modo barrido. |
| `dry_run` | boolean | `false` | Lista sin borrar. |
| `keep_last_pr` | number | `3` | Tags `pr-*` inmutables que cada repositorio conserva pase lo que pase. |
| `keep_last_main` | number | `3` | Tags `main-*` que cada repositorio conserva. Solo tiene efecto con la poda de `main-*` habilitada. |
| `runner_group_prod` | string | `""` | Runner group del swarm de **producción** del BC. Declararlo habilita la poda de `main-*` (ver [§8](#8-política-de-retención-de-imágenes)); vacío ⇒ los `main-*` se conservan todos. |

### `_reusable-terraform-plan.yml`

Ciclo `terraform plan` de los repos `*.Infraestructura`. Dos jobs: **`validate`**
(`fmt -check` + `init -backend=false` + `validate`, **sin secretos ni Azure**, corre
en todo PR incluido Dependabot) y **`plan`** (OIDC + backend azurerm + comentario en
el PR, se saltea para PRs de Dependabot con `if: github.actor != 'dependabot[bot]'`).
El backend se deriva de `bounded_context` + `environment` (dev →
`rg-tfstate-<bc>-eus2-001` / `sttfstate<bc>eus2001` / `<bc>-dev.tfstate`; prod →
`rg-tfstate-<bc>-prod-eus2-001` / `sttfstate<bc>prodeus2001` / `<bc>-prod.tfstate`).
El job `plan` declara `environment:` como **GitHub Environment del caller**
(`vars`/`secrets` resuelven primero al Environment y caen a repo-level). Los
TF_VAR_* comunes se leen de `vars`/`secrets` del caller (que pasa
`secrets: inherit`); los por-BC llegan por la convención **`TFVAR_*`** (toda var
del caller `TFVAR_<NOMBRE>` — org/repo/Environment — se exporta como
`TF_VAR_<nombre>` y gana sobre `extra_tf_vars_json`, que queda como vía legada;
valores multilínea y `TFVAR_ENVIRONMENT` se rechazan — `TF_VAR_environment` lo
fija el input `environment`). ⚠️ Un `TFVAR_*` por ambiente definido a nivel repo
se filtra a prod si el Environment `prod` no lo redefine: ver
[Precedencia `vars`](#precedencia-vars). Fail-closed: overrides `backend_*` con marcador
`prod` exigen `environment=prod`; `environment` debe venir **en minúsculas**
(el valor crudo viaja al subject OIDC y Entra lo matchea case-sensitive).

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `bounded_context` | string | **requerido** | BC corto (`cont`/`asis`/`impu`/`oxp`). Deriva el backend. |
| `environment` | string | `dev` | Ambiente (`dev`/`prod`), **en minúsculas**. Deriva el backend, se declara como GitHub Environment del caller y se exporta como `TF_VAR_environment`. El comentario del plan usa marker por ambiente (dev conserva el histórico). |
| `tf_version` | string | `1.9.8` | Versión de Terraform. |
| `working_directory` | string | `infra` | Directorio de los `.tf`. |
| `extra_tf_vars_json` | string (JSON) | `{}` | `{ "<tf_var>": "<valor>" }` **no sensible** (legado; preferir `TFVAR_*`, que gana). Se exporta como `TF_VAR_<key>`. |
| `plan_lock_timeout` | string | `5m` | `-lock-timeout` del plan. |
| `comment_on_pr` | boolean | `true` | Publica/actualiza el comentario del plan en el PR. |
| `comment_max_chars` | number | `60000` | Trunca el comentario por encima de este largo. |
| `backend_resource_group` / `_storage_account` / `_container` / `_key` | string | (deriva de BC + env; `_container`: `tfstate`) | Overrides del backend. Con marcador `prod` exigen `environment=prod` (fail-closed). |

Secrets (vía `secrets: inherit` del caller): `VM_ADMIN_PASSWORD`, `GH_RUNNER_PAT`, `SINCOERP_PASSWORD` (OXP/cont), `FLAGSMITH_API_KEY` (cont) y `POSTGRESQL_ADMIN_PASSWORD` (cplane; **una sola línea** — la ruta `emit` no valida multilínea, a diferencia de `TFVAR_*`); vacíos se omiten.

### `_reusable-terraform-apply.yml`

`terraform apply` de los `*.Infraestructura`: en dev corre en `push` a main
(post-merge); en prod SOLO por `workflow_dispatch` del caller. Un job autenticado
(OIDC + backend): `[gate]` → `init` → `validate` → `plan` → `apply -auto-approve`.
`concurrency: infra-apply-<bc>-<environment>` con `cancel-in-progress: false`
(nunca aborta un apply en curso). Backend, GitHub Environment, convención
`TFVAR_*` y reglas fail-closed (`backend_*` con `prod` ⇒ `environment=prod`;
`environment` en minúsculas): igual que en el plan.

**Gate de actor (A5)**: con `authorized_actor_team` poblado, el apply valida vía
API que `github.actor` — y en un re-run también `github.triggering_actor`, si
difiere — sea miembro **activo** del team, antes de tocar Terraform. Invariantes
prod (fail-closed): `environment=prod` ⇒ team obligatorio (su ausencia falla el
job), apply solo desde `refs/heads/main` y solo por `workflow_dispatch` (un
caller prod conectado a `push` es denegado: el apply prod es un acto deliberado,
no un post-merge automático).

| Input | Tipo | Default | Descripción |
|---|---|---|---|
| `bounded_context` | string | **requerido** | BC corto. Deriva el backend. |
| `environment` | string | `dev` | Ambiente (`dev`/`prod`), **en minúsculas**. Deriva el backend, GitHub Environment del caller y `TF_VAR_environment`; en prod activa el gate obligatorio. |
| `authorized_actor_team` | string | `""` | Slug del team autorizado a aplicar. Vacío ⇒ sin gate SOLO fuera de prod. Requiere `ACTOR_GATE_TOKEN`. |
| `tf_version` | string | `1.9.8` | Versión de Terraform. |
| `working_directory` | string | `infra` | Directorio de los `.tf`. |
| `extra_tf_vars_json` | string (JSON) | `{}` | Igual que en plan (legado; preferir `TFVAR_*`). |
| `apply_lock_timeout` | string | `10m` | `-lock-timeout` de plan y apply. |
| `backend_resource_group` / `_storage_account` / `_container` / `_key` | string | (deriva de BC + env; `_container`: `tfstate`) | Overrides del backend. Con marcador `prod` exigen `environment=prod` (fail-closed). |

Secrets (vía `secrets: inherit` del caller): mismos que
`_reusable-terraform-plan.yml`, más `ACTOR_GATE_TOKEN` (obligatorio cuando el
gate está activo: fine-grained PAT u token de App con `Organization members:
Read`; el `GITHUB_TOKEN` del run NO sirve).

---

## 3. Convención de tags

**Una sola fórmula** para tags inmutables:

```
{acr}.azurecr.io/{prefix}/{name}:{contexto}-{sha7}
```

`{contexto}` se calcula automáticamente desde el evento de GitHub:

| Evento | `{contexto}` | Ejemplo |
|---|---|---|
| `pull_request` | `pr-{n}` | `pr-123-abc1234` |
| `push` a `main` | `main` | `main-abc1234` |
| `workflow_dispatch` u otros | `manual` | `manual-abc1234` |

**Alias mutables** (publicados en paralelo al inmutable cuando aplica):

| Alias | Cuándo se mueve | Para qué |
|---|---|---|
| `pr-{n}` | Cada commit del PR | Que el dev haga `docker pull ...:pr-123` sin copiar el SHA. |
| `main-latest` | Cada push a `main` | Conveniencia para devs que quieren "lo último de main". |

**Promoción a otros ambientes (futuro):** `staging`, `prod` se mueven por **re-tag, no por rebuild**. Misma imagen exacta promovida vía `docker tag` + `docker push`. Esto garantiza que lo que va a prod es bit-a-bit lo que pasó staging.

---

## 4. Convenciones generales

- **Naming en ACR:** `{repository_prefix}/{servicio}-{componente}` en kebab-case. Ej. en OXP: `oxp/radicacion-comandos-api`, `oxp/radicacion-grpc-api`, `oxp/reconocimiento-procesamiento`.
- **Idioma:** los workflows, descripciones y commits van en español (alineado con `CLAUDE.md`).
- **Permisos:** todo workflow declara `permissions:` mínimo. El default global se asume `read-all` y se sube a `write` solo en steps específicos (ej: comentar PR).
- **Acciones de terceros:** versionadas con tag mayor (`@v4`). Para hardening futuro se pueden pinnear con SHA.
- **Concurrency:**
  - PR: `concurrency: { group: '${workflow}-${ref}', cancel-in-progress: true }` — si llegan 5 commits rápidos, solo el último termina.
  - Main: `cancel-in-progress: false` — nunca abortar un deploy en curso.
- **Etiquetas OCI:** `_reusable-docker-build-push` agrega `org.opencontainers.image.source/revision/created` a cada imagen para trazabilidad.

---

## 5. Onboardear un repo nuevo

Asumiendo el repo `Cosmos-SincoERP/<MiRepo>` con uno o más Dockerfiles:

1. **Declarar las imágenes** — crear `<MiRepo>/.github/imagenes-docker.yml` con la lista:
   ```yaml
   imagenes:
     - name: mirepo-comandos-api
       dockerfile: src/Comandos.API/Dockerfile
       context: .
     - name: mirepo-worker
       dockerfile: src/Worker/Dockerfile
       context: .
   ```

2. **Crear el stack de Swarm** — `<MiRepo>/deploy/stack.dev.yml` que use `${ACR_LOGIN_SERVER}`, `${REPOSITORY_PREFIX}` y `${IMAGE_TAG}` para apuntar a las imágenes.

3. **Crear los 4 wrappers** en `<MiRepo>/.github/workflows/`:
   - `pr-imagen-docker.yml` — en `pull_request`: tests → docker build/push.
   - `main-deploy-dev.yml` — en `push` a `main`: tests → docker build/push → deploy → re-tag `dev`.
   - `pr-cierre-cleanup.yml` — en `pull_request: closed`: cleanup dirigido.
   - `cleanup-acr-semanal.yml` — en `schedule`: barrido.

   Cada wrapper invoca el reusable correspondiente con `uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-<x>.yml@v1`.

   **Patrón ejemplo** del wrapper de PR (con descubrimiento dinámico de la matriz desde `imagenes-docker.yml`):
   ```yaml
   jobs:
     resolver:
       runs-on: ubuntu-latest
       outputs:
         images_json: ${{ steps.read.outputs.images_json }}
       steps:
         - uses: actions/checkout@v5
         - id: read
           run: echo "images_json=$(yq -o=json '.imagenes' .github/imagenes-docker.yml | jq -c .)" >> "$GITHUB_OUTPUT"

     tests:
       uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-tests-dotnet.yml@v1

     docker:
       needs: [resolver, tests]
       uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-docker-build-push.yml@v1
       with:
         images_json: ${{ needs.resolver.outputs.images_json }}
   ```

4. **Validar acceso al runner** — confirmar que el repo está dentro de la org `Cosmos-SincoERP` (los runners self-hosted están a nivel organización, en el runner group del BC —ej. `swarm-deploy-oxp`—, labels `[azure, swarm-deploy]`).

5. **Abrir un PR de prueba** — verificar que la matriz construya, publique al ACR y comente el PR con los tags.

> Para el piloto Radicación, los wrappers ya están en `ObligacionesPorPagar.Radicacion/.github/workflows/`. Úsalos como referencia.

---

## 5b. Onboardear un front nuevo en el patrón de deploy

Asumiendo el repo `Cosmos-SincoERP/<MiFront>` con un SPA construido con Bun + Vite. **NO hay GitHub Actions secrets que configurar** — la auth a Azure se resuelve por la Managed Identity de la VM que hostea el self-hosted runner (mismo patrón que los repos .NET ya onboardeados).

1. **Storage Account: ya existe, es compartido** — los fronts del plane **no** provisionan un SA por proyecto. Todos los de un ambiente comparten uno (en dev, `stfrontappldeveus2001`, RG `rg-appl-dev-eus2-001`), aprovisionado una sola vez por la infra de **ApplicationPlane** (static website con SPA fallback `404 → index.html`, detrás del Front Door que sirve `/*`). Un front nuevo solo agrega su namespace bajo `$web/<app>/`; no requiere cambios de Terraform en el repo de Infraestructura del BC.

2. **Otorgar a la MI de la VM del BC acceso al SA compartido** — `Storage Blob Data Contributor` sobre `stfrontappldeveus2001` lo tiene hoy el SP de tfops, **no la MI de la VM** del BC (que es quien corre el deploy desde el self-hosted runner). Hasta que se incorpore al provisioning de ApplicationPlane, asignarlo manualmente una vez por BC (acá con OXP de ejemplo: la VM vive en el RG del BC, el SA en `rg-appl-dev-eus2-001`):

   ```bash
   MI_PRINCIPAL_ID=$(az vm show -g rg-oxp-dev-eus2-001 -n vm-oxp-dev-eus2-001 \
     --query identity.principalId -o tsv)
   SA_ID=$(az storage account show -g rg-appl-dev-eus2-001 -n stfrontappldeveus2001 \
     --query id -o tsv)
   az role assignment create \
     --assignee-object-id "$MI_PRINCIPAL_ID" \
     --assignee-principal-type ServicePrincipal \
     --role "Storage Blob Data Contributor" \
     --scope "$SA_ID"
   ```

   Cuando el patrón se generalice, incorporar esta asignación al provisioning de ApplicationPlane que crea el SA (un grant por cada MI de VM de BC que despliegue fronts).

3. **Declarar la plantilla del `env.js` en el repo del front** — crear `<working_directory>/.deploy/env.js.tmpl` con los placeholders `${VAR_NAME}` que la app necesite. Cero cambios en este repo de Infraestructura para agregar variables nuevas.

   Ejemplo mínimo para un SPA que usa SignalR + auto-save:

   ```js
   // .deploy/env.js.tmpl
   window.__APP_CONFIG__ = {
     apiBaseUrl: "${API_BASE_URL}",
     signalrHubUrl: "${SIGNALR_HUB_URL}",
     autoSaveIntervalMs: ${AUTO_SAVE_INTERVAL_MS},
   };
   ```

   Convención de mapeo a Key Vault:

   | Placeholder en template | Secret en KV (con `app_name: oxp`) |
   |---|---|
   | `${API_BASE_URL}` | `front-oxp-api-base-url` |
   | `${SIGNALR_HUB_URL}` | `front-oxp-signalr-hub-url` |
   | `${AUTO_SAVE_INTERVAL_MS}` | `front-oxp-auto-save-interval-ms` |

   **Escape hatch** — si una var del template debe leer de un secret con nombre custom (ej. uno compartido entre varios fronts), declarar `<working_directory>/.deploy/env.map`:

   ```
   # .deploy/env.map (opcional) — overrides de la convención
   LEGACY_API=shared-legacy-api-url
   FEATURE_FLAGS=front-shared-feature-flags
   ```

   Las vars no listadas siguen la convención.

4. **Sembrar los secrets en Key Vault** — para cada `${VAR_NAME}` del template, crear el secret correspondiente:

   ```bash
   # Ejemplo con OXP en dev: usar el KV del BC y del ambiente destino.
   KV=kv-oxp-dev-eus2-001
   APP=oxp   # mismo valor que app_name del workflow

   # Para cada placeholder: VAR_NAME → front-${APP}-var-name (lowercase, _ → -)
   az keyvault secret set --vault-name "$KV" --name "front-${APP}-api-base-url"          --value ""
   az keyvault secret set --vault-name "$KV" --name "front-${APP}-signalr-hub-url"       --value "/notificaciones/hub"
   az keyvault secret set --vault-name "$KV" --name "front-${APP}-auto-save-interval-ms" --value "10000"
   ```

   La MI de la VM ya tiene `Key Vault Secrets User` sobre el KV (lo otorga `module.key_vault.vm_secrets_user`), así que el step de lectura del workflow funciona sin cambios.

5. **Validar acceso al runner** — confirmar que el repo está dentro de la org `Cosmos-SincoERP` y autorizado en el runner group del BC (ej. `swarm-deploy-oxp`; el mismo que usan sus repos .NET). El workflow pide los labels `[self-hosted, azure, swarm-deploy]` — son los que ya tiene el runner provisionado por la VM.

6. **Caller workflow** — crear `<MiFront>/.github/workflows/deploy.yml` (valores de ejemplo: OXP en dev; los de cada BC salen del catálogo, ver [§9](#bounded-contexts-registrados)):

   ```yaml
   name: deploy

   on:
     push:
       branches: [main]

   permissions:
     contents: read

   concurrency:
     group: deploy-${{ github.ref }}
     cancel-in-progress: false

   jobs:
     deploy:
       uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-deploy-front.yml@v1
       with:
         app_name: oxp                                  # 2-8 chars, alfanum minúscula
         environment: dev
         storage_account_name: stfrontappldeveus2001    # SA compartido de fronts del plane (RG rg-appl-dev-eus2-001)
         web_endpoint: https://stfrontappldeveus2001.z20.web.core.windows.net/oxp/
         key_vault_name: kv-oxp-dev-eus2-001
         runner_group: swarm-deploy-oxp                 # runner group del BC (input requerido)
   ```

   Notas:
   - **No se necesita `id-token: write`** — la auth es por Managed Identity, no OIDC.
   - **No se necesita `secrets: inherit`** — el workflow no consume ningún GH Actions secret de Azure. Si en el futuro se agrega algún secret sensible (ej. token a un servicio externo), recién ahí.
   - `cancel-in-progress: false` evita abortar deploys en curso (mismo criterio que `infra-apply`).

7. **Ajustes en el código del front** — el SPA debe cargar `env.js` antes del bundle de Vite y leer config desde `window.__APP_CONFIG__`. Ver el código del piloto `ObligacionesPorPagar.Front` como referencia (`feat/runtime-config`):
   - `index.html` agrega `<script src="/env.js"></script>` antes de `src="/main.tsx"`. En build el plugin `pinEnvJsTo(VITE_APP_BASE)` lo reescribe a `<script src="/<app_name>/env.js">` para que el browser lo resuelva bajo el prefijo del front.
   - `vite.config.ts` toma `base: process.env.VITE_RELEASE_BASE ?? '/'` para que los assets apunten a `/<app_name>/releases/<sha>/`.
   - `public/env.js` aporta defaults para `bun run dev` (no se publica al Storage; el del Storage lo arma el workflow desde la plantilla del front + KV).

8. **Abrir un PR de prueba** — el workflow se dispara al merge a `main`. Verificar:
   - Job verde, smoke test OK.
   - `https://<storage>.z20.web.core.windows.net/<app_name>/env.js` devuelve los valores resueltos.
   - `https://<storage>.z20.web.core.windows.net/<app_name>/releases/<sha>/index.html` existe.

> **Para agregar/quitar variables del `env.js`:** editar `.deploy/env.js.tmpl` en el repo del front + crear/borrar el secret correspondiente en KV. Cero cambios en este repo de Infraestructura.

---

## 6. Tirar una imagen de PR localmente

Los devs pueden usar las imágenes de un PR para sus ambientes locales antes de mergear (ejemplo con el ACR de OXP; cada BC tiene el suyo):

```bash
# Login al ACR (una vez por sesión)
az acr login --name croxpdeveus2001

# Última imagen del PR #123 (alias mutable)
docker pull croxpdeveus2001.azurecr.io/oxp/radicacion-comandos-api:pr-123

# O un commit específico del PR (inmutable)
docker pull croxpdeveus2001.azurecr.io/oxp/radicacion-comandos-api:pr-123-abc1234
```

El comentario automático en cada PR contiene los `docker pull` listos para copiar/pegar.

---

## 7. Troubleshooting

| Síntoma | Causa probable | Diagnóstico / arreglo |
|---|---|---|
| `denied: requested access to the resource is denied` al hacer `docker push` | La MI de la VM no tiene rol `AcrPush` | Verificar con `az role assignment list --assignee <MI-principal-id>`. Aplicar PR de Terraform si falta. |
| `az login --identity` falla con `MSI: failed to acquire token` | La VM perdió la MI o no propagó el token AAD | `sudo systemctl status walinuxagent`; reiniciar la VM si es necesario. El cloud-init tiene reintentos. |
| Runner self-hosted aparece offline en GitHub | Servicio del runner detenido | SSH a la VM, `sudo systemctl status actions.runner.*`. Reiniciar con `sudo systemctl restart`. |
| Build muy lento en el primer run | Cache local frío | Normal en el primer build. Las siguientes corridas reutilizan capas. |
| `docker stack config` falla con "service references undefined variable" | Falta una variable de entorno que el compose espera | Revisar `env_vars_json` del wrapper o el `imagenes-docker.yml`. |
| El alias `pr-{n}` apunta al commit anterior | Race condition entre dos pushes seguidos | Re-correr manualmente el último workflow del PR (Re-run failed jobs / Re-run all jobs). |
| `gh pr view` falla en cleanup barrido | El `GITHUB_TOKEN` del workflow no tiene `pull-requests: read` | Verificar `permissions:` del wrapper que invoca el reusable. |

Para errores nuevos, capturar el log del job, el contexto (PR/main) y el repo afectado, y abrir un issue en este repo de Infraestructura con etiqueta `cicd`.

---

## 8. Política de retención de imágenes

El ACR está en SKU **Basic**, que no soporta retention policies nativas. La retención se implementa vía workflow:

- **Piso invariante:** cada repositorio conserva siempre su **última imagen `pr-*`** y sus **3 últimas `main-*`**, sin importar qué modo del cleanup corra ni qué responda la API de GitHub. Es lo que garantiza que el deploy a dev nunca se quede sin binario.
- **Poda de `main-*`: opt-in, y sólo con el conjunto desplegado a la vista.** El caller la habilita declarando `runner_group_prod`. Sin ese input el cleanup se comporta como siempre: los `main-*` no son candidatos y se conservan todos.

  Cuando está activa, el conjunto protegido son los últimos `keep_last_main` (3 por defecto) **más todo lo que los swarms de dev y prod tienen corriendo**, leído con `docker service inspect` en cada runner. Esa exclusión no es un extra: **producción consume el mismo ACR dev (D-ACR) y sólo avanza por `workflow_dispatch` deliberado**, así que queda muy por detrás de dev — en `oxp/Radicación` son 79 deploys a dev por 8 promociones a prod en 30 días, unos 10 `main-*` de distancia. Podar por «últimos N» a secas le borraría a producción la imagen que está corriendo, y el síntoma no aparece hasta el primer re-pull.

  Si la lectura de los swarms no devuelve nada, no se poda ningún `main-*` en esa corrida (fail-closed), y una aserción al final del job verifica tag por tag que todo lo protegido siguiera existiendo.

  Los jobs que leen los swarms emiten `<repo>:<tag>`, no el tag suelto: dos servicios del mismo BC comparten el `main-{sha7}` del commit que los construyó, así que sin el repositorio no se sabe a cuál pertenece. Una guarda de formato falla el job si esa forma cambia, para que la exclusión no se quede en silencio sin proteger nada.
- **Intra-PR:** cada push del PR quita los `pr-{n}-{shaPrev}` obsoletos, preservando el alias y el SHA recién publicado.
- **Al cerrar un PR sin merge:** `pr-cierre-cleanup.yml` quita `pr-{n}` y sus `pr-{n}-*`. Si el PR se mergeó **no** corre: el promote de `main-deploy-dev.yml` necesita esos tags.
- **Barrido semanal:** `cleanup-acr-semanal.yml` corre los lunes 03:00 UTC y quita cualquier `pr-*` cuyo PR cerró hace más de 7 días (red de seguridad por si el cierre no disparó cleanup), poda los `main-*` fuera de los últimos 3 cuando el caller habilitó la poda, y purga los manifests con más de 7 días sin ningún tag que además no sean hijos de un índice etiquetado.
- **Imágenes `main-*` y `dev`:** no se borran automáticamente. Si el volumen crece demasiado, se evaluará subir a SKU Standard para retention policy declarativa o agregar un cleanup adicional.

El cleanup quita tags con `az acr repository untag`, nunca con `az acr repository delete --image repo:tag`: este último borra el manifest y **todos** los tags que lo comparten, y como el promote a main re-taguea el mismo manifest que el PR, ese borrado se llevaba en cascada el `main-{sha7}` desplegado. El espacio lo recupera la purga de huérfanos, que sí borra por digest.

Para revisar manualmente lo que se eliminaría sin borrar nada:

```bash
# Desde un workflow_dispatch del wrapper, pasar dry_run: true.
```

---

## 9. Decisión de plataforma vs decisión de bounded context

Los reusables y plantillas separan deliberadamente **forma** (decisión de plataforma, vive aquí, neutral al BC) de **valores** (decisión del bounded context, lo elige cada repo aplicativo o cada `<BC>.Infraestructura`). El repo `.github` es el lugar neutro; cada `<BC>.Infraestructura` apunta sus wrappers a `uses: Cosmos-SincoERP/.github/.github/workflows/_reusable-X.yml@v1`.

| Plataforma (vive aquí, no cambia entre BCs) | Bounded context (lo elige cada BC) |
|---|---|
| Contrato de `images_json` (`name + dockerfile + context`) | La lista concreta de imágenes |
| Fórmula de tags `{ref_context}-{sha7}` y reglas de alias mutable | — |
| Mecánica del Swarm secret versionado por sha256[:8] | El **prefijo** del Swarm secret (`swarm_secret_prefix`) |
| División hosted/self-hosted y semántica de la label del runner | La **label** concreta (`runner_label`) y el **runner group** de GitHub (`runner_group`) |
| Forma de los 4 wrappers + `imagenes-docker.yml` + `stack.yml` | Valores concretos: `acr_name`, `repository_prefix`, `key_vault_name`, `buildx_builder_name`, networks Swarm |
| Snippet `AddKeyPerFile("/run/secrets")` en .NET | — |

Si un cambio te exige tocar la columna izquierda, es una decisión de plataforma — pásalo por revisión cuidadosa porque afecta a todos los BCs. Si solo toca la columna derecha, es ajuste de BC y vive en el catálogo `bounded-contexts.yml` (entrada del BC) o en el wrapper del repo aplicativo.

### Bounded contexts registrados

El catálogo de bounded contexts —con los valores de cada uno para los inputs de la columna derecha (ACR, Key Vault, prefijos, builder, runner group, networks)— vive en `Cosmos-SincoERP/Cosmos.AgentSkills`, en `.claude/skills/onboard-dotnet-repo/bounded-contexts.yml`. Es la **única** fuente de verdad: este README no la duplica, para no desincronizarse cada vez que se registra un BC. Los valores `oxp` que aparecen en los ejemplos de este documento son eso, ejemplos.

Para registrar un BC nuevo: invocar la skill **`/provision-bc-infra`** desde el cwd del repo `Cosmos.AgentSkills`. La skill clona el repo aplicativo del BC en read-only, detecta sus dependencias Azure (OpenAI, DocIntel, Storage Blobs, RabbitMQ, Postgres) por grep de PackageReferences y appsettings, propone los módulos Terraform a incluir/excluir, y orquesta end-to-end (gh repo create, scaffold mecánico, ediciones de TF según los hallazgos, bootstrap externo Azure, runner group org-level, push inicial de main, PR de validación del primer plan, y registro del BC en este catálogo) con confirmación explícita en cada paso costoso. Es idempotente: si el flujo se interrumpe, re-invocar la skill detecta el estado y propone retomar desde donde quedó.

Para hacerlo a mano (sin la skill), las piezas viven en `.claude/skills/provision-bc-infra/`:
- `SKILL.md` — secuencia de pasos (sirve como referencia humana).
- `scripts/scaffold-bc-infra.sh` — el rebrand mecánico oxp → bc-key sobre OPP.Infraestructura.
- `scripts/investigate-app-repo.sh` — la detección de dependencias del repo aplicativo.

#!/bin/bash
# docker-refresh.sh — Detects when to restart/rebuild Docker services after push or PR creation.
# Logic:
#   - Hot reload (bind mounts detected) → no action needed
#   - No hot reload → restart service
#   - Dependency/Dockerfile changed en lo recién pusheado (rango más abajo) → full rebuild
# Outputs instructions for the agent to execute.

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

# Only intercept git push and gh pr create
if ! echo "$COMMAND" | grep -qE '^\s*git\s+push|gh\s+pr\s+create'; then
  exit 0
fi

# Árbol de la sesión: ".cwd" del payload si viene no vacío (en una sesión de
# worktree el proceso corre en el checkout principal y ".cwd" es el worktree),
# el cwd del proceso si no (misma regla que post-pr-create, vía
# guard_session_dir). Un ".cwd" que no es directorio, o una lib ausente, deja
# el aviso sin emitir con el motivo en stderr — nunca se cae al árbol del
# proceso. El valor de ".cwd" no se interpola en ningún mensaje.
LIB_GM="${0%/*}/lib/guard-matching.sh"
# shellcheck source=lib/guard-matching.sh
[ -r "$LIB_GM" ] && . "$LIB_GM"
if ! type guard_session_dir > /dev/null 2>&1; then
  echo "docker-refresh: sin aviso de Docker: no se pudo resolver el árbol de la sesión (hooks/lib/guard-matching.sh falta o no define guard_session_dir)" >&2
  exit 0
fi
# shellcheck disable=SC2034 # la lee guard_session_dir (lib sourceada arriba)
INPUT_CWD=$(echo "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
if ! SESSION_DIR=$(guard_session_dir 2>/dev/null) || [ -z "$SESSION_DIR" ]; then
  echo "docker-refresh: sin aviso de Docker: no se pudo resolver el árbol de la sesión (el .cwd del payload no es un directorio)" >&2
  exit 0
fi
cd "$SESSION_DIR" || exit 0

# ROOT: toplevel de git de la sesión; sin repo, el dir donde se encontró el
# compose. Se calcula sin GIT_DIR/GIT_WORK_TREE del entorno (apuntarían a otro
# repo y moverían el corte de la búsqueda y la regla de hot reload).
# "docker compose" sube por los directorios padres buscando el compose: se
# replica la búsqueda desde el dir de la sesión hasta ROOT (incluido); corta
# también si el dir de búsqueda deja de tener a ROOT como prefijo. Sin repo
# solo cuenta el dir de la sesión. El compose corre en el dir donde se encontró.
SESSION_PHYS=$(pwd -P)
ROOT=$(env -u GIT_DIR -u GIT_WORK_TREE git -C "$SESSION_PHYS" rev-parse --show-toplevel 2>/dev/null)
COMPOSE_DIR=""
SEARCH_DIR="$SESSION_PHYS"
while :; do
  for NAME in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
    if [ -f "$SEARCH_DIR/$NAME" ]; then
      COMPOSE_DIR="$SEARCH_DIR"
      break 2
    fi
  done
  # Corte: sin repo, al llegar a ROOT, o si el siguiente dir saldría de ROOT.
  [ -n "$ROOT" ] && [ "$SEARCH_DIR" != "$ROOT" ] || break
  SEARCH_DIR="${SEARCH_DIR%/*}"
  [ "$SEARCH_DIR" = "$ROOT" ] || [ "${SEARCH_DIR#"$ROOT"/}" != "$SEARCH_DIR" ] || break
done
if [ -z "$COMPOSE_DIR" ]; then
  exit 0
fi
cd "$COMPOSE_DIR" || exit 0
[ -n "$ROOT" ] || ROOT="$COMPOSE_DIR"

# Compose config una sola vez, como JSON con los paths ya normalizados a
# absolutos (".", "..", "${PWD}" resueltos por compose): de ahí salen los
# servicios y los binds, sin depender de flags de la versión de compose.
COMPOSE_JSON=$(docker compose config --format json 2>/dev/null)
# Una sola invocación de jq lista "<hot 0/1> <servicio>" por servicio: hot = algún
# bind cuyo source (absoluto) es ROOT o cae dentro de él, ordenados por nombre.
# Un volumen que no es objeto o un bind sin source cuentan como no-hot y no
# cortan la salida de los demás. Los nombres de servicio de compose no llevan espacios.
# Límites aceptados: sin repo git ROOT es el dir del compose, así que un bind a
# ".." no cuenta; y un bind escrito con una ruta que pasa por un symlink no se
# compara contra la ruta física de ROOT.
SERVICE_FLAGS=$(echo "$COMPOSE_JSON" | jq -r --arg root "$ROOT" '
  .services // {} | to_entries | sort_by(.key)[] |
  "\([.value.volumes[]? | objects | select(.type == "bind" and (((.source | strings) // "") | . == $root or startswith($root + "/")))] | length | if . > 0 then 1 else 0 end) \(.key)"
' 2>/dev/null)
if [ -z "$SERVICE_FLAGS" ]; then
  exit 0
fi

# Archivos cambiados por lo recién pusheado, en el repo de la sesión (ROOT) y sin
# GIT_DIR/GIT_WORK_TREE heredados, que apuntarían a otro repo. Se prueban rangos
# candidatos en orden y se usa el primero cuyo "git diff --name-only --no-renames"
# termina con éxito (uno que falla, p. ej. por un objeto ausente en el reflog, pasa
# al siguiente en vez de dejar la lista vacía; un diff vacío pero exitoso sí vale):
#   1. refs/remotes/origin/<branch actual>@{1}..HEAD: tras el push esa ref ya es
#      HEAD y @{1} es su valor previo, o sea lo recién pusheado. Es la ref remota
#      del branch, no @{u}: sin "push -u" @{u} no existe, y si el branch se creó con
#      "checkout -b f origin/dev" @{u} es la base. HEAD detached salta esta
#      estrategia. Un push a otro remoto no mueve esa ref.
#   2. sin entrada previa (primer push del branch, o gh pr create sin push): merge-base
#      con la base MÁS CERCANA entre origin/HEAD, origin/dev, origin/main y
#      origin/master (la que deja menos commits en <mb>..HEAD), sin contar la ref
#      remota del propio branch ni un merge-base igual a HEAD (rango vacío).
#   3. último recurso: HEAD~1..HEAD (cubre el primer push de un branch que es su
#      propia base). Sin padre (commit raíz) el diff falla y la lista queda vacía.
# Al resultado se le suma HEAD~1..HEAD (si ese diff también termina bien y no fue ya el
# rango elegido): un merge de pull trae el package.json ajeno en HEAD~1..HEAD aunque el
# reflog ya lo dé por pusheado. Así no avisa menos que HEAD~1..HEAD.
# Puede sobreavisar: tras un fetch/pull, un gh pr create sin push nuevo, o con un remoto
# que no se llama origin (cae siempre a merge-base y repite el aviso en cada push).
# Límites conocidos, no cerrados aquí: «pull de cambios ajenos + commit propio + push» no
# avisa del package.json ajeno (tampoco avisaba antes de #134); el rango sale del branch
# en checkout, no de la ref pusheada (git push origin dev parado en feature/x), y un commit raíz sin padre deja la
# lista vacía. El nombre del branch sale de git, nunca del payload, y va entre comillas
# como un solo argumento; nada del payload llega a git. CHANGED_FILES nunca se imprime.
# GIT_NO_LAZY_FETCH=1 (git >= 2.45; antes se ignora) evita que un clon parcial vaya a la
# red dentro de los 15 s del hook; no verificado contra un clon parcial real.
dr_git() { env -u GIT_DIR -u GIT_WORK_TREE GIT_NO_LAZY_FETCH=1 git -C "$ROOT" "$@"; }
CHANGED_FILES=""
RANGE_OK=false
dr_try_range() { # <rango>
  CHANGED_FILES=$(dr_git -c core.quotePath=false diff --name-only --no-renames "$1" -- 2>/dev/null) && RANGE_OK=true
}
BRANCH=$(dr_git symbolic-ref --short -q HEAD 2>/dev/null)
OWN_REF=""
if [ -n "$BRANCH" ]; then
  OWN_REF="refs/remotes/origin/$BRANCH"
  dr_try_range "$OWN_REF@{1}..HEAD"
fi
if ! $RANGE_OK; then
  HEAD_SHA=$(dr_git rev-parse -q --verify HEAD 2>/dev/null)
  BEST_RANGE=""
  BEST_N=""
  for BASE_REF in origin/HEAD origin/dev origin/main origin/master; do
    BASE_NAME="$BASE_REF"
    [ "$BASE_REF" = origin/HEAD ] && BASE_NAME=$(dr_git rev-parse --abbrev-ref "$BASE_REF" 2>/dev/null)
    [ "refs/remotes/$BASE_NAME" != "$OWN_REF" ] || continue
    MB=$(dr_git merge-base HEAD "$BASE_REF" 2>/dev/null) && [ -n "$MB" ] && [ "$MB" != "$HEAD_SHA" ] || continue
    N=$(dr_git rev-list --count "$MB..HEAD" 2>/dev/null) && [ -n "$N" ] || continue
    if [ -z "$BEST_N" ] || [ "$N" -lt "$BEST_N" ]; then
      BEST_N="$N"
      BEST_RANGE="$MB..HEAD"
    fi
  done
  [ -z "$BEST_RANGE" ] || dr_try_range "$BEST_RANGE"
fi
if ! $RANGE_OK; then
  dr_try_range "HEAD~1..HEAD" || CHANGED_FILES=""
elif PREV_FILES=$(dr_git -c core.quotePath=false diff --name-only --no-renames "HEAD~1..HEAD" -- 2>/dev/null); then
  CHANGED_FILES="$CHANGED_FILES"$'\n'"$PREV_FILES"
fi

# Detect if dependency/infra files changed (needs full rebuild)
REBUILD_NEEDED=false
# Nombres que cuentan, anclados al nombre de archivo. Sin distinguir mayúsculas: nombres
# exactos y requirements de pip. Con mayúsculas exactas: Dockerfile con prefijo o sufijo
# (api.Dockerfile, Dockerfile-prod); sin distinguir mayúsculas un doc como
# dockerfile-guide.md también calzaría con el sufijo.
DR_DEP_NAMES='package\.json|pnpm-lock\.yaml|yarn\.lock|package-lock\.json|Pipfile(\.lock)?|poetry\.lock|uv\.lock|pyproject\.toml|\.dockerignore|Dockerfile'
DR_PIP_REQS='[^/]*requirements[^/]*\.txt'
DR_PIP_DIR='requirements/.+\.txt'
DR_DOCKERFILE='([^/]*\.)?Dockerfile([._-][^/]*)?'
if echo "$CHANGED_FILES" | grep -qiE -e "(^|/)($DR_DEP_NAMES|$DR_PIP_REQS)\$" -e "(^|/)$DR_PIP_DIR\$" ||
   echo "$CHANGED_FILES" | grep -qE "(^|/)$DR_DOCKERFILE\$"; then
  REBUILD_NEEDED=true
fi

OUTPUT=""
ACTIONS_NEEDED=false

while read -r HOT SERVICE; do
  HAS_HOT_RELOAD=false
  [ "$HOT" = "1" ] && HAS_HOT_RELOAD=true

  if $REBUILD_NEEDED; then
    OUTPUT="${OUTPUT}\n  - ${SERVICE}: rebuild necesario (dependencia o Dockerfile cambió) → docker compose up -d --build ${SERVICE}"
    ACTIONS_NEEDED=true
  elif ! $HAS_HOT_RELOAD; then
    OUTPUT="${OUTPUT}\n  - ${SERVICE}: sin hot reload → docker compose restart ${SERVICE}"
    ACTIONS_NEEDED=true
  else
    OUTPUT="${OUTPUT}\n  - ${SERVICE}: hot reload activo — no requiere acción"
  fi
done <<< "$SERVICE_FLAGS"

if $ACTIONS_NEEDED; then
  echo ""
  echo "ACCIÓN REQUERIDA — Actualizar servicios Docker para que el usuario pueda probar:"
  echo -e "$OUTPUT"
  echo ""
  echo "Ejecuta los comandos indicados y confirma al usuario que los servicios están listos con la URL de acceso."
else
  echo ""
  echo "DOCKER: Todos los servicios tienen hot reload — los cambios ya son visibles. Confirma al usuario."
fi

exit 0

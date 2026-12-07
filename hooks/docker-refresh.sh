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
# GIT_DIR/GIT_WORK_TREE heredados, que apuntarían a otro repo. Rango, en orden:
#   1. reflog del upstream: tras el push, @{u} ya es HEAD y @{u}@{1} es el valor
#      previo a ese push, así que @{u}@{1}..HEAD es lo recién pusheado. Si el push
#      falló o no hubo (reflog sin cambio) el rango es el del último push exitoso:
#      resultado razonable, solo puede sobreavisar. Un push a un remoto distinto
#      del upstream no mueve esa ref y cae en el rango del push anterior.
#   2. sin entrada previa (primer push del branch, o gh pr create sin push):
#      merge-base de HEAD con la base (origin/HEAD, origin/dev, origin/main,
#      origin/master: la primera que exista).
#   3. último recurso: HEAD~1..HEAD.
# Los nombres de ref salen de una lista fija; nada del payload entra a git.
dr_git() { env -u GIT_DIR -u GIT_WORK_TREE git -C "$ROOT" "$@"; }
RANGE=""
if PREV=$(dr_git rev-parse -q --verify '@{u}@{1}' 2>/dev/null) && [ -n "$PREV" ]; then
  RANGE="$PREV..HEAD"
else
  for BASE_REF in origin/HEAD origin/dev origin/main origin/master; do
    if dr_git rev-parse -q --verify "$BASE_REF" > /dev/null 2>&1 && MB=$(dr_git merge-base HEAD "$BASE_REF" 2>/dev/null) && [ -n "$MB" ]; then
      RANGE="$MB..HEAD"
      break
    fi
  done
fi
[ -n "$RANGE" ] || RANGE="HEAD~1..HEAD"
CHANGED_FILES=$(dr_git diff --name-only "$RANGE" 2>/dev/null || echo "")

# Detect if dependency/infra files changed (needs full rebuild)
REBUILD_NEEDED=false
if echo "$CHANGED_FILES" | grep -qiE '(package\.json|pnpm-lock\.yaml|yarn\.lock|package-lock\.json|requirements\.txt|Pipfile|poetry\.lock|pyproject\.toml|Dockerfile|\.dockerignore)'; then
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

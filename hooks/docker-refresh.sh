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

# Árbol de la sesión: regla de ".cwd" y motivos en guard_resolve_session_dir
# (hooks/lib/guard-matching.sh). Si no se resuelve, o la lib falta o es
# anterior a la función, el aviso no se emite y el motivo va a stderr —
# nunca se cae al árbol del proceso.
LIB_GM="${0%/*}/lib/guard-matching.sh"
# shellcheck source=lib/guard-matching.sh
[ -r "$LIB_GM" ] && . "$LIB_GM"
if ! type guard_resolve_session_dir > /dev/null 2>&1; then
  echo "docker-refresh: sin aviso de Docker: no se pudo resolver el árbol de la sesión (hooks/lib/guard-matching.sh falta o no define guard_resolve_session_dir)" >&2
  exit 0
fi
if ! guard_resolve_session_dir "$INPUT"; then
  echo "docker-refresh: sin aviso de Docker: no se pudo resolver el árbol de la sesión ($GUARD_SESSION_DIR_REASON)" >&2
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
# GIT_DIR/GIT_WORK_TREE heredados, que apuntarían a otro repo.
#
# A) Salida del push (solo si el comando es "git push" y el payload la trae en
#    .tool_response.stdout/.stderr o en .stdout/.stderr de la raíz): git lista cada ref
#    actualizada tras la línea "To <url>", con SHA abreviados y sangría:
#      "   <old>..<new>  <src> -> <dst>"             fast-forward: rango old..new
#      " + <old>...<new> <src> -> <dst> (forced update)"   forzado: rango old..new
#      " * [new branch]      <src> -> <dst>"         sin old: merge-base de la punta <src>
#                                                    con la base MÁS CERCANA (ver B.2)
#    Solo cuentan las líneas con sangría del bloque que sigue a "To <algo>": el bloque
#    termina en "From …" (un fetch/pull en la misma salida) o en cualquier línea sin sangría
#    (remote:, error:, hint:, otro "To"). Con varias refs en un push los archivos son la
#    unión. Al rango se le suma <new>~1..<new>: un merge de pull trae el package.json ajeno
#    en el primer padre aunque ya estuviera en el remoto. Cualquier otra línea (rejected,
#    up to date, deleted, tags nuevos) se ignora. Un tag movido con --force
#    (" + old...new v1 -> v1 (forced update)") sí calza con el formato y se toma como rango:
#    sobreaviso aceptado, no se distingue de un branch. El rango no depende de qué branch
#    está en checkout (git push up dev parado en feature/x) ni del nombre del remoto del
#    push; las bases de un [new branch] salen de los remotos que git tiene configurados.
#    Una línea "reconocida" es la que calza con el formato. Si alguna no se pudo usar (SHA
#    que no resuelve, src que no es un branch local —p. ej. "<sha>:refs/heads/x" imprime el
#    SHA como src—, diff que falla) o se pasó el tope de 20 líneas reconocidas (se deja de
#    procesar; cada línea cuesta varias llamadas a git y el hook tiene 15 s), el resultado
#    es la UNIÓN de lo que sí sirvió y la caída (B): un aviso perdido es peor que uno de más.
#    Las líneas que repiten una punta ya procesada no se vuelven a procesar.
# B) Caída: se corre si la salida no trae ninguna línea utilizable (salida ausente, gh pr
#    create, "Everything up-to-date", objetos que no están en el repo) o si alguna línea
#    reconocida no se pudo usar (ver A). Se prueban rangos
#    candidatos en orden y se usa el primero cuyo "git diff --name-only --no-renames"
#    termina con éxito (uno que falla, p. ej. por un objeto ausente en el reflog, pasa al
#    siguiente en vez de dejar la lista vacía; un diff vacío pero exitoso sí vale):
#    1. refs/remotes/origin/<branch actual>@{1}..HEAD: tras el push esa ref ya es HEAD y
#       @{1} es su valor previo, o sea lo recién pusheado. Es la ref remota del branch, no
#       @{u}: sin "push -u" @{u} no existe, y si el branch se creó con "checkout -b f
#       origin/dev" @{u} es la base. HEAD detached salta esta estrategia. Un push a otro
#       remoto no mueve esa ref.
#    2. sin entrada previa (primer push del branch, o gh pr create sin push): merge-base
#       con la base MÁS CERCANA entre <remoto>/HEAD, /dev, /main y /master de cada remoto
#       configurado (hasta 40 refs, nombres sacados de git; la que deja menos commits en
#       <mb>..<punta>), sin contar la ref remota origin/<branch> del propio branch ni un
#       merge-base igual a la punta (rango vacío).
#    3. último recurso: HEAD~1..HEAD (cubre el primer push de un branch que es su propia
#       base). Sin padre (commit raíz) el diff falla y la lista queda vacía.
#    Al resultado se le suma HEAD~1..HEAD (si ese diff también termina bien y no fue ya el
#    rango elegido), por el mismo caso del pull con merge.
# Puede sobreavisar: tras un fetch/pull, o un gh pr create sin push nuevo (la caída no sabe
# qué se subió).
# Límites conocidos, no cerrados: «pull de cambios ajenos + commit propio + push» no avisa
# del package.json ajeno (el rango sale de lo que el remoto tenía antes, no de lo que el
# branch local trajo del pull); y un commit raíz sin padre deja la lista vacía.
# La salida del push es texto que en parte controla el servidor remoto: solo se usan líneas
# con el formato exacto de arriba (sin el prefijo "remote: "); los SHA deben ser hex (7 a 40),
# resolver a un commit del repo y el SHA completo debe empezar por la abreviatura (un nombre
# de ref local igual a ella no se cuela); el nombre de <src> debe pasar "git check-ref-format"
# y va como refs/heads/<src> en un único argumento entre comillas, nunca como opción. El nombre
# del branch y de los remotos de la caída sale de git, no del payload. Nada se evalúa y
# CHANGED_FILES nunca se imprime.
# GIT_NO_LAZY_FETCH=1 (git >= 2.45; antes se ignora) evita que un clon parcial vaya a la
# red dentro de los 15 s del hook; no verificado contra un clon parcial real.
dr_git() { env -u GIT_DIR -u GIT_WORK_TREE GIT_NO_LAZY_FETCH=1 git -C "$ROOT" "$@"; }
CHANGED_FILES=""
RANGE_OK=false
dr_try_range() { # <rango>
  CHANGED_FILES=$(dr_git -c core.quotePath=false diff --name-only --no-renames "$1" -- 2>/dev/null) && RANGE_OK=true
}
dr_add_range() { # <rango>: suma sus archivos a CHANGED_FILES; falla si el diff falla
  local out
  out=$(dr_git -c core.quotePath=false diff --name-only --no-renames "$1" -- 2>/dev/null) || return 1
  CHANGED_FILES="$CHANGED_FILES"$'\n'"$out"
}
dr_commit_of() { # <sha hex ya validado | ref completa>: SHA completo del commit, o vacío
  dr_git rev-parse -q --verify "$1^{commit}" 2>/dev/null
}
dr_sha_of() { # <abreviatura hex ya validada>: SHA completo, solo si empieza por ella
  local full
  full=$(dr_commit_of "$1")
  case "$full" in "$1"*) echo "$full" ;; esac
}
# Merge-base de <punta> con la base más cercana (ver B.2) → BEST_RANGE ("" si no hay).
# <ref remota propia a excluir>: p. ej. refs/remotes/origin/feature/x, o "" si no aplica.
dr_base_range() { # <punta: HEAD o SHA> <ref propia>
  local tip_sha base_ref base_name mb n best_n="" bases
  BEST_RANGE=""
  tip_sha=$(dr_git rev-parse -q --verify "$1" 2>/dev/null)
  bases=$(dr_git for-each-ref --format='%(refname)' 'refs/remotes/*/HEAD' 'refs/remotes/*/dev' 'refs/remotes/*/main' 'refs/remotes/*/master' 2>/dev/null | head -n 40)
  while IFS= read -r base_ref; do
    [ -n "$base_ref" ] || continue
    base_name="${base_ref#refs/remotes/}"
    case "$base_ref" in */HEAD) base_name=$(dr_git rev-parse --abbrev-ref "$base_ref" 2>/dev/null) ;; esac
    [ "refs/remotes/$base_name" != "$2" ] || continue
    mb=$(dr_git merge-base "$1" "$base_ref" 2>/dev/null) && [ -n "$mb" ] && [ "$mb" != "$tip_sha" ] || continue
    n=$(dr_git rev-list --count "$mb..$1" 2>/dev/null) && [ -n "$n" ] || continue
    if [ -z "$best_n" ] || [ "$n" -lt "$best_n" ]; then
      best_n="$n"
      BEST_RANGE="$mb..$1"
    fi
  done <<< "$bases"
}

# A) Rango desde la salida del push. PUSH_USED = alguna línea dio un diff válido;
# PUSH_UNUSED = alguna línea reconocida no se pudo usar o se pasó el tope.
PUSH_USED=false
PUSH_UNUSED=false
PUSH_OUT=""
if echo "$COMMAND" | grep -qE '^\s*git\s+push'; then
  PUSH_OUT=$(echo "$INPUT" | jq -r '[.tool_response.stdout?, .tool_response.stderr?, .stdout?, .stderr?] | map(strings) | join("\n")' 2>/dev/null)
fi
DR_HEX='([0-9a-f]{7,40})'
DR_REFS='[[:space:]]+[^[:space:]]+[[:space:]]+->[[:space:]]+[^[:space:]]+'
DR_RE_FF="^   $DR_HEX\.\.$DR_HEX$DR_REFS\$"
DR_RE_FORCED="^ [+] $DR_HEX\.\.\.$DR_HEX$DR_REFS \(forced update\)\$"
DR_RE_NEW='^ [*] \[new branch\][[:space:]]+([^[:space:]]+)[[:space:]]+->[[:space:]]+[^[:space:]]+$'
DR_RE_TO='^To[[:space:]]'
DR_MAX_LINES=20
IN_PUSH_BLOCK=false
SEEN_LINES=0
SEEN_TIPS=" "
while IFS= read -r LINE; do
  LINE="${LINE%$'\r'}"
  if [[ $LINE =~ $DR_RE_TO ]]; then
    IN_PUSH_BLOCK=true
    continue
  fi
  case "$LINE" in " "*) ;; *) IN_PUSH_BLOCK=false; continue ;; esac
  $IN_PUSH_BLOCK || continue
  if [[ $LINE =~ $DR_RE_FF ]] || [[ $LINE =~ $DR_RE_FORCED ]]; then
    RECOGNIZED=ref
    OLD_ABBR="${BASH_REMATCH[1]}"
    NEW_ABBR="${BASH_REMATCH[2]}"
  elif [[ $LINE =~ $DR_RE_NEW ]]; then
    RECOGNIZED=new
    SRC="${BASH_REMATCH[1]}"
  else
    continue
  fi
  SEEN_LINES=$((SEEN_LINES + 1))
  if [ "$SEEN_LINES" -gt "$DR_MAX_LINES" ]; then
    PUSH_UNUSED=true
    break
  fi
  if [ "$RECOGNIZED" = ref ]; then
    OLD_SHA=$(dr_sha_of "$OLD_ABBR")
    NEW_SHA=$(dr_sha_of "$NEW_ABBR")
    if [ -z "$OLD_SHA" ] || [ -z "$NEW_SHA" ]; then PUSH_UNUSED=true; continue; fi
    case "$SEEN_TIPS" in *" $OLD_SHA..$NEW_SHA "*) continue ;; esac
    SEEN_TIPS="$SEEN_TIPS$OLD_SHA..$NEW_SHA "
    if ! dr_add_range "$OLD_SHA..$NEW_SHA"; then PUSH_UNUSED=true; continue; fi
    PUSH_USED=true
    dr_add_range "$NEW_SHA~1..$NEW_SHA"
  else
    if [ "$SRC" = HEAD ]; then
      TIP_SHA=$(dr_commit_of HEAD)
    elif dr_git check-ref-format "refs/heads/$SRC" 2>/dev/null; then
      TIP_SHA=$(dr_commit_of "refs/heads/$SRC")
    else
      TIP_SHA=""
    fi
    if [ -z "$TIP_SHA" ]; then PUSH_UNUSED=true; continue; fi
    case "$SEEN_TIPS" in *" $TIP_SHA "*) continue ;; esac
    SEEN_TIPS="$SEEN_TIPS$TIP_SHA "
    dr_base_range "$TIP_SHA" ""
    if [ -n "$BEST_RANGE" ] && dr_add_range "$BEST_RANGE"; then
      PUSH_USED=true
      dr_add_range "$TIP_SHA~1..$TIP_SHA"
    elif dr_add_range "$TIP_SHA~1..$TIP_SHA"; then
      PUSH_USED=true
    else
      PUSH_UNUSED=true
    fi
  fi
done <<< "$PUSH_OUT"

# B) Caída; si algo de la salida sirvió, su resultado se suma al de la caída.
if ! $PUSH_USED || $PUSH_UNUSED; then
  PUSH_FILES=""
  $PUSH_USED && PUSH_FILES="$CHANGED_FILES"
  CHANGED_FILES=""
  BRANCH=$(dr_git symbolic-ref --short -q HEAD 2>/dev/null)
  OWN_REF=""
  if [ -n "$BRANCH" ]; then
    OWN_REF="refs/remotes/origin/$BRANCH"
    dr_try_range "$OWN_REF@{1}..HEAD"
  fi
  if ! $RANGE_OK; then
    dr_base_range HEAD "$OWN_REF"
    [ -z "$BEST_RANGE" ] || dr_try_range "$BEST_RANGE"
  fi
  if ! $RANGE_OK; then
    dr_try_range "HEAD~1..HEAD" || CHANGED_FILES=""
  elif PREV_FILES=$(dr_git -c core.quotePath=false diff --name-only --no-renames "HEAD~1..HEAD" -- 2>/dev/null); then
    CHANGED_FILES="$CHANGED_FILES"$'\n'"$PREV_FILES"
  fi
  CHANGED_FILES="$PUSH_FILES"$'\n'"$CHANGED_FILES"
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

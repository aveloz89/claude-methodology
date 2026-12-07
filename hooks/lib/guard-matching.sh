#!/bin/bash
# Helper compartido por los guards que interceptan comandos Bash
# (pre-merge-check.sh, block-admin-merge.sh, pre-push-guard.sh). Antes de
# matchear el comando vigilado de cada guard, se sanean
# los spans quoted ('...'/"...") y los cuerpos de heredoc: son contenido
# literal (ej. un mensaje de commit) que puede mencionar la frase vigilada
# sin ser una invocación real. El match además se ancla a posición de
# comando (inicio de string/línea, o justo después de &&, ||, ;, |, $(,
# backtick, "(", "{", &) — no al string completo — para no perder
# invocaciones reales dentro de comandos compuestos en una sola línea.
#
# Uso: sourcear este archivo y usar guard_sanitize junto con la constante
# GUARD_ANCHOR (fragmento de regex ERE) al armar el patrón del comando
# vigilado:
#
#   SANITIZED=$(guard_sanitize "$COMMAND")
#   if echo "$SANITIZED" | grep -qE "${GUARD_ANCHOR}gh\s+pr\s+merge\b"; then ...
#
# Limitación aceptada: es saneo heurístico de texto (un escáner con contexto
# léxico, no un parser de shell completo) — un wrapper como bash -c "..." no se detecta porque el comando real
# queda dentro de una string que este helper sanitiza. Aceptable: los guards
# protegen errores honestos del orchestrator, no evasión adversarial.
#
# Fuera de alcance de los guards (documentado, no parcheado — #77, D-05).
# El límite: los guards leen el texto del comando y frenan errores honestos
# (push directo a main, force push, reset destructivo, push sin tests, merge
# sin verificación). No frenan la evasión deliberada (scripts, otros lenguajes,
# alias de git, formas de shell que no estén en la lista de abajo): para eso
# está la branch protection de GitHub en main, que /new-project configura. Una
# forma nueva que aparezca se agrega a la lista de abajo, salvo que sea un
# error honesto plausible. No son un parser de shell ni un control de evasión.
# Verificado contra los hooks reales, estas formas pasan sin bloquear y quedan
# así por decisión:
#   - comillas partidas o escapadas que rompen el emparejamiento del
#     saneo: echo \'; gh pr merge 5; echo \', $'it\'s' && gh pr merge 5;
#   - heredoc: el saneo lee el contexto léxico (comillas, "#", "[[ ]]", "(( ))",
#     "$(( ))", "${ }", backticks), no solo líneas (#150). Comentarios "#",
#     "<<" en posición de operador, aritmética y varios heredocs por línea se
#     tratan como el shell. Lo que NO cubre, verificado ejecutando, queda
#     visible (falso positivo, dirección segura), salvo lo indicado:
#     un delimitador con "$" o backtick sin comillas simples, o con "$", "\" o
#     backtick dentro de comillas dobles (<<$X, <<"E$F") no se reconoce como
#     heredoc: su cuerpo queda visible; un heredoc con "\"+newline en una línea
#     del cuerpo justo antes del terminador (bash une las líneas y sigue
#     leyendo; el saneo cierra en el primer terminador y deja visible lo que
#     sigue); un heredoc dentro de backticks, tras un "[[" o un "((" sin cerrar,
#     o abierto en un contexto más interno que el salto de línea que sigue; un
#     ")" de patrón de "case" dentro de "$( )" que cierra el contexto antes de
#     tiempo. Un "#" tras ")" ("(cmd)#x") o pegado a ">"/"<" no cuenta como
#     comentario (el texto queda visible). El segundo pase (comillas) sigue
#     siendo plano: no entiende comillas anidadas en "$( )" dentro de "..."
#     (ver la primera viñeta);
#   - la flag o el subcomando en una variable (F=--force; git push $F),
#     eval, bash -c '...'/sh -c, alias y funciones de git/gh definidas en
#     el mismo comando o en uno anterior (w() { gh "$@"; }; w pr merge 5
#     pasa);
#   - la palabra del binario alterada o disfrazada: "gh" y /usr/bin/git …
#     (el anclado exige "git" como palabra de comando). Los wrappers time,
#     nohup, exec, command, env, timeout, xargs, coproc, sudo, doas, nice,
#     ionice, stdbuf, caffeinate, chrt, taskset y arch SÍ los cubre el script de
#     los guards de git (GUARD_ENV_PREFIX, #118); watch y otros siguen fuera,
#     igual que sudo/doas con opciones de valor distintas a -u (sudo -g grupo);
#   - scripts e intérpretes que arman el comando por dentro (python -c, node
#     -e, un .sh que hace el push), alias de git (git p) y cualquier otra forma
#     de shell que no esté en esta lista;
#   - block-force-push.sh: la flag entera entre comillas (`git push origin
#     "--force"`, `git push '-f'`) y un ";" escapado antes de la flag de force.
#     Una redirección honesta (2>&1, >&2, &>log) SÍ se tolera desde #118: el
#     "&" de la redirección no corta el segmento (GUARD_SEGMENT_END), el "&"
#     de background sí;
#   - pre-push-guard.sh: el refspec entero entre comillas (`git push origin
#     "HEAD:main"`: el saneo lo reemplaza por el placeholder Q antes del match
#     del destino); también la palabra entera entre comillas (git "push"
#     origin main) y pegadas con contenido no simple (espacios, $, *). Las
#     comillas pegadas con contenido simple (HEAD:main'', HEAD:"main",
#     --for"ce") se unen como el shell y SÍ bloquean desde #120, igual que la
#     barra invertida dentro del token (HEAD:ma\in). La forma $'…'/$"…" sí se
#     une aunque sea la palabra entera (git $'commit', reset $'--hard'); la
#     palabra entera con comillas normales (git 'commit') sigue fuera. Una
#     redirección pegada al refspec (`HEAD:main>log`, `HEAD:main</dev/null`)
#     bloquea: "<" y ">" sin comillas cierran el token (GUARD_TOKEN_END).
#   - block-force-push.sh: la excepción de --force-with-lease no aplica si el
#     trozo del push lleva comillas, barra invertida o $'/$" (fail-closed):
#     git push --force-with-lease origin 'feature/x' bloquea aunque sea honesto.
#     El código revisa el trozo CRUDO para esos caracteres y el trozo limpio de
#     comillas, barras y $ para reconocer el push; un $VAR o $(...) sin comillas
#     no la desactiva. Falsos positivos asumidos: un "&" suelto con comilla en un
#     comando posterior en background (… feature/x & echo "done"), git --help
#     push --force (el comodín de opciones largas acepta --help/--version) y git
#     push --force-if-includes --force-with-lease …;
#   - pre-push-guard.sh: un refspec glob entre comillas (`git push origin
#     '*:*'`, `'refs/heads/*'`; el saneo deja el placeholder Q y el glob no se ve). El glob sin comillas SÍ bloquea cuando
#     su destino cuelga de refs/heads/, no lleva prefijo refs/ o su prefijo
#     literal es prefijo de refs/heads/ (`refs/*`, `refs/h*`; #119, ver
#     GUARD_PUSH_GLOB_RE); `refs/tags/*:refs/tags/*` pasa.
#   - pre-push-guard.sh y block-force-push.sh: push.default=matching o
#     remote.<x>.mirror/push fijados en el config del repo o global (solo se
#     ven los "-c" y "--config-env" literales y sin comillas del comando),
#     remote.pushDefault y un "-c" escrito en una variable;
#   - pre-push-guard.sh y block-force-push.sh: la config peligrosa dentro de un
#     "-c" con el valor entre comillas (`git -c 'push.default=matching' push
#     origin`): el saneo deja el placeholder "Q" y el contenido no se ve.
#     `git -c 'user.name=x' push origin main` SÍ bloquea desde #120 (antes el
#     saneo vaciaba el span y "-c\s+\S+" se tragaba "push");
#   - pre-push-guard.sh y block-force-push.sh: una sustitución que PRODUCE el
#     ref o la flag (git push origin $(git branch --show-current)) no se
#     evalúa; el guard solo ve tokens literales del comando;
#   - (resuelto) los 4 guards de git ya no llevan "if": "Bash(git *)" en
#     hooks.json: corren en cada Bash. Verificado de punta a punta con
#     claude -p en un sandbox con remoto bare: "time git push origin HEAD:main"
#     y "if true; then git push origin HEAD:main; fi" bloquean (BLOCKED de
#     pre-push-guard) y el remoto no se mueve; con el "if" anterior, "time git
#     push origin HEAD:main" movió main.
# Si una de estas formas bloquea o se cuela, no es un bug a arreglar acá:
# la salida es escribir el comando en su forma directa.

# Fragmento de regex ERE que ancla el match a posición de comando: inicio
# de string/línea, o justo después de un separador de comandos (&&, ||, ;,
# |, $(, backtick, "(", "{", &, ")" de un patrón de case).
# Tras el separador acepta, cero o más veces, las palabras clave de shell que
# abren otra posición de comando (then, do, else, elif, if, while, until y "!"),
# cada una como palabra completa seguida de espacio (#118): "if true; then git
# push origin HEAD:main; fi", "for b in x; do …", "! git push …". Van pegadas
# al separador, no sueltas: "echo then git push origin main" NO es un push
# ("then" ahí es un argumento de echo) y sigue sin anclar.
# El ")" suelto del ancla (para el patrón de un "case") ancla tras CUALQUIER
# ")": "echo $(date) git reset --hard" bloquea aunque ahí "git reset --hard" son
# argumentos de echo. Es un falso positivo asumido, en dirección segura (#118,
# ronda 1 de review); fijado con un control en test-hooks.sh.
# shellcheck disable=SC2034 # se usa en los guards que sourcean este archivo
GUARD_ANCHOR='(^|&&|\|\||;|\||\$\(|`|\(|\{|&|\))\s*((then|do|else|elif|if|while|until|!)\s+)*'

# Fragmento de regex ERE que consume, cero o más veces y EN CUALQUIER ORDEN,
# las opciones de git que pueden aparecer entre "git" y el subcomando
# vigilado (push, reset --hard, commit): opciones de árbol ("-C <ruta>",
# "--git-dir"/"--work-tree" con o sin "="), "-c <clave=valor>",
# "--config-env=<clave>=<VAR>" (con o sin "="), "--namespace"/"--attr-source" con
# valor separado, CUALQUIER otra opción larga sin valor o con "=" ("--no-pager",
# "--no-optional-locks", "--literal-pathspecs", "--paginate", "--no-advice",
# "--exec-path=<ruta>", ...) y "-p"/"-P". Una sola alternancia repetida en vez de fragmentos concatenados en
# un orden fijo: "git -C /x -c a=b push --force" (árbol después de "-c") no
# matchearía un fragmento que solo tolerase un orden. git acepta estas
# opciones en cualquier orden antes del subcomando; el regex también.
# shellcheck disable=SC2034 # se usa en block-force-push.sh, block-hard-reset.sh y pre-push-guard.sh
GUARD_GIT_OPTS='(((-C|--git-dir|--work-tree|--namespace|--config-env|--attr-source)(=\S*|\s+\S*)?|-c\s+\S+|--[a-z][a-z-]*(=\S*)?|-p|-P)\s+)*'

# Prefijo antes de "git": cero o más asignaciones de entorno ("VAR=valor git
# push ...") y cero o más WRAPPERS que ejecutan el comando que les sigue, cada
# uno con sus asignaciones opcionales detrás (#118, ronda 1 de review). Sin él,
# "X=matching git --config-env=push.default=X push origin" ni siquiera se
# reconocía como un push (el hook salía 0 sin evaluarlo), y "time git push
# origin HEAD:main" tampoco. Wrappers cubiertos, con sus opciones simples:
#   - time, nohup, command, coproc  (+ opciones: "time -p", "command -p");
#   - exec  (+ opciones y "-a NOMBRE": "exec -a x git ...");
#   - env  (+ opciones, "-u NOMBRE", "-C DIR" y asignaciones: "env -i FOO=1 git ...");
#   - timeout [opciones] <duración>  ("timeout 60", "timeout -s KILL 60",
#     "timeout --preserve-status 5s", "timeout 1m30s": duraciones con sufijo y
#     compuestas);
#   - xargs  (+ opciones; con valor separado -I, -L, -n, -P, -s, -d, -E, -J:
#     "xargs -n 1", "xargs -I WORD", "xargs -I {}"; y tras CUALQUIER otra opción,
#     corta o larga, un valor separado opcional que sea "{}", un número o una
#     palabra sin "-" inicial que no sea "git": "xargs -a f", "xargs --max-args
#     1", "xargs -R 2"): "echo a | xargs git push ...";
#   - sudo, doas  (+ "-u USUARIO" y opciones sin valor: "sudo -E", "sudo -n");
#   - nice  (+ "-n N"), ionice  (+ "-c N", "-n N"), stdbuf  (+ "-oN", "-o N"),
#     caffeinate  (+ "-i", "-t N"), chrt  (+ opciones y la prioridad), taskset
#     (+ opciones y la máscara), arch  (+ "-arm64", "-x86_64").
# Se encadenan ("time nohup env FOO=1 git ..."). Fuera de alcance: watch y demás
# wrappers; sudo/doas con opciones de valor distintas a "-u" ("sudo -g grupo",
# "sudo -h host"), y las opciones con valor de los wrappers de arriba que no
# estén en esa lista. Solo ancla tras el separador de
# comando: "echo time git push origin main" NO es un push.
# Los guards de git no llevan "if" en hooks.json (corren en cada Bash), así que
# el wrapper al frente sí llega al script; verificado con claude -p, ver
# "Fuera de alcance" del README.
# shellcheck disable=SC2034 # se usa en pre-push-guard.sh, block-force-push.sh y block-hard-reset.sh
GUARD_ENV_PREFIX='([A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(((time|nohup|command|coproc)(\s+-\S+)*\s+|exec(\s+(-a\s+\S+|-\S+))*\s+|env(\s+(-[uC]\s+\S+|-\S*|[A-Za-z_][A-Za-z0-9_]*=\S*))*\s+|timeout(\s+-\S+(\s+[A-Za-z0-9]+)?)*\s+[0-9.]+[smhd]?([0-9.]+[smhd])*\s+|xargs(\s+(-[ILnPsdEJ]\s+\S+|-\S+(\s+(\{\}|[0-9]+|[^-g[:space:]]\S*|g([^i[:space:]]\S*)?|gi([^t[:space:]]\S*)?|git\S+))?))*\s+|(sudo|doas)(\s+(-u\s+\S+|-\S+))*\s+|nice(\s+(-n\s+\S+|-\S+))*\s+|ionice(\s+(-[cnp]\s+\S+|-\S+))*\s+|stdbuf(\s+(-[ioe]\s+\S+|-\S+))*\s+|caffeinate(\s+(-[tw]\s+\S+|-\S+))*\s+|chrt(\s+-\S+)*\s+[0-9]+\s+|taskset(\s+-\S+)*\s+[0-9A-Fa-fx,-]+\s+|arch(\s+-\S+)*\s+)([A-Za-z_][A-Za-z0-9_]*=\S*\s+)*)*'

# Inventario de delimitadores (lo verificado, no un absoluto). Tres listas
# distintas, cada una con su propio papel:
#   - el ANCLA (GUARD_ANCHOR) ABRE un comando tras: inicio de string/línea,
#     "&&", "||", ";", "|", "$(", backtick, "(", "{" y "&";
#   - el SEGMENTO "git push ..." (GUARD_SEGMENT_END) CIERRA solo en "&", "|"
#     y ";", salvo que el "&" o el "|" sean parte de una redirección ("2>&1",
#     ">&2", "<&0", "&>log", ">|log": el "&" de background sí cierra, #118). NO cierra en ")" ni en backtick: una sustitución DENTRO del push
#     ("git push origin $(true) HEAD:main", "git push origin `true` main")
#     esconde lo que sigue si el segmento se corta ahí (regresión de la
#     ronda 2 de #117, verificada contra dev). Coste asumido del trade-off:
#     un push dentro de "$(...)" absorbe lo que sigue al cierre en el mismo
#     comando simple ("echo $(git push origin feature/x) -f" bloquea, exit 2);
#   - el TOKEN (GUARD_TOKEN_END) se cierra en espacio, ")", backtick, "<", ">"
#     o fin de string ("<" y ">" sin comillas son siempre redirección). Así
#     "(git push origin HEAD:main)" y "`git push origin HEAD:main`" cierran
#     el borde del token "main" sin cortar el segmento.
# Van entre comillas simples: el backtick es literal en la asignación y al
# expandirlas dentro de comillas dobles no se vuelve a evaluar.
# shellcheck disable=SC2016,SC2034 # backtick literal; se usan en pre-push-guard.sh y block-force-push.sh
GUARD_SEGMENT_END='([^&|;]|>&[0-9-]?|<&[0-9-]?|>\||&>)*'
# shellcheck disable=SC2016,SC2034
GUARD_TOKEN_END='([[:space:]]|[)`<>]|$)'

# Fragmento de regex ERE que reconoce las opciones de "git push" que empujan
# todas las ramas locales (incluida main) sin nombrarla: --all, --mirror y
# --branches (alias de --all), más CUALQUIER prefijo único de ellas, porque
# git acepta prefijos de opciones largas. Verificado contra un remoto bare
# (git 2.54): se aceptan --al, --all, --b..--branches y --m..--mirror; "--a"
# es ambiguo (all/atomic, exit 129) y "--all="/"--mirror=" se rechazan
# (129, "takes no value"), por eso el regex exige token completo (espacio,
# ")", backtick o fin) después.
# shellcheck disable=SC2034 # se usa en pre-push-guard.sh y block-force-push.sh
GUARD_PUSH_ALL_RE="(^|[[:space:]])--(al|all|b|br|bra|bran|branc|branch|branche|branches|m|mi|mir|mirr|mirro|mirror)${GUARD_TOKEN_END}"

# Fragmento de regex ERE que reconoce la configuración por línea de comando
# que vuelve un "git push" sin refspec equivalente a "--all"/"--mirror"
# (empuja main sin nombrarla). Cubre, con "-c <clave>=<valor>":
#   - push.default=matching, y también =upstream y =tracking (alias): empujan
#     al upstream de la rama actual, que puede ser main;
#   - remote.<x>.mirror verdadero: la clave SIN "=" (git la toma como true),
#     o =true/yes/on o un entero distinto de 0 (=2, =01); "=false/no/off/0" y
#     el valor vacío NO cuentan;
#   - remote.<x>.push=<algo>;
# y con "--config-env=<clave>=<VAR>" (o "--config-env <clave>=<VAR>") las mismas
# claves, sin mirar el valor: viene de una variable, así que se bloquea
# conservadoramente. Verificado en un sandbox (git 2.54, desde feature/x): con
# cada una, "git push origin" actualiza main del remoto. git no distingue
# mayúsculas en la clave (sección ni nombre): quien aplique este regex debe
# usar "grep -iE" (pre-push-guard.sh y block-force-push.sh lo hacen); con -i
# "push.default=MATCHING" también bloquea aunque git lo rechace (128):
# dirección segura. Se aplica al segmento "git ... push ..." ya extraído.
# Cubre solo la config literal del comando, no el config del repo ni el global
# (ver "Fuera de alcance" del README).
# shellcheck disable=SC2034 # se usa en pre-push-guard.sh y block-force-push.sh
GUARD_PUSH_CONFIG_RE="(^|[[:space:]])(-c[[:space:]]+(push\.default=(matching|upstream|tracking)|remote\.[^=[:space:]]+\.(mirror(=(true|yes|on|-?[0-9]*[1-9][0-9]*))?|push=[^[:space:]]*))${GUARD_TOKEN_END}|--config-env(=|[[:space:]]+)(push\.default|remote\.[^=[:space:]]+\.(mirror|push))=)"

# Refspec "git push origin :" (token exactamente ":", con "+" opcional):
# verificado en git 2.54, el ":" suelto empuja las ramas que coinciden en el
# remoto, incluida main, SIN configurar nada (no hace falta push.default=
# matching). ":rama" (borrar una rama remota) NO matchea: el ":" va seguido
# de un nombre.
# La usan pre-push-guard.sh y la excepción de --force-with-lease de
# block-force-push.sh (que nunca cubre pushes de todo).
# shellcheck disable=SC2034 # se usa en pre-push-guard.sh y block-force-push.sh
GUARD_PUSH_EMPTY_REFSPEC_RE="(^|[[:space:]])\+?:${GUARD_TOKEN_END}"

# Refspec glob (#119): un token cuyo DESTINO contiene "*" expande a todas las
# ramas que casan, main incluida, sin nombrarla. Verificado contra un remoto
# bare (git 2.54): 'refs/heads/*:refs/heads/*', '*:*' y el glob de un solo
# lado 'refs/heads/*' (el destino es el propio token) empujan main. El regex
# extrae el token con "*" en el destino (con "+" y origen opcionales);
# guard_push_has_glob_dst decide si ese destino cuenta: BLOQUEA el que cuelga
# de "refs/heads/" o no lleva prefijo "refs/" (git lo completa a refs/heads/);
# deja pasar el que cuelga de otro "refs/..." (refs/tags/*:refs/tags/*,
# refs/remotes/x/*). El "*" de un refspec cubre también "/", así que "refs/*",
# "refs/h*" y "refs/heads*" (cuyo prefijo literal es prefijo de "refs/heads/")
# también mueven main y bloquean (ronda 1 de review).
# Falso positivo asumido (dirección segura): refs/heads/feature/*:refs/heads/
# feature/* tampoco toca main, pero no se distingue de refs/heads/*. Fuera de
# alcance: el refspec entre comillas ('*:*', 'refs/heads/*'): el saneo lo
# reemplaza por el placeholder Q, que ya no se distingue de cualquier otro
# valor entre comillas; tratar un Q en posición de refspec como sospechoso
# daría falsos positivos (-m "msg", valores de -c) y se deja fuera de alcance.
# shellcheck disable=SC2034 # se usa en pre-push-guard.sh y block-force-push.sh
GUARD_PUSH_GLOB_RE="(^|[[:space:]])\+?([^[:space:]:]*:)?[^[:space:]:]*\*[^[:space:]:]*${GUARD_TOKEN_END}"

# guard_push_has_glob_dst <segmentos>: 0 si algún token del texto es un refspec
# glob peligroso (ver GUARD_PUSH_GLOB_RE), 1 si no. Los tokens que empiezan por
# "-" son opciones, no refspecs.
# Tokens adyacentes: GUARD_PUSH_GLOB_RE abre con un espacio y cierra con
# GUARD_TOKEN_END, que consume el espacio separador, y grep -o no solapa
# matches: de "refs/tags/*:refs/tags/* refs/heads/*:refs/heads/*" solo salía el
# primero (el del medio de tres tampoco). Por eso cada espacio en blanco se
# DUPLICA antes del grep (sed): el primer token consume uno y el siguiente
# todavía tiene el suyo para abrir.
guard_push_has_glob_dst() {
  local tok dst prefix
  while IFS= read -r tok; do
    tok="${tok#"${tok%%[![:space:]]*}"}"
    case "$tok" in -*) continue ;; esac
    dst="${tok##*:}"
    dst="${dst#+}"
    prefix="${dst%%\**}"
    # Prefijo literal del destino antes del primer "*" (el "*" cubre también
    # "/"): bloquea si es prefijo de "refs/heads/" (incluye "", "refs/",
    # "refs/h", "refs/heads"), si cuelga de "refs/heads/" o si no lleva "refs/".
    [[ "refs/heads/" == "$prefix"* ]] && return 0
    case "$prefix" in
      refs/heads/*) return 0 ;;
      refs/*) ;;
      *) return 0 ;;
    esac
  done < <(printf '%s\n' "$1" | sed -E 's/[[:space:]]/&&/g' | grep -oE "$GUARD_PUSH_GLOB_RE")
  return 1
}

# Fragmento de regex ERE que reconoce "gh ... pr ... merge" tolerando hasta
# 2 tokens entre "gh"/"pr" y entre "pr"/"merge" (formas como "gh -R x pr
# merge N", que gh acepta de verdad). Antes vivía inline en
# pre-merge-check.sh como GH_PR_MERGE_RE; solo decide si el comando
# MENCIONA una invocación de merge, nunca extrae nada de él (ver el punto
# 6 del header de pre-merge-check.sh).
# shellcheck disable=SC2034 # se usa en los guards que sourcean este archivo
GUARD_GH_PR_MERGE_RE='gh\s+(\S+\s+){0,2}pr\s+(\S+\s+){0,2}merge'

# guard_sanitize: recibe el comando crudo como $1 y devuelve por stdout el
# texto saneado (spans quoted reemplazados por $2, un espacio si se omite, y
# sin cuerpos de heredoc). Exit status: 0
# si saneó de verdad, 1 si degradó al fallback (perl ausente o perl falló
# en tiempo de ejecución) — los guards que solo BLOQUEAN sobre el
# resultado (block-admin-merge.sh y los guards de git) pueden ignorar el
# status, porque para ellos texto sin sanear es la dirección segura (más
# falsos positivos, nunca menos). pre-merge-check.sh sí lo chequea: ese
# guard EXTRAE datos del texto (el número de PR) en vez de solo bloquear,
# y sobre texto sin sanear esa extracción puede agarrar un señuelo quoted
# — ahí "más bloqueo" no es la dirección segura, es "verificar el PR
# equivocado". Ver hooks/pre-merge-check.sh.
#
# Si perl no está disponible, se devuelve el comando sin sanear (fallback
# al comportamiento que block-admin-merge.sh y los guards de git tenían
# antes de este helper, que nunca dependió de perl). Es la dirección
# segura para un guard que solo bloquea: sin perl hay más falsos positivos
# posibles (texto quoted que menciona la frase vigilada), pero nunca un
# falso negativo silencioso por dependencia ausente. Se anuncia por stderr
# para que el modo degradado sea visible en vez de un fallback silencioso.
# _guard_sanitize_perl: imprime el programa perl de guard_sanitize. Vive en un
# heredoc con delimitador entre comillas para no pelear con el quoting de bash
# (el programa usa comillas simples y dobles por todos lados).
_guard_sanitize_perl() {
  cat <<'PERL'
BEGIN { alarm 5 }
# Pasada 1: escaneo con contexto léxico (ver el comentario de guard_sanitize).
my $s = $_;
my $n = length $s;
my (@out, @pend, %nofound);
my @st = (['N', 0]);
my ($pos, $prev, $bt, $db) = (0, "\n", 0, 0);
while ($pos < $n) {
  my $t = $st[-1][0];
  pos($s) = $pos;
  if ($t eq 'S') {
    $s =~ /\G[^\x27]*+\x27?/gc;
    my $m = substr($s, $pos, pos($s) - $pos);
    push @out, $m; $pos = pos($s); $prev = 'x';
    pop @st if substr($m, -1) eq "\x27";
    next;
  }
  if ($t eq 'C') {
    $s =~ /\G((?:[^\x27\\]++|\\.)*+)(\x27?)/gcs;
    push @out, $1 . $2; $pos = pos($s); $prev = 'x';
    pop @st if $2 ne '';
    next;
  }
  if ($t eq 'D') {
    if ($s =~ /\G([^"\\\$]++)/gc) { push @out, $1; $pos = pos($s); $prev = 'x'; next; }
    my $ch = substr($s, $pos, 1);
    if ($ch eq '"') { push @out, $ch; $pos++; pop @st; }
    elsif ($ch eq "\\") {
      my $nx = substr($s, $pos + 1, 1);
      push @out, $ch . $nx if $nx ne "\n";
      $pos += 2;
    }
    elsif (substr($s, $pos, 3) eq '$((') { push @out, '$(('; $pos += 3; push @st, ['A', 2]; }
    elsif (substr($s, $pos, 2) eq '$(') { push @out, '$('; $pos += 2; push @st, ['P', 0]; }
    elsif (substr($s, $pos, 2) eq '${') { push @out, '${'; $pos += 2; push @st, ['B', 0]; }
    else { push @out, $ch; $pos++; }
    $prev = 'x';
    next;
  }
  # Contextos N (comando), P ($( )), A (aritmética) y B (${ }).
  if ($s =~ /\G([^\\\x27"\x60\$#<\[\]()\n{}]++)/gc) { push @out, $1; $pos = pos($s); $prev = substr($1, -1); next; }
  my $ch = substr($s, $pos, 1);
  if ($ch eq "\\") {
    my $nx = substr($s, $pos + 1, 1);
    if ($nx eq "\n") { $pos += 2; next; }
    push @out, $ch . $nx; $pos += 2; $prev = 'x';
  }
  elsif ($ch eq "\x27") { push @out, $ch; $pos++; push @st, ['S']; $prev = 'x'; }
  elsif ($ch eq '"') { push @out, $ch; $pos++; push @st, ['D']; $prev = 'x'; }
  elsif ($ch eq "\x60") { push @out, $ch; $pos++; $bt ^= 1; $prev = 'x'; }
  elsif ($ch eq '$') {
    my $nx = substr($s, $pos + 1, 1);
    $prev = 'x';
    if ($nx eq "\x27") { push @out, '$' . $nx; $pos += 2; push @st, ['C']; }
    elsif ($nx eq '"') { push @out, '$' . $nx; $pos += 2; push @st, ['D']; }
    elsif (substr($s, $pos, 3) eq '$((') { push @out, '$(('; $pos += 3; push @st, ['A', 2]; }
    elsif ($nx eq '(') { push @out, '$('; $pos += 2; push @st, ['P', 0]; $prev = '('; }
    elsif ($nx eq '{') { push @out, '${'; $pos += 2; push @st, ['B', 0]; }
    elsif ($nx ne '' && index('#?!$-@*', $nx) >= 0) { push @out, '$' . $nx; $pos += 2; }
    else { push @out, '$'; $pos++; }
  }
  elsif ($ch eq '#') {
    if (($t eq 'N' || $t eq 'P') && !$bt && $prev =~ /\A[\s;&|(]\z/) {
      my $e = index($s, "\n", $pos);
      $pos = $e < 0 ? $n : $e;
    } else { push @out, $ch; $pos++; $prev = 'x'; }
  }
  elsif ($ch eq '<') {
    if (substr($s, $pos, 3) eq '<<<') { push @out, '<<<'; $pos += 3; $prev = 'x'; next; }
    if (substr($s, $pos, 2) ne '<<') { push @out, $ch; $pos++; $prev = 'x'; next; }
    my ($wp, $delim, $ok) = ($pos + 2, '', 0);
    if (($t eq 'N' || $t eq 'P') && !$bt && !$db && ($pos == 0 || substr($s, $pos - 1, 1) ne '<')) {
      $wp++ if substr($s, $wp, 1) eq '-';
      pos($s) = $wp; $s =~ /\G[ \t]*+/gc; $wp = pos($s);
      while ($wp < $n) {
        pos($s) = $wp;
        if ($s =~ /\G([^\s;&|()<>\x27"\\\$\x60]++)/gc) { $delim .= $1; }
        elsif ($s =~ /\G\x27([^\x27\n]*+)\x27/gc) { $delim .= $1; }
        elsif ($s =~ /\G"([^"\n\\\$\x60]*+)"/gc) { $delim .= $1; }
        elsif ($s =~ /\G\\([^\n])/gc) { $delim .= $1; }
        elsif ($s =~ /\G\$(?=[\x27"])/gc) { }
        else { last; }
        $wp = pos($s);
      }
      $ok = $delim ne '' && ($wp >= $n || substr($s, $wp, 1) =~ /\A[\s;&|()<>]\z/);
    }
    if ($ok) {
      push @out, ''; 
      push @pend, { slot => $#out, delim => $delim, text => substr($s, $pos, $wp - $pos), depth => scalar(@st) };
      $pos = $wp; $prev = ' ';
    } else { push @out, '<<'; $pos += 2; $prev = 'x'; }
  }
  elsif ($ch eq '[') {
    if (($t eq 'N' || $t eq 'P') && substr($s, $pos, 2) eq '[[' && substr($s, $pos + 2, 1) =~ /\A[ \t]\z/ && $prev =~ /\A[\s;&|(]\z/) {
      push @out, '[['; $pos += 2; $db = 1;
    } else { push @out, $ch; $pos++; }
    $prev = 'x';
  }
  elsif ($ch eq ']') {
    if ($db && substr($s, $pos, 2) eq ']]' && $prev =~ /\A\s\z/) { push @out, ']]'; $pos += 2; $db = 0; }
    else { push @out, $ch; $pos++; }
    $prev = 'x';
  }
  elsif ($ch eq '(') {
    if ($t eq 'A') { $st[-1][1]++; push @out, $ch; $pos++; }
    elsif (substr($s, $pos, 2) eq '((') { push @out, '(('; $pos += 2; push @st, ['A', 2]; }
    else { $st[-1][1]++ if $t eq 'P'; push @out, $ch; $pos++; }
    $prev = '(';
  }
  elsif ($ch eq ')') {
    push @out, $ch; $pos++; $prev = 'x';
    if ($t eq 'A') { pop @st if --$st[-1][1] <= 0; }
    elsif ($t eq 'P') { if ($st[-1][1] > 0) { $st[-1][1]--; } else { pop @st; } }
  }
  elsif ($ch eq '}') { push @out, $ch; $pos++; $prev = 'x'; pop @st if $t eq 'B'; }
  elsif ($ch eq '{') { push @out, $ch; $pos++; $prev = 'x'; }
  else {
    # Salto de línea: aquí empiezan los cuerpos de los heredocs abiertos a este
    # nivel (los abiertos en un contexto más externo esperan).
    push @out, $ch; $pos++; $prev = "\n";
    if (@pend && ($t eq 'N' || $t eq 'P')) {
      my (@keep, $cur);
      $cur = scalar @st;
      for my $h (@pend) {
        if ($h->{depth} < $cur) { push @keep, $h; next; }
        my $d = $h->{delim};
        my $found = 0;
        if (!defined $nofound{$d} || $pos < $nofound{$d}) {
          pos($s) = $pos;
          if ($s =~ /\G(?:(?![ \t]*\Q$d\E[ \t]*(?:\n|\z))[^\n]*+\n)*+[ \t]*\Q$d\E[ \t]*(?:\n|\z)/gc) { $pos = pos($s); $found = 1; }
          else { $nofound{$d} = $pos; }
        }
        $out[$h->{slot}] = $h->{text} unless $found;
      }
      @pend = @keep;
    }
  }
}
$out[$_->{slot}] = $_->{text} for @pend;
$_ = join '', @out;
s/\\\z//;
s{((?:\$?\x27[^\x27]*\x27|\$?"(?:[^"\\]|\\.)*")+)}{
  my ($run, $ph, $d) = ($1, $ENV{GUARD_SANITIZE_PH}, q{[\s;&|(){}<>\x60]});
  my $pre = $-[0] > 0 ? substr($_, $-[0] - 1, 1) : q{};
  my $post = $+[0] < length($_) ? substr($_, $+[0], 1) : q{};
  my $attached = ($pre ne q{} && $pre !~ m{$d}) || ($post ne q{} && $post !~ m{$d}) || $run =~ m{\A\$};
  my $text = join q{}, map { my $t = $_; $t =~ s/\A\$//; substr($t, 1, length($t) - 2) } ($run =~ m{\$?\x27[^\x27]*\x27|\$?"(?:[^"\\]|\\.)*"}g);
  ($attached && $text =~ m{\A[A-Za-z0-9._/:+=@%,-]*\z}) ? $text : $ph;
}ge;
s{\\([^;&|\x27"<>()\$\x60\s\\])}{$1}g;
PERL
}

guard_sanitize() {
  if command -v perl > /dev/null 2>&1; then
    # Dos pasadas dentro de perl (programa en _guard_sanitize_perl).
    #
    # Pasada 1: un escáner carácter a carácter con una pila de contextos
    # léxicos (comando, comilla simple, comilla doble, $'...', "$( )", "${ }",
    # aritmética "(( ))"/"$(( ))"). Sabe en qué contexto está cada "#" y cada
    # "<<", y hace tres cosas:
    #   - une "\" + newline como el shell (fuera de comillas simples y de
    #     comentarios: bash no continúa la línea dentro de un comentario);
    #   - quita los comentarios: un "#" que abre comentario (inicio de palabra
    #     tras espacio, ";", "&", "|" o "(", fuera de comillas, de "${ }", de
    #     aritmética y de backticks) descarta hasta el fin de línea ANTES de
    #     emparejar comillas. "$#", "${#x}", "${x#y}", "a#b", "\#", "$((16#ff))",
    #     "\"a # b\"" y "'a # b'" no son comentarios;
    #   - quita los heredocs: "<<PALABRA" solo abre heredoc en posición de
    #     operador (no dentro de comillas, de "[[ ]]", de un comentario, de una
    #     aritmética ni de backticks, y no "<<<"). El delimitador se lee como lo
    #     lee el shell (comillas y "\" quitadas: <<E"OF", <<\EOF, <<EOF#). El
    #     cuerpo empieza tras el primer salto de línea al mismo nivel de
    #     anidamiento y llega hasta la primera línea igual al delimitador (con
    #     espacios/tabs alrededor tolerados: más permisivo que bash, lo que deja
    #     VISIBLE de más, nunca de menos). Con varios heredocs en la línea se
    #     quitan en orden. El resto de la línea de apertura se conserva, porque
    #     son comandos reales ("cat <<EOF && git push origin HEAD:main"). Un
    #     heredoc sin terminador no quita nada (el "<<PALABRA" y el cuerpo
    #     quedan como estaban).
    # Todo lo que el escáner no reconoce con certeza queda visible: ante la
    # duda el texto llega a los guards (falso positivo = dirección segura).
    # La búsqueda del terminador usa "[^\n]*+\n" por línea con un lookahead
    # negativo: cada iteración avanza exactamente un salto de línea (terminación
    # lineal, sin backtracking catastrófico) y se detiene en el PRIMER
    # terminador, como bash. %nofound recuerda desde qué posición no hay
    # terminador para un delimitador, para no re-escanear hasta el final en cada
    # heredoc sin cerrar.
    #
    # Pasada 2 (regex, sin contexto): los spans single-quoted y double-quoted
    # se sanean en UNA sola pasada con alternancia (no dos reglas secuenciales):
    # el span que abre primero consume el texto hasta su propio cierre, sin
    # importar qué tipo de comilla sea — así es como el shell realmente parsea.
    # Dos reglas separadas rompen esto en ambas direcciones (dos apóstrofes en
    # spans double-quoted distintos se emparejarían entre sí, y al revés) y se
    # tragan el comando real de en medio como si fuera contenido quoted.
    # Cada span quoted se reemplaza por $2 (por defecto un espacio). Los
    # guards de git pasan "Q" vía guard_init (#120): un placeholder PEGADO, sin
    # espacios alrededor, que sigue siendo UN token. Con el span vacío, "git -c
    # 'user.name=x' push origin main" quedaba como "git -c push origin main" y
    # "-c\s+\S+" (GUARD_GIT_OPTS) se tragaba "push" como valor de -c: el guard
    # salía 0 sin ver el push. Con "Q", "-c" consume el placeholder y "push"
    # queda como subcomando. El contenido quoted sigue invisible (un "main" o
    # "--force" entre comillas no se ve; ver "Fuera de alcance"): "Q" no es
    # ningún token vigilado. Los guards de gh (block-admin-merge,
    # pre-merge-check) conservan el espacio: GUARD_GH_PR_MERGE_RE tolera solo 2
    # tokens entre "gh"/"pr"/"merge", y con "Q" cada valor quoted cuenta como
    # token ('gh -R "a/b" -R "c/d" pr merge 5 --admin' dejaba de bloquear;
    # verificado ejecutando block-admin-merge con el placeholder).
    # El reemplazo depende de la PALABRA entera, porque el shell une las
    # comillas pegadas con el texto vecino (--force'' es --force, ""git es git,
    # g''it es git): una racha de spans quoted contiguos que es la palabra
    # completa (delimitada por espacio, ; & | ( ) { } < > backtick, el inicio o
    # el fin) va como el placeholder; si va pegada a texto sin comillas, se
    # une sin comillas, como el shell (#120, ronda 1 de review: con "Q" pegado,
    # "git push origin feature/x --force''" quedaba "--forceQ" y pasaba). Solo
    # se une si el contenido es una palabra simple ([A-Za-z0-9._/:+=@%,-], o
    # vacío): --force'' es --force, --for"ce" es --force, HEAD:"main" es
    # HEAD:main. Con otro contenido pegado a texto (espacios, $, *, ...) queda
    # el placeholder: no se expone un mensaje entre comillas.
    # Con el placeholder " " (guards de gh) una racha SUELTA no cambia: ya separa.
    # Un "$" pegado delante de un span ($'main', $"main") es la forma ANSI-C /
    # localizada del mismo span: se acepta y se descarta al unir, y una racha
    # que empieza por "$" cuenta siempre como pegada a texto (git $'commit' es
    # git commit). Una barra invertida final se descarta (#118).
    # Después de las comillas, la barra invertida SIN comillas se quita como
    # hace el shell: \X pasa a X para cualquier X salvo los caracteres que
    # cambian el parseo (; & | ' " < > ( ) $, backtick, espacio, barra,
    # newline): HEAD:ma\in es HEAD:main, --forc\e es --force, g\it es git y
    # push.default\=matching es push.default=matching. No toca \; \& \| ni \'
    # (documentados en "Fuera de alcance"). Los guards de gh lo reciben igual:
    # g\h pr merge --admin ahora bloquea, como en el shell.
    local sanitized status placeholder="${2:- }"
    sanitized=$(printf '%s' "$1" | GUARD_SANITIZE_PH="$placeholder" perl -0777 -pe "$(_guard_sanitize_perl)")
    status=$?
    # Red de seguridad para cualquier patológico futuro no anticipado por
    # el fix de arriba: si perl no vuelve a tiempo, alarm(5) lo mata (sin
    # $SIG{ALRM} instalado, la señal termina el proceso — perl sale con
    # 128+14). 5s da margen contra degradaciones espurias por máquina
    # cargada sin debilitar la protección: medido, un caso lineal de
    # 348 KB tarda 0s. Si perl falla por cualquier motivo (timeout o
    # error), NO se puede devolver su stdout (vacío o parcial): eso
    # equivaldría a sanear todo el comando a la nada, y el grep de cada
    # guard nunca matchearía nada — fail-open silencioso. Se cae al mismo
    # fallback que "perl no disponible": comando sin sanear (más falsos
    # positivos, la dirección segura), avisado por stderr.
    if [ "$status" -ne 0 ]; then
      echo "guard-matching: saneo abortado (perl salió con estado $status, posible timeout), matching sin saneo (posibles falsos positivos)" >&2
      printf '%s' "$1"
      return 1
    else
      printf '%s' "$sanitized"
      return 0
    fi
  else
    echo "guard-matching: perl no disponible, matching sin saneo (posibles falsos positivos)" >&2
    printf '%s' "$1"
    return 1
  fi
}

# guard_command_has_nul: recibe por $1 el JSON crudo leído de stdin (el
# mismo $INPUT que cada guard ya guardó antes de extraer .tool_input.command
# con jq) y devuelve 0 si ese campo contiene un byte NUL, 1 en caso
# contrario. El NUL nunca llega como byte real a este punto — jq lo expone
# como el escape "\u0000" dentro del string JSON, porque INPUT=$(cat) ya lo
# descartó de la variable bash (los strings de bash no pueden contener un
# NUL) sin descartar el resto del comando a los dos lados. Esa es la razón
# por la que hace falta detectarlo ACÁ, sobre $INPUT, y no más abajo sobre
# $COMMAND: para cuando $COMMAND existe como variable, el guard ya perdió
# la señal de que el comando original traía un NUL, y el texto que queda
# (con el NUL simplemente borrado, no el comando cortado ahí) decide el
# veredicto sin que quien lo escribió sepa que una parte de su comando es
# invisible para el guard.
guard_command_has_nul() {
  echo "$1" | jq -e '.tool_input.command // "" | contains("\u0000")' > /dev/null 2>&1
}

# guard_block <motivo>: escribe "BLOCKED: <GUARD_NAME>: <motivo>" en stderr y
# sale con 2. Requiere GUARD_NAME seteado por guard_init.
guard_block() {
  echo "BLOCKED: ${GUARD_NAME}: $1" >&2
  exit 2
}

# guard_init <nombre-del-guard> [placeholder]: preámbulo común de los guards PreToolUse.
# Se llama DESPUÉS de sourcear esta lib (el caller ya verificó que la lib
# existe; sin lib no hay guard_init que llamar — ese check queda en el
# guard). Fail-closed sin jq ni grep (las dependencias de binarios del
# preámbulo y de los fragmentos que cada guard consume con "grep -qE": un grep
# ausente haría que "! … | grep -qE" invirtiera el 127 y el guard saliera 0
# sin evaluar nada). Deja definidas GUARD_NAME, INPUT, COMMAND, INPUT_CWD,
# SANITIZED_COMMAND, GUARD_SANITIZE_STATUS. Nunca imprime en stdout.
guard_init() {
  GUARD_NAME="$1"
  command -v jq > /dev/null 2>&1 || { echo "BLOCKED: ${GUARD_NAME} no operativo: falta jq" >&2; exit 2; }
  command -v grep > /dev/null 2>&1 || { echo "BLOCKED: ${GUARD_NAME} no operativo: falta grep" >&2; exit 2; }
  INPUT=$(cat)
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
  INPUT_CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
  guard_command_has_nul "$INPUT" && guard_block "el comando trae un byte NUL"
  SANITIZED_COMMAND=$(guard_sanitize "$COMMAND" "${2-Q}")
  GUARD_SANITIZE_STATUS=$?
}

# guard_session_dir: imprime el directorio de la sesión resuelto con
# pwd -P (INPUT_CWD si vino en el JSON, el cwd del proceso si no). Devuelve
# 1 sin imprimir nada si INPUT_CWD vino y no es un directorio — el caller
# decide bloquear (guards de árbol) o seguir.
guard_session_dir() {
  if [ -n "$INPUT_CWD" ]; then
    [ -d "$INPUT_CWD" ] || return 1
    (cd "$INPUT_CWD" && pwd -P)
  else
    pwd -P
  fi
}

# guard_resolve_session_dir <payload-json>: árbol de la sesión para los hooks
# no-bloqueantes (pre-compact-snapshot, subagent-stop-log, post-pr-create,
# docker-refresh). Lee ".cwd" del payload (vacío, null o ausente = no viene),
# lo deja en INPUT_CWD y resuelve con guard_session_dir: ".cwd" si viene (en
# una sesión de worktree de la app de escritorio el proceso corre en el
# checkout principal y ".cwd" es el worktree), el cwd del proceso si no.
# Devuelve 0 con SESSION_DIR resuelto (ruta física, no vacía). Devuelve 1
# con SESSION_DIR vacío y el motivo exacto en GUARD_SESSION_DIR_REASON:
#   - "el .cwd del payload no es un directorio"
#   - "no se pudo entrar al .cwd del payload" (es directorio, el cd falla)
#   - "no se pudo resolver el directorio del proceso" (sin .cwd y pwd -P falla)
# Nunca imprime, y el valor de ".cwd" no entra al motivo. El caller arma su
# mensaje con el motivo y nunca cae al árbol del proceso tras un fallo: sería
# actuar sobre el repo equivocado. Setea INPUT_CWD, SESSION_DIR y
# GUARD_SESSION_DIR_REASON en el shell del caller (no la llames en subshell).
guard_resolve_session_dir() {
  INPUT_CWD=$(echo "$1" | jq -r '.cwd // empty' 2> /dev/null)
  SESSION_DIR=""
  GUARD_SESSION_DIR_REASON=""
  if [ -n "$INPUT_CWD" ] && [ ! -d "$INPUT_CWD" ]; then
    GUARD_SESSION_DIR_REASON="el .cwd del payload no es un directorio"
    return 1
  fi
  if SESSION_DIR=$(guard_session_dir 2> /dev/null) && [ -n "$SESSION_DIR" ]; then
    return 0
  fi
  SESSION_DIR=""
  if [ -n "$INPUT_CWD" ]; then
    GUARD_SESSION_DIR_REASON="no se pudo entrar al .cwd del payload"
  else
    GUARD_SESSION_DIR_REASON="no se pudo resolver el directorio del proceso"
  fi
  return 1
}

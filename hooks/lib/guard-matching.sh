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
#   - "&>" pegado a una opción de git: "git -C&>/dev/null . push origin HEAD:main",
#     "git -C&>/dev/null . push --force origin feat" y "git -C&>/dev/null . reset --hard
#     HEAD~1" (bash y zsh los ejecutan como "git -C . …", la redirección no lleva
#     espacio). Ni producción (2ae66a8, rc 0) ni los guards de git actuales los ven:
#     PASAN. Los guards de gh sí: miran la mención también sobre el saneo de 2ae66a8
#     sin cambios (guard_sanitize_frozen), porque ahí producción bloqueaba
#     "gh -R&>/dev/null o/r pr merge 5 --admin".
#   - un "<<" que bash toma por aritmética: el escáner NO interpreta "nombre[…]=" ni "$[ … ]", así que ahí un "<<" abre
#     heredoc (como en 417d006) y esconde hasta su terminador. Lo cubren las otras lecturas (la legacy en los cinco
#     guards, la frozen en los de gh) salvo cuando bash asigna y ejecuta la línea siguiente y el terminador del
#     "heredoc" que ve el saneo de 2ae66a8 cae después: "x[1<<EOF]=3" (solo, o con "!", "time", "then", "do", "else",
#     un backtick, "a=b ", ": || " o "echo a && " delante, "echo a;x[1<<EOF]=3", "echo $[1<<EOF]") + el comando +
#     "EOF]=3" + una línea "EOF": ejecutado con bash; producción (2ae66a8) y 417d006 tampoco los bloquean (rc 0), PASAN;
#   - sin perl en el PATH, una palabra partida con una expansión ("gh pr mer${x}ge 5"): pre-merge-check ya no bloquea
#     todo Bash sin perl (producción sí lo hacía, también "ls -la"), y la búsqueda laxa no ve "merge": PASA. Con perl
#     tampoco la ven ni producción ni estos guards (variables, ver arriba);
#   - "$(gh<<'E' pr merge 5 --admin" + cuerpo + "E)": bash ejecuta el merge (gh falso, verificado) y producción
#     (rc 0) tampoco lo ve ("<<" en medio de la palabra del comando): PASA;
#   - un heredoc dentro de "$( )" cuyo cuerpo trae un ")" seguido de comilla: bash
#     3.2 cierra el "$(" en ese ")" y ejecuta lo que sigue; zsh lo parsea como
#     heredoc y NO ejecuta ese push. Forma VÁLIDA (también con <<'EOF', y sin
#     comillas: x=$(cat <<EOF / a) && git push … / EOF / ) ):
#         x="$(cat <<EOF
#         a)" && git push origin HEAD:main
#         EOF
#         )"
#     Ejecutado: bash 3.2 corre el push, zsh no. Ni producción (2ae66a8) ni el saneo
#     actual la ven: PASA. Un disparador por ")" + comilla en el cuerpo la cerraba,
#     pero daba falsos positivos en mensajes de commit y de PR ("guard_init()",
#     x="$(cat f)") y se quitó.
#     Con extglob dentro ($(@(#a)cat <<-EOF + línea con el push) bash NO ejecuta el
#     push (error de sintaxis, verificado) y el saneo bloquea: falso positivo.
#     Basura sintáctica de la que bash 3.2 se recupera (pasa; comando inválido;
#     ejecutada con bash 3.2, zsh no): `!((#i)echo "$(#ls *(.)[[x="$(cat <<EOF`,
#     `EO\` + `F`, `x=$(grep -c foo case)`, `"${x/'/}"$'echo} esac)"` + push (bash 3.2
#     toma la `'` de `${ }` como comilla; zsh: unmatched), `"e ; f"--force))`,
#     `git push -o "t=a & b" --force origin feat`, `}`, una por línea;
#   - saneo de comillas, heredocs y comentarios (#150), DOBLE LECTURA. guard_sanitize
#     emite (1) la lectura del escáner nuevo, (2) tras un \001, las lecturas
#     alternativas del modo duda y (3) tras el ÚLTIMO \001 la lectura legacy: el saneo
#     de producción de la 4.2.1 (2ae66a8) congelado (GUARD_SANITIZE_LEGACY_PERL_SRC).
#     Los guards casan sobre todo el texto: lo que producción bloqueaba sigue
#     bloqueando sin depender de que el escáner acierte, y el escáner solo suma
#     visibilidad. Garantiza monotonía respecto de producción (copia congelada en
#     tests/adversarial/fixtures/frozen-2ae66a8; diff-guard-corpus.sh y el fuzz la
#     comprueban); NO garantiza que el escáner lea como el shell, y hereda los falsos
#     positivos de producción (dos heredocs en una línea con el push solo en el cuerpo
#     del segundo; terminador partido con "\" en heredoc con comillas). Las
#     decisiones que exigen ver todo (no correr la suite en un push que solo borra
#     refs o sube tags) piden que TODAS las lecturas lo digan; el conteo de "cd"
#     cuenta cada lectura por separado y vale el mayor. Un byte \001 o \002 en el
#     comando se bloquea como el NUL. El escáner es un escáner con contexto léxico
#     (comillas, "#", "[[ ]]", "(( ))", "$(( ))", "${ }", "$( )", backticks), no un
#     parser de shell. Comentarios "#" (un " #" dentro de un paréntesis de glob o
#     extglob NO lo es), "<<" en posición de operador, aritmética (una "$((" o "((" cuyo contenido no es
#     aritmética cerrada es "$( ("), varios heredocs por línea, "\"+newline en el
#     cuerpo, comillas escapadas (\'), "case … esac" dentro de "$( )" (también
#     un "esac" tras "}", ")" o "fi" y un "case" tras "{", "(", ";", "&&", "||", "|",
#     do, then, else) se tratan como el shell. El texto de las sustituciones de
#     comando dentro de comillas dobles ("$( )", backticks, "${x:-$( )}") y en
#     cuerpos de heredoc SIN comillas en el delimitador es código y queda VISIBLE al
#     final, una unidad por sustitución, mientras el literal del string va al
#     placeholder. Un span con "$" o backtick pegado a texto ("$BRANCH":feature/x)
#     queda como Q:feature/x; solo se funde sin placeholder si completa una palabra
#     (--force"$x", o "${x}"git en posición de comando). guard_sanitize_scope trata cada
#     sustitución (con sus líneas y anidadas) como unidad para los conteos de
#     "cd"/"-R" (subshell).
#     MODO DUDA ADITIVO: ante un disparador (un "#" tras ")", "<", ">", "(" o "|";
#     un heredoc sin terminador o con delimitador no reconocible; "[[", "${ }" o
#     "(( ))" abiertos a través de un salto de línea; un backtick tras "#"; una
#     sustitución, case o comilla sin cerrar al final) el escáner añade una lectura
#     alternativa desde la línea del disparador: el saneo normal sin duda. Un comando
#     que es solo un comentario es válido (salida vacía): el programa termina su
#     salida con un centinela \002 y solo su ausencia cuenta como saneo abortado.
#     Inventario de lo EJECUTADO (shells /bin/bash 3.2 y /bin/zsh; bash 5 no estaba
#     disponible): tests/adversarial/fuzz-guard-oracle.sh genera comandos aleatorios,
#     los corre con el push sustituido por un marcador y exige rc 2 del guard real si el
#     shell lo ejecutó (y rc 2 donde producción lo daba); diff-guard-corpus.sh hace lo
#     mismo con los casos del repo y compara los cotidianos con producción; ver el
#     reporte del lote para semillas y N. Fuera de eso no se verificó nada más;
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
# Redirecciones delante del comando (>/dev/null git push …, 2>&1 git push …,
# &>log gh pr merge …, <<<x git push …, con o sin espacio antes del destino): bash
# y zsh las aceptan antes de la palabra del comando y el comando corre igual. Van
# tras el ancla y entre las asignaciones/wrappers de GUARD_ENV_PREFIX. Un
# "echo x > git push origin main" no ancla: la redirección solo cuenta tras el
# separador, no tras otra palabra.
GUARD_REDIR_ONE='([0-9]*(>>|>\||>&|<&|<<<|<<-?|<>|>|<)|&>>?)\s*[^[:space:];&|()<>]+\s+'
# shellcheck disable=SC2034 # se usa en los guards que sourcean este archivo
GUARD_ANCHOR='(^|&&|\|\||;|\||\$\(|`|\(|\{|&|\))\s*((then|do|else|elif|if|while|until|!)\s+)*('"$GUARD_REDIR_ONE"')*'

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

# Valor de una asignación de entorno: caracteres sin espacio ni "\", o "\" + cualquier carácter
# (X=a\ b: bash ejecuta con X='a b'). Las dos ramas son disjuntas, sin backtracking ambiguo.
# shellcheck disable=SC2034 # se compone dentro de GUARD_ENV_PREFIX
GUARD_ENV_VAL='([^[:space:]\\]|\\.)*'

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
GUARD_ENV_PREFIX='([A-Za-z_][A-Za-z0-9_]*='"$GUARD_ENV_VAL"'\s+|'"$GUARD_REDIR_ONE"')*(((time|nohup|command|coproc|exec|env|sudo|doas|nice|ionice|arch)'"$GUARD_REDIR_ONE"'|(time|nohup|command|coproc)(\s+-\S+)*\s+|exec(\s+(-a\s+\S+|-\S+))*\s+|env(\s+(-[uC]\s+\S+|-\S*|[A-Za-z_][A-Za-z0-9_]*='"$GUARD_ENV_VAL"'))*\s+|timeout(\s+-\S+(\s+[A-Za-z0-9]+)?)*\s+[0-9.]+[smhd]?([0-9.]+[smhd])*\s+|xargs(\s+(-[ILnPsdEJ]\s+\S+|-\S+(\s+(\{\}|[0-9]+|[^-g[:space:]]\S*|g([^i[:space:]]\S*)?|gi([^t[:space:]]\S*)?|git\S+))?))*\s+|(sudo|doas)(\s+(-u\s+\S+|-\S+))*\s+|nice(\s+(-n\s+\S+|-\S+))*\s+|ionice(\s+(-[cnp]\s+\S+|-\S+))*\s+|stdbuf(\s+(-[ioe]\s+\S+|-\S+))*\s+|caffeinate(\s+(-[tw]\s+\S+|-\S+))*\s+|chrt(\s+-\S+)*\s+[0-9]+\s+|taskset(\s+-\S+)*\s+[0-9A-Fa-fx,-]+\s+|arch(\s+-\S+)*\s+)([A-Za-z_][A-Za-z0-9_]*='"$GUARD_ENV_VAL"'\s+|'"$GUARD_REDIR_ONE"')*)*'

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
# en tiempo de ejecución o sin salida). El texto crudo NO es una dirección segura:
# un ";", "&" o "|" dentro de comillas corta el segmento del guard y esconde el
# flag que sigue (git push -o "ci.skip;x" --force origin feat). Por eso todos los
# guards pasan por guard_init, que con el saneo degradado BLOQUEA si el comando
# crudo menciona lo vigilado (git+push, git+reset, gh+merge). pre-merge-check.sh
# además EXTRAE datos del texto (el número de PR) y sobre texto sin sanear
# agarraría un señuelo quoted: ahí tampoco sirve el texto crudo. Ver
# hooks/pre-merge-check.sh.
#
# Si perl no está disponible, se devuelve el comando sin sanear (fallback
# al comportamiento que block-admin-merge.sh y los guards de git tenían
# antes de este helper, que nunca dependió de perl). Es la dirección
# segura para un guard que solo bloquea: sin perl hay más falsos positivos
# posibles (texto quoted que menciona la frase vigilada), pero nunca un
# falso negativo silencioso por dependencia ausente. Se anuncia por stderr
# para que el modo degradado sea visible en vez de un fallback silencioso.
# GUARD_SANITIZE_PERL_SRC: programa perl de guard_sanitize. Se arma con el
# builtin "read" desde un heredoc con delimitador entre comillas (no pelea con
# el quoting de bash y no depende de ningún binario externo: con un PATH sin
# "cat" un programa vacío haría que "perl -pe ''" devolviera la entrada sin
# sanear con estado 0). guard_sanitize trata un programa vacío como fallo.
IFS= read -r -d '' GUARD_SANITIZE_PERL_SRC <<'PERL' || true
BEGIN { alarm 3 }
# Escáner con contexto léxico que emite el resultado final (ver guard_sanitize).
# @out: strings (texto visible) o ['q', $dolar, $interior] (span entrecomillado
# reconocido, que el ensamblado final reemplaza por el placeholder).
# Pila @st: [tipo, parénDepth, caseDepth, inicioSpan, dolar, cierre]
#   N comando | P $( ) | T backticks | A aritmética | B ${ } | S '..' | C $'..' | D ".."
my ($ph, $dre) = ($ENV{GUARD_SANITIZE_PH}, qr{[\s;&|(){}<>\x60]});
my $render = sub {
  my @o = grep { (ref $_ ? $_->[0] ne 'm' : length $_) } @_;
  my @res;
  for (my $i = 0; $i < @o;) {
    if (!ref $o[$i]) { push @res, $o[$i++]; next; }
    my ($j, @sp) = ($i);
    while ($j < @o && ref $o[$j]) { push @sp, $o[$j++]; }
    my $pre = $i > 0 ? substr($o[$i - 1], -1) : '';
    my $post = $j < @o ? substr($o[$j], 0, 1) : '';
    my $attached = ($pre ne '' && $pre !~ $dre) || ($post ne '' && $post !~ $dre) || $sp[0][1] ne '';
    my $text = join '', map { $_->[2] } @sp;
    # Un span con "$" o backtick pegado a texto es un valor desconocido: placeholder, como el
    # saneo de producción ("$BRANCH":feature/x queda Q:feature/x, no :feature/x, que se leería
    # como un borrado). Solo se funde sin placeholder cuando el valor puede completar una
    # palabra: pegado a una letra anterior ("--force"$x"") o, en posición de comando, a la
    # palabra siguiente ("${x}"git es git).
    my $lead = '';
    for (my $k = $#res; $k >= 0 && length($lead) < 64; $k--) { $lead = $res[$k] . $lead; }
    my $cmdpos = $lead =~ /(?:\A|[\n;&|({])[ \t]*\z/;
    my $glue = ($pre =~ /\A[A-Za-z0-9._-]\z/) || ($cmdpos && $post =~ /\A[A-Za-z]\z/);
    push @res, ($attached && $text =~ m{\A[A-Za-z0-9._/:+=@%,-]*\z}) ? $text : ($attached && $text =~ /[\$\x60]/ && $glue) ? '' : $ph;
    $i = $j;
  }
  return join '', @res;
};
# Contenido de una aritmética real: paréntesis balanceados (2 niveles), sin ";",
# comillas, backticks ni "$(" y sin dos palabras seguidas (eso es un comando).
my $arith = qr/\G\$?\(\(((?:[^()\\;\x27"\x60\$]|\$[\w#?!\$@*-]|\$\{[^{}()]*\}|\((?:[^()\\;\x27"\x60\$]|\$\w|\((?:[^()\\;\x27"\x60\$])*\))*\))*)\)\)/;
# Lecturas alternativas del tramo dudoso (modo duda ADITIVO): la duda solo añade
# visibilidad. Van al final tras una línea con \x01.
my @ALT;
my $depth = 0;
my $san; $san = sub {
my ($s, $force, $nd) = @_;
$depth++;
$force = -1 unless defined $force;
my $n = length $s;
my (@out, @pend, %idx, @extra, @st);
my ($pos, $prev, $db, $doubt, $dl, $dq, $qd, $trig, $lastp);

# Heredocs cuyo contexto de apertura ya se cerró no tienen cuerpo (bash lo
# deja vacío): se restaura el texto y lo que sigue queda visible.
my $prune = sub {
  # Las profundidades de @pend no decrecen: lo que hay que podar está al final.
  while (@pend && $pend[-1]{depth} > @st) {
    my $h = pop @pend;
    $out[$h->{slot}] = $h->{text} if $h->{slot} >= 0;
  }
};
# En duda una comilla solo abre span si cierra en la misma línea; la que queda
# sin pareja se descarta (no abre comentario ni heredoc ni corta un segmento).
# Código ejecutable de un cuerpo de heredoc sin comillas: "$( )" y backticks.
my $hcode = sub {
  my ($b) = @_;
  my @r;
  while ($b =~ /\G(?:[^\\\$\x60]++|\\.|\$(?!\()|(\$\()|(\x60))/gcs) {
    if (defined $1) {
      my ($st0, $d) = (pos($b) - 2, 1);
      while ($d > 0 && $b =~ /\G(?:[^()\x27"\\]++|\x27[^\x27]*+\x27|"(?:[^"\\]|\\.)*+"|\\.|[\x27"]|(\()|(\)))/gcs) {
        if (defined $1) { $d++ } elsif (defined $2) { $d-- }
      }
      push @r, substr($b, $st0, pos($b) - $st0);
    } elsif (defined $2) {
      my $st0 = pos($b) - 1;
      $b =~ /\G(?:[^\\\x60]|\\.)*+(?:\x60|\z)/gcs;
      push @r, substr($b, $st0, pos($b) - $st0);
    }
  }
  return @r;
};
my $isarith = sub {
  pos($s) = $pos;
  return 0 unless $s =~ /$arith/gc;
  return $1 !~ /[A-Za-z_]\w*\s+[A-Za-z_]/ ? 1 : 0;
};
# Comilla simple dentro de backticks sin pareja antes del cierre del backtick: bash cierra el backtick en el
# primer "`" sin escapar aunque el texto interior deje una comilla abierta, y ejecuta lo que sigue; emparejarla con
# una comilla posterior escondería el comando que hay entre las dos. ($pos ya está tras la comilla.)
my $oddq = sub {
  pos($s) = $pos;
  return $s =~ /\G(?:\\.|[^\\\x60\x27])*+\x27/gcs ? 0 : 1;
};
my $canq = sub {
  my ($k) = @_;
  return 1 unless $doubt || $dq || $dl;
  pos($s) = $pos;
  return $k eq 'S' ? scalar($s =~ /\G[^\x27\n]*+\x27/gc)
    : $k eq 'C' ? scalar($s =~ /\G(?:[^\x27\\\n]++|\\[^\n])*+\x27/gc)
    : scalar($s =~ /\G(?:[^"\\\n]++|\\[^\n])*+"/gc);
};
my $openq = sub {
  my ($type, $dollar, $qc) = @_;
  my $start = $qd == 0 ? scalar(@out) : -1;
  push @out, $dollar . $qc if $start < 0;
  push @st, [$type, 0, 0, $start, $dollar, $qc, undef, $pos - length($dollar . $qc)];
  $qd++;
};
# Sustituciones de comando ($( ), backticks) dentro de comillas: su texto es código
# que bash ejecuta. Se marcan en @out (['m', +1/-1]) y, al cerrar el span, el
# texto de cada una pasa a @extra (se añade al final, en su propia línea) mientras
# el literal del string va al placeholder. Dentro del código, las comillas son
# spans nuevos (qd se guarda y se pone a 0).
my $pushp = sub {
  my ($type, $text) = @_;
  my $saved;
  if ($qd > 0) { push @out, ['m', 1]; $saved = $qd; $qd = 0; }
  push @out, $text;
  push @st, [$type, 0, 0, -1, '', '', $saved, $pos - length $text];
};
my $popp = sub {
  my $e = pop @st;
  if (defined $e->[6]) { $qd = $e->[6]; push @out, ['m', -1]; }
};
my $closeq = sub {
  my ($e) = @_;
  $qd--;
  if ($e->[3] >= 0) {
    my @inner = splice(@out, $e->[3]);
    my ($lit, $dp, $hadreg, @cur) = ('', 0, 0);
    for my $el (@inner) {
      if (ref $el && $el->[0] eq 'm') {
        if ($el->[1] > 0) { $dp++; }
        else { $dp--; if ($dp == 0) { push @extra, [@cur]; @cur = (); $hadreg = 1; } }
      } elsif ($dp > 0) { push @cur, $el; }
      else { $lit .= ref $el ? '"' : $el; }
    }
    for (my $i = $#pend; $i >= 0; $i--) {
      next if $pend[$i]{slot} < 0;
      last if $pend[$i]{slot} < $e->[3];
      $pend[$i]{slot} = -1;
    }
    $lit .= '$(' if $hadreg;
    push @out, ['q', $e->[4], $lit];
  } else { push @out, $e->[5]; }
};
# Índice de líneas para buscar terminadores en tiempo lineal: contenido de la
# línea (lógica si el delimitador no lleva comillas: "\"+newline une líneas) ->
# posiciones de inicio, y fin de cada una.
my $logline = sub {
  my ($p, $join) = @_;
  my $content = '';
  while (1) {
    my $e = index($s, "\n", $p);
    my $seg = $e < 0 ? substr($s, $p) : substr($s, $p, $e - $p);
    my $next = $e < 0 ? $n : $e + 1;
    if ($join && $e >= 0 && $seg =~ /(\\+)\z/ && length($1) % 2) { chop $seg; $content .= $seg; $p = $next; next; }
    return ($content . $seg, $next);
  }
};
my $build = sub {
  my ($join, $dash) = @_;
  my (%lines, %end);
  my $p = 0;
  while ($p < $n) {
    my ($start, $content, $next) = ($p, $logline->($p, $join));
    my $k = $content;
    $k =~ s/\A\t+// if $dash;
    push @{$lines{$k}}, $start;
    $end{$start} = $next;
    $p = $next;
  }
  return { lines => \%lines, end => \%end };
};

PASS: while (1) {
@out = (); @pend = (); %idx = (); @extra = ();
@st = (['N', 0, 0, -1, '', '']);
($pos, $prev, $db, $doubt, $dl, $dq, $qd) = (0, "\n", 0, 0, 0, 0, 0);
my $last = -1;
$trig = -1; $lastp = 0;
while ($pos < $n) {
  if ($nd) { $doubt = 0; $dl = 0; $dq = 0; }
  elsif ($trig < 0 && ($doubt || $dq)) { $trig = $lastp > 0 ? rindex($s, "\n", $lastp - 1) + 1 : 0; }
  $lastp = $pos;
  $doubt = 1 if $force >= 0 && $pos >= $force;
  if ($pos == $last) { push @out, substr($s, $pos, 1); $pos++; $prev = 'x'; next; }
  $last = $pos;
  my $t = $st[-1][0];
  pos($s) = $pos;
  if ($t eq 'S') {
    $s =~ /\G([^\x27]*+)(\x27?)/gc;
    push @out, $1; $pos = pos($s); $prev = 'x';
    if ($2 ne '') { my $e = pop @st; $closeq->($e); $prune->(); }
    next;
  }
  if ($t eq 'C') {
    $s =~ /\G((?:[^\x27\\]++|\\.|\\\z)*+)(\x27?)/gcs;
    push @out, $1; $pos = pos($s); $prev = 'x';
    if ($2 ne '') { my $e = pop @st; $closeq->($e); $prune->(); }
    next;
  }
  if ($t eq 'D') {
    if ($s =~ /\G([^"\\\$\x60]++)/gc) { push @out, $1; $pos = pos($s); $prev = 'x'; next; }
    my $ch = substr($s, $pos, 1);
    $prev = 'x';
    if ($ch eq '"') { $pos++; my $e = pop @st; $closeq->($e); $prune->(); }
    elsif ($ch eq "\\") {
      my $nx = substr($s, $pos + 1, 1);
      push @out, $ch . $nx if $nx ne "\n";
      $pos += 2;
    }
    elsif ($ch eq "\x60") { $pos++; $pushp->('T', $ch); $prev = '('; }
    elsif (substr($s, $pos, 3) eq '$((' && $isarith->()) { push @out, '$(('; $pos += 3; push @st, ['A', 2, 0, -1, '', '']; }
    elsif (substr($s, $pos, 2) eq '$(') { $pos += 2; $pushp->('P', '$('); $prev = '('; }
    elsif (substr($s, $pos, 2) eq '${') { push @out, '${'; $pos += 2; push @st, ['B', 0, 0, -1, '', '', undef, 1]; }
    else { push @out, $ch; $pos++; }
    next;
  }
  # Contextos N (comando), P ($( )), T (backticks), A (aritmética) y B (${ }).
  if ($s =~ /\G([^\\\x27"\x60\$#<\[\]()\n{}]++)/gc) {
    my $c = $1; my $pp = $prev;
    push @out, $c; $pos = pos($s); $prev = substr($c, -1);
    $db = 0 if $db && index($c, ';') >= 0;
    if ($t eq 'P' && $c =~ /\b(?:case|esac)\b/) {
      while ($c =~ /(?:(\A)|[;&|{}()\n]|\b(?:fi|done|esac|then|do|else)\s)\s*(?:(?:then|do|else|elif|if|while|until|time|!)\s+)*(case|esac)(?=[\s;&|)]|\z)/g) {
        my ($atstart, $w) = (defined $1, $2);
        next if $atstart && $pp !~ /\A[\s;&|(){}]\z/;
        if ($w eq 'case') { $st[-1][2]++; } elsif ($st[-1][2] > 0) { $st[-1][2]--; }
      }
    }
    next;
  }
  my $ch = substr($s, $pos, 1);
  if ($ch eq "\\") {
    my $nx = substr($s, $pos + 1, 1);
    if ($nx eq "\n") { $pos += 2; next; }
    push @out, $ch . $nx; $pos += 2; $prev = 'x';
  }
  elsif ($ch eq "\x27") {
    $pos++; $prev = 'x';
    if ($t eq 'B' && $st[-1][7]) { push @out, "\x27"; }
    elsif (($t eq 'T' || (($t eq 'B' || $t eq 'P') && (grep { $_->[0] eq 'T' } @st))) && $oddq->()) { push @out, "\x27"; $doubt = 1; }
    elsif ($canq->('S')) { $openq->('S', '', "\x27"); }
  }
  elsif ($ch eq '"') {
    $pos++; $prev = 'x';
    $openq->('D', '', '"') if $canq->('D');
  }
  elsif ($ch eq "\x60") {
    $prev = 'x';
    if ($t eq 'T') { push @out, $ch; $pos++; $popp->(); $prune->(); }
    else { $pos++; $pushp->('T', $ch); $prev = '('; }
  }
  elsif ($ch eq '$') {
    my $nx = substr($s, $pos + 1, 1);
    $prev = 'x';
    if ($nx eq "\x27" || $nx eq '"') {
      $pos += 2;
      if ($canq->($nx eq '"' ? 'D' : 'C')) { $openq->($nx eq '"' ? 'D' : 'C', '$', $nx); }
    }
    elsif (substr($s, $pos, 3) eq '$((' && $isarith->()) { push @out, '$(('; $pos += 3; push @st, ['A', 2, 0, -1, '', '']; }
    elsif ($nx eq '(') { $pos += 2; $pushp->('P', '$('); $prev = '('; }
    elsif ($nx eq '{') { push @out, '${'; $pos += 2; push @st, ['B', 0, 0, -1, '', '', undef, ($qd > 0 ? 1 : 0)]; }
    elsif ($nx ne '' && index('#?!$-@*', $nx) >= 0) { push @out, '$' . $nx; $pos += 2; }
    else { push @out, '$'; $pos++; }
  }
  elsif ($ch eq '#') {
    my $inN = ($t eq 'N' || $t eq 'P');
    if ($inN && !$db && !$doubt && !$dq && !$dl && $prev =~ /\A[\s;&]\z/) {
      my $e = index($s, "\n", $pos);
      $pos = $e < 0 ? $n : $e;
    } else {
      push @out, $ch; $pos++;
      # "#" de frontera dudosa (tras ")", "<", ">", "(", "|": extglob, zsh) o dentro de
      # backticks: no se quita; las comillas del resto de la línea no abren span.
      $doubt = 1 if $t eq 'T' && $prev =~ /\A[\s;&()<>|]\z/;
      if ($inN && !$db && $prev =~ /\A[()<>|]\z/) { $dl = 1; $dq = 1; }
      $prev = 'x';
    }
  }
  elsif ($ch eq '<') {
    if (substr($s, $pos, 3) eq '<<<') { push @out, '<<<'; $pos += 3; $prev = 'x'; next; }
    if (substr($s, $pos, 2) ne '<<') { push @out, $ch; $pos++; $prev = '<'; next; }
    my ($wp, $delim, $ok, $quoted, $dash) = ($pos + 2, '', 0, 0, 0);
    if ($t eq 'A' || $t eq 'B' || $doubt || $dl || ($pos > 0 && substr($s, $pos - 1, 1) eq '<')) {
      push @out, '<<'; $pos += 2; $prev = 'x'; next;
    }
    if ($db) { $doubt = 1; push @out, '<<'; $pos += 2; $prev = 'x'; next; }
    if (substr($s, $wp, 1) eq '-') { $wp++; $dash = 1; }
    pos($s) = $wp; $s =~ /\G[ \t]*+/gc; $wp = pos($s);
    while ($wp < $n) {
      pos($s) = $wp;
      if ($s =~ /\G([^ \t\n;&|()<>\x27"\\\$\x60]++)/gc) { $delim .= $1; }
      elsif ($s =~ /\G\x27([^\x27\n]*+)\x27/gc) { $delim .= $1; $quoted = 1; }
      elsif ($s =~ /\G"([^"\n\\\$\x60]*+)"/gc) { $delim .= $1; $quoted = 1; }
      elsif ($s =~ /\G\\([^\n])/gc) { $delim .= $1; $quoted = 1; }
      elsif ($s =~ /\G\$(?=\x27[^\x27\n]*\\)/) { last; }
      elsif ($s =~ /\G\$(?=[\x27"])/gc) { }
      else { last; }
      $wp = pos($s);
    }
    $ok = $delim ne '' && ($wp >= $n || substr($s, $wp, 1) =~ /\A[ \t\n;&|()<>]\z/);
    if ($ok) {
      push @out, '';
      push @pend, { slot => $#out, delim => $delim, quoted => $quoted, dash => $dash, text => substr($s, $pos, $wp - $pos), depth => scalar(@st) };
      $pos = $wp; $prev = ' ';
    } else { $doubt = 1; push @out, '<<'; $pos += 2; $prev = 'x'; }
  }
  elsif ($ch eq '[') {
    if (substr($s, $pos, 2) eq '[[' && substr($s, $pos + 1 + 1, 1) =~ /\A[ \t]\z/ && ($t eq 'N' || $t eq 'P' || $t eq 'T')) {
      my $w = substr($s, $pos > 40 ? $pos - 40 : 0, $pos > 40 ? 40 : $pos);
      $db = 1 if $w =~ /(?:\A|[;&|({\n])[ \t]*(?:(?:then|do|else|elif|if|while|until|!)[ \t]+)*\z/;
      push @out, '[['; $pos += 2;
    }
    else { push @out, $ch; $pos++; }
    $prev = 'x';
  }
  elsif ($ch eq ']') {
    if ($db && substr($s, $pos, 2) eq ']]' && $prev =~ /\A\s\z/) { push @out, ']]'; $pos += 2; $db = 0; }
    else { push @out, $ch; $pos++; }
    $prev = 'x';
  }
  elsif ($ch eq '(') {
    if ($t eq 'A') { $st[-1][1]++; push @out, $ch; $pos++; }
    elsif (substr($s, $pos, 2) eq '((' && $t ne 'B' && $isarith->()) { push @out, '(('; $pos += 2; push @st, ['A', 2, 0, -1, '', '']; }
    else { $st[-1][1]++ if $t eq 'P'; $dl = 1 if $prev =~ /\A[@!?*+]\z/ && $t ne 'B'; push @out, $ch; $pos++; }
    $prev = '(';
  }
  elsif ($ch eq ')') {
    push @out, $ch; $pos++; $prev = ')';
    if ($t eq 'A') { if (--$st[-1][1] <= 0) { pop @st; $prune->(); } }
    elsif ($t eq 'P') {
      if ($st[-1][1] > 0) { $st[-1][1]--; }
      elsif ($st[-1][2] > 0) { }
      else { $popp->(); $prune->(); $prev = 'x'; }
    }
  }
  elsif ($ch eq '}') { push @out, $ch; $pos++; $prev = '}'; if ($t eq 'B') { pop @st; $prune->(); } }
  elsif ($ch eq '{') { push @out, $ch; $pos++; $prev = '{'; }
  else {
    # Salto de línea: aquí empiezan los cuerpos de los heredocs abiertos a este
    # nivel (los abiertos en un contexto más externo esperan).
    if ($t eq 'A' || $t eq 'B') { $doubt = 1; }
    if ($db) {
      my $b = substr($s, $pos > 8 ? $pos - 8 : 0, $pos > 8 ? 8 : $pos);
      $db = 0 unless $b =~ /(?:&&|\|\||\[\[)[ \t]*\z/;
    }
    $dl = 0; $dq = 0;
    push @out, $ch; $pos++; $prev = "\n";
    if (@pend && ($t eq 'N' || $t eq 'P' || $t eq 'T')) {
      my (@keep, $cur, $dead);
      $cur = scalar @st;
      for my $h (@pend) {
        if ($h->{depth} < $cur) { push @keep, $h; next; }
        # Si un heredoc anterior de la línea no tiene terminador, los siguientes tampoco tienen cuerpo.
        if ($dead) { $out[$h->{slot}] = $h->{text} if $h->{slot} >= 0; next; }
        my $key = ($h->{quoted} ? 'q' : 'j') . ($h->{dash} ? 'd' : 'n');
        my $ix = ($idx{$key} ||= $build->(!$h->{quoted}, $h->{dash}));
        my $arr = $ix->{lines}{$h->{delim}};
        my ($found, $from, $d) = (0, $pos, $h->{delim});
        my ($bstart, $tstart) = ($from, 0);
        if ($from < $n && !exists $ix->{end}{$from}) {
          # Inicio de línea que el índice une con la anterior (comentario de apertura
          # terminado en "\"): esa primera línea lógica se evalúa a mano.
          my ($content, $next) = $logline->($from, !$h->{quoted});
          $content =~ s/\A\t+// if $h->{dash};
          if ($content eq $d) { $tstart = $from; $pos = $next; $found = 1; } else { $from = $next; }
        }
        if (!$found && $arr) {
          my ($lo, $hi) = (0, scalar @$arr);
          while ($lo < $hi) { my $m = ($lo + $hi) >> 1; if ($arr->[$m] < $from) { $lo = $m + 1; } else { $hi = $m; } }
          if ($lo < @$arr) { $tstart = $arr->[$lo]; $pos = $ix->{end}{$arr->[$lo]}; $found = 1; }
        }
        if ($found && !$h->{quoted}) { push @extra, $depth > 12 ? $hcode->(substr($s, $bstart, $tstart - $bstart)) : map { $san->($_) } $hcode->(substr($s, $bstart, $tstart - $bstart)); }
        unless ($found) { $out[$h->{slot}] = $h->{text} if $h->{slot} >= 0; $doubt = 1; $dead = 1; }
      }
      @pend = @keep;
    }
  }
}
for my $h (@pend) { $out[$h->{slot}] = $h->{text} if $h->{slot} >= 0; }
for my $e (@st) {
  if (($e->[0] eq 'S' || $e->[0] eq 'C' || $e->[0] eq 'D') && $e->[3] >= 0) {
    splice(@out, $e->[3], 0, $e->[4] . $e->[5]);
    last;
  }
}
# Sin cerrar al final: la sustitución quedó abierta (sintaxis rota o un "case" mal
# seguido); se rehace el saneo con duda desde ahí.
if ($force < 0 && !$nd) {
  # Una comilla sin cerrar directamente en el nivel de comandos queda visible tal cual;
  # solo se repite si cuelga de otro contexto (${ }, $( ), comillas).
  for my $k (0 .. $#st) {
    my $e = $st[$k];
    next unless defined $e->[7];
    if ($e->[0] =~ /\A[PT]\z/ || ($e->[0] =~ /\A[SCD]\z/ && $k > 0 && $st[$k - 1][0] ne 'N')) { $force = $e->[7]; next PASS; }
  }
}
last;
}
if (!$nd && ($trig >= 0 || $doubt)) {
  $trig = 0 if $trig < 0;
  my $tail = substr($s, $trig);
  push @ALT, $san->($tail, -1, 1);
}
$depth--;
return ($render->(@out), map { ref $_ ? $render->(@$_) : $_ } @extra);
};
my @r = $san->($_);
if ($ENV{GUARD_SANITIZE_MAINONLY}) { @r = ($r[0]); }
elsif (@ALT) { push @r, "\x01", grep { length } @ALT; }
$_ = join "\n", @r;
s/\\\z//;
s/&(>>?)/ $1/g;
s{\\([^;&|\x27"<>()\$\x60\s\\])}{$1}g;
s/\n+\z//;
$_ .= "\x02";
PERL

# GUARD_SANITIZE_LEGACY_PERL_SRC: el saneo de producción de la versión 4.2.1 (2ae66a8),
# congelado. Va como LECTURA ADICIONAL de guard_sanitize: todo lo que ese saneo hacía
# visible a los guards lo sigue siendo, sin depender de que el escáner nuevo acierte.
# Solo se añadieron la normalización de &> (igual que el escáner) y el centinela.
IFS= read -r -d '' GUARD_SANITIZE_LEGACY_PERL_SRC <<'PERL' || true
      BEGIN { alarm 5 }
      s/(?<!\\)((?:\\\\)*)\\\n/$1/g;
      s/\\\z//;
      s{(?<!<)<<(?!<)-?[ \t]*[\x27"]?([A-Za-z0-9_-]+)[\x27"]?([^\n]*)\n(?:(?!^[ \t]*\1[ \t]*$)[^\n]*\n)*?[ \t]*\1(?:\n|$)}{
        my ($whole, $tail, $line) = ($&, $2, substr($_, 0, $-[0]));
        $line =~ s/\A.*\n//s;
        if ($line =~ m{\(\([^)]*\z}) { $whole }
        else {
          if ($tail =~ m{(?<!\\)[ \t]#}) { my $pre = substr($tail, 0, $+[0] - 1); $tail = $pre if $pre !~ m{[\x27"\x60\$]|\(\(}; }
          "$tail\n";
        }
      }gsme;
      s{((?:\$?\x27[^\x27]*\x27|\$?"(?:[^"\\]|\\.)*")+)}{
        my ($run, $ph, $d) = ($1, $ENV{GUARD_SANITIZE_PH}, q{[\s;&|(){}<>\x60]});
        my $pre = $-[0] > 0 ? substr($_, $-[0] - 1, 1) : q{};
        my $post = $+[0] < length($_) ? substr($_, $+[0], 1) : q{};
        my $attached = ($pre ne q{} && $pre !~ m{$d}) || ($post ne q{} && $post !~ m{$d}) || $run =~ m{\A\$};
        my $text = join q{}, map { my $t = $_; $t =~ s/\A\$//; substr($t, 1, length($t) - 2) } ($run =~ m{\$?\x27[^\x27]*\x27|\$?"(?:[^"\\]|\\.)*"}g);
        ($attached && $text =~ m{\A[A-Za-z0-9._/:+=@%,-]*\z}) ? $text : $ph;
      }ge;
      s{\\([^;&|\x27"<>()\$\x60\s\\])}{$1}g;
      s/&(>>?)/ $1/g;
      s/\n+\z//;
      $_ .= "\x02";
PERL

# GUARD_SANITIZE_FROZEN_PERL_SRC: el programa de saneo de 2ae66a8 BYTE A BYTE (el texto entre las comillas
# del perl -0777 -pe de tests/adversarial/fixtures/frozen-2ae66a8/hooks/lib/guard-matching.sh; un test
# estructural compara ambos textos: no lo edites). La lectura legacy de arriba agrega "&>" -> " &>" y un
# centinela, y esa normalización parte "-R&>/dev/null" en dos tokens: el patrón de mención de merge (tolera
# 2 tokens entre gh/pr/merge) deja de casar ("gh -R&>/dev/null o/r pr merge 5 --admin" daba rc 0 donde
# 2ae66a8 daba 2). La normalización sí cierra casos que 2ae66a8 dejaba pasar ("gh pr&>/dev/null merge 5
# --admin"), así que no se quita: los guards de gh miran la mención TAMBIÉN sobre esta lectura exacta
# (guard_sanitize_frozen).
IFS= read -r -d '' GUARD_SANITIZE_FROZEN_PERL_SRC <<'PERL' || true
      BEGIN { alarm 5 }
      s/(?<!\\)((?:\\\\)*)\\\n/$1/g;
      s/\\\z//;
      s{(?<!<)<<(?!<)-?[ \t]*[\x27"]?([A-Za-z0-9_-]+)[\x27"]?([^\n]*)\n(?:(?!^[ \t]*\1[ \t]*$)[^\n]*\n)*?[ \t]*\1(?:\n|$)}{
        my ($whole, $tail, $line) = ($&, $2, substr($_, 0, $-[0]));
        $line =~ s/\A.*\n//s;
        if ($line =~ m{\(\([^)]*\z}) { $whole }
        else {
          if ($tail =~ m{(?<!\\)[ \t]#}) { my $pre = substr($tail, 0, $+[0] - 1); $tail = $pre if $pre !~ m{[\x27"\x60\$]|\(\(}; }
          "$tail\n";
        }
      }gsme;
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

# guard_sanitize_frozen CMD [PLACEHOLDER]: imprime la lectura de 2ae66a8 sin cambios. Si perl no vuelve
# (alarma, error) o no está, no imprime nada y devuelve 1: el crudo no es una lectura utilizable (un span
# quoted que parte la palabra, "p''r merge", le gana a la regex) y NO da "más menciones". El consumidor
# cae a la búsqueda laxa sobre el crudo normalizado (guard_frozen_mentions).
guard_sanitize_frozen() {
  local out status
  [ -n "$1" ] || return 0
  command -v perl > /dev/null 2>&1 || return 1
  out=$(printf '%s' "$1" | GUARD_SANITIZE_PH="${2:- }" perl -0777 -pe "$GUARD_SANITIZE_FROZEN_PERL_SRC") && status=0 || status=$?
  [ "$status" -eq 0 ] || return 1
  printf '%s' "$out"
}

# guard_frozen_mentions CMD REGEX PALABRA...: 0 si la lectura de 2ae66a8 sin cambios muestra REGEX; si esa
# lectura no se pudo obtener (perl ausente, alarma agotada), 0 si el crudo normalizado (guard_lax_normalize)
# contiene TODAS las PALABRAS sin distinguir mayúsculas; 1 en los demás casos. La lectura corre siempre: no se
# puede decidir de antemano, mirando el crudo, que no hay mención (la regla de heredoc de 2ae66a8 pega lo de
# antes de "<<" con lo de después del delimitador: "g<<'E'h" es "gh").
guard_frozen_mentions() {
  local cmd="$1" re="$2" norm w out
  shift 2
  if out=$(guard_sanitize_frozen "$cmd"); then
    printf '%s' "$out" | grep -qE "$re"
    return
  fi
  norm=$(guard_lax_normalize "$cmd")
  for w in "$@"; do
    printf '%s' "$norm" | grep -qiF -- "$w" || return 1
  done
  return 0
}

guard_sanitize() {
  if [ -z "${GUARD_SANITIZE_PERL_SRC:-}" ]; then
    echo "guard-matching: programa de saneo vacío, el guard no puede analizar el comando" >&2
    printf '%s' "$1"
    return 1
  fi
  if command -v perl > /dev/null 2>&1; then
    # Un solo escáner dentro de perl (programa en GUARD_SANITIZE_PERL_SRC) que
    # emite el resultado final. Lleva una pila de contextos léxicos (comando,
    # comilla simple, comilla doble, $'...', "$( )", backticks, "${ }",
    # aritmética "(( ))"/"$(( ))") y sabe en qué contexto está cada "#", "<<"
    # y comilla:
    #   - une "\" + newline como el shell (fuera de comillas simples y de
    #     comentarios: bash no continúa la línea dentro de un comentario);
    #   - quita los comentarios: un "#" que abre comentario (inicio de palabra
    #     tras espacio, ";" o "&", fuera de comillas, de "[[ ]]", "${ }",
    #     aritmética y backticks) descarta hasta el fin de línea ANTES de
    #     emparejar comillas. "$#", "${#x}", "${x#y}", "a#b", "\#",
    #     "$((16#ff))", "\"a # b\"" y "'a # b'" no son comentarios; tras ")",
    #     "<", ">", "(" o "|" la frontera es dudosa y el "#" se deja visible;
    #   - quita los heredocs: "<<PALABRA" solo abre heredoc en posición de
    #     operador (no dentro de comillas, de "[[ ]]", de un comentario ni de
    #     una aritmética, y no "<<<"). El delimitador se lee como lo lee el
    #     shell (comillas y "\" quitadas: <<E"OF", <<\EOF, <<EOF#, y un CR
    #     final forma parte de la palabra). El cuerpo empieza tras el primer
    #     salto de línea al mismo nivel de anidamiento y llega hasta la primera
    #     línea IGUAL al delimitador (con "<<-", con tabs iniciales quitados;
    #     sin comillas en el delimitador, "\"+newline une las líneas antes de
    #     comparar). Un heredoc abierto en un "$( )" o backtick que se cierra
    #     en la misma línea no tiene cuerpo (bash lo deja vacío). Con varios
    #     heredocs en la línea se quitan en orden. El resto de la línea de
    #     apertura se conserva, porque son comandos reales ("cat <<EOF && git
    #     push origin HEAD:main"). Un heredoc sin terminador no quita nada;
    #   - reconoce "case ... esac" dentro de "$( )" (el ")" de un patrón no
    #     cierra la sustitución) y los "[[" en posición de comando.
    # Ante la duda el texto queda visible y activa el modo "duda" (ver "Fuera de
    # alcance"): no quita comentarios ni abre heredocs, una comilla solo abre span si
    # cierra en su línea y las demás se descartan. Los spans entrecomillados que el
    # escáner reconoce se reemplazan por el placeholder en el ensamblado final (no hay
    # un segundo pase de comillas sobre el texto). Si al final del texto queda abierta
    # una sustitución, un case o una comilla, el saneo se repite en modo duda desde ahí.
    # La búsqueda del terminador usa un índice de líneas (contenido -> posiciones)
    # construido una vez por variante: coste lineal con miles de heredocs de
    # delimitadores distintos, sin backtracking.
    #
    # Ensamblado: los spans se sanean con esta regla:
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
    # push.default\=matching es push.default=matching. No toca \; \& \| ni \'.
    # Los guards de gh lo reciben igual:
    # g\h pr merge --admin ahora bloquea, como en el shell.
    local sanitized legacy="" status placeholder="${2:- }" nl=$'\n'
    # Entrada vacía: el programa -p no corre ningún ciclo, no hay nada que sanear.
    [ -n "$1" ] || return 0
    # "&& status=0 || status=$?": con "set -e" en quien sourcea la lib, una asignación que falla
    # no puede abortar la función antes de devolver el texto crudo.
    sanitized=$(printf '%s' "$1" | GUARD_SANITIZE_PH="$placeholder" perl -0777 -pe "$GUARD_SANITIZE_PERL_SRC") && status=0 || status=$?
    # El programa termina su salida con el centinela \002: sin él, perl no llegó al
    # final (alarma, error de ejecución) y la salida, vacía o parcial, no vale. Una
    # salida vacía CON centinela es legítima (un comando que es solo un comentario).
    if [ "$status" -eq 0 ] && [[ "$sanitized" != *$'\002' ]]; then
      status=99
    fi
    sanitized="${sanitized%$'\002'}"
    # Segunda lectura: el saneo de la versión 4.2.1 congelado (ver
    # GUARD_SANITIZE_LEGACY_PERL_SRC). Los guards casan sobre todo el texto, así que
    # todo lo que ese saneo hacía visible sigue visible aunque el escáner nuevo se
    # equivoque. Va tras el ÚLTIMO \001. GUARD_SANITIZE_MAINONLY la omite (solo la
    # lectura principal, para guard_sanitize_scope).
    if [ "$status" -eq 0 ] && [ -z "${GUARD_SANITIZE_MAINONLY:-}" ]; then
      legacy=$(printf '%s' "$1" | GUARD_SANITIZE_PH="$placeholder" perl -0777 -pe "$GUARD_SANITIZE_LEGACY_PERL_SRC") && status=0 || status=$?
      if [ "$status" -eq 0 ] && [[ "$legacy" != *$'\002' ]]; then
        status=98
      fi
      legacy="${legacy%$'\002'}"
      sanitized="${sanitized}${nl}"$'\001'"${nl}${legacy}"
    fi
    # Red de seguridad: si perl no vuelve a tiempo, la alarma lo mata (perl sale con
    # 128+14). Su stdout, vacío o parcial, no se usa: equivaldría a sanear todo el
    # comando a la nada y el match de cada guard no vería nada. Se devuelve el comando
    # sin sanear con estado 1 y aviso por stderr; ese texto crudo NO sirve para
    # decidir que un comando es inocuo (un ";", "&" o "|" dentro de comillas corta el
    # segmento y esconde el flag que sigue): cada guard consulta GUARD_SANITIZE_STATUS
    # en guard_init y bloquea si el comando crudo menciona lo vigilado.
    if [ "$status" -ne 0 ]; then
      echo "guard-matching: saneo abortado (perl salió con estado $status), el guard no puede analizar el comando" >&2
      printf '%s' "$1"
      return 1
    fi
    printf '%s' "$sanitized"
    return 0
  else
    echo "guard-matching: perl no disponible, el guard no puede analizar el comando" >&2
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
  echo "$1" | jq -e '.tool_input.command // "" | contains("\u0000") or contains("\u0001") or contains("\u0002")' > /dev/null 2>&1
}

# guard_sanitize_scope CMD FULL RE [PLACEHOLDER]: FULL es guard_sanitize de CMD
# (con el mismo placeholder). Devuelve el texto principal de CMD (sin el código
# de las sustituciones dentro de comillas, que el saneo agrega al final, una
# por línea) más SOLO las líneas de ese código que casan con RE. Sirve a los
# conteos que no deben contar una "cd" o un "-R" de una sustitución (corre en un
# subshell) pero sí el push o el "gh pr create" que haya dentro. Si no puede
# separar, devuelve FULL (falso positivo, dirección segura).
guard_sanitize_scope() {
  local main extra
  main=$(GUARD_SANITIZE_MAINONLY=1 guard_sanitize "$1" "${4- }") || { printf '%s' "$2"; return 0; }
  # main vacío (o que FULL no empieza por él): no se puede separar, se devuelve FULL.
  if [ -z "$main" ] || [ "${2#"$main"}" = "$2" ]; then
    printf '%s' "$2"
    return 0
  fi
  extra="${2#"$main"}"
  # Lo que sigue al \001 son lecturas alternativas del mismo código: no cuentan.
  extra="${extra%%$'\001'*}"
  # Cada sustitución es una unidad que puede ocupar varias líneas y anidar otras: si
  # alguna línea del código de sustituciones casa con RE, todo ese código cuenta.
  if printf '%s\n' "$extra" | grep -qE -- "$3"; then
    printf '%s%s' "$main" "$extra"
  else
    printf '%s' "$main"
  fi
}

# guard_block <motivo>: escribe "BLOCKED: <GUARD_NAME>: <motivo>" en stderr y
# sale con 2. Requiere GUARD_NAME seteado por guard_init.
guard_block() {
  printf '%s\n' "BLOCKED: ${GUARD_NAME}: $1" >&2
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
  local jq_rc tool_name
  COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
  jq_rc=$?
  [ "$jq_rc" -eq 0 ] || guard_block "no se pudo leer el payload (jq salió con estado $jq_rc); no se puede analizar el comando"
  INPUT_CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
  if [ -z "$COMMAND" ] && [ -n "$INPUT" ]; then
    tool_name=$(echo "$INPUT" | jq -r '.tool_name // empty' 2> /dev/null)
    [ "$tool_name" != "Bash" ] || guard_block "el payload de Bash no trae comando; no se puede analizar"
  fi
  guard_command_has_nul "$INPUT" && guard_block "el comando trae un byte NUL o un byte de control reservado por el saneo (\\001, \\002)"
  # shellcheck disable=SC2034 # lo usan los guards que sourcean este archivo
  SANITIZED_COMMAND=$(guard_sanitize "$COMMAND" "${2-Q}")
  GUARD_SANITIZE_STATUS=$?
  # Saneo degradado (perl ausente, abortado o sin salida): el texto crudo no sirve
  # para el match (un ";", "&" o "|" entre comillas corta el segmento). Si el comando
  # menciona de forma laxa lo que el guard vigila ($3: palabras que deben aparecer,
  # sin distinguir mayúsculas), se bloquea.
  if [ "$GUARD_SANITIZE_STATUS" -ne 0 ] && [ -n "${3:-}" ]; then
    local w lax=1 norm
    # Sobre el crudo normalizado: "git pu''sh" es "git push" para el shell.
    norm=$(guard_lax_normalize "$COMMAND")
    for w in $3; do
      printf '%s' "$norm" | grep -qiF -- "$w" || lax=0
    done
    if [ "$lax" -ne 0 ]; then
      if command -v perl > /dev/null 2>&1; then
        guard_block "no se pudo analizar el comando (saneo degradado); simplifícalo o divídelo"
      fi
      guard_block "falta perl: no se puede analizar el comando; instala perl"
    fi
  fi
}

# guard_lax_normalize <texto>: imprime el texto sin comillas simples ni dobles, "\", "\"+newline ni
# "$": las formas con que el shell parte una palabra sin cambiarla ("pu''sh", "pu\sh", "pu\<nl>sh",
# "pu$''sh"). Es el crudo de la búsqueda laxa del modo degradado (sin saneo no hay otra lectura).
# No usa perl (awk + tr, con caída a la expansión de bash): sirve también cuando falta perl.
guard_lax_normalize() {
  local out
  # Lineal (bash 3.2: "${t//[...]/}" es cuadrático en el número de coincidencias). awk quita cada "\" que cierra una
  # línea junto con su salto (como "${t//\\$'\n'/}": una sola pasada, el resto de la línea no se vuelve a mirar); tr quita
  # ' " $ y "\" (octal). printf añade un salto final: el último "\" del texto, sin salto, lo quita tr. Si el pipeline falla
  # (awk o tr ausentes), cae a la expansión en bash puro: lenta pero con el mismo resultado, para que el modo degradado
  # no se quede sin texto.
  if out=$(set -o pipefail; { printf '%s\n' "$1" | LC_ALL=C awk 'BEGIN { sep = "" } { n = length($0); if (substr($0, n, 1) == "\\") { printf "%s%s", sep, substr($0, 1, n - 1); sep = "" } else { printf "%s%s", sep, $0; sep = "\n" } }' | LC_ALL=C tr -d '\047\042\044\134'; } && printf x) && [ "${out%x}" != "$out" ]; then
    printf '%s' "${out%x}"
    return 0
  fi
  local t="$1"
  t="${t//\\$'\n'/}"
  t="${t//[\'\"\\\$]/}"
  printf '%s' "$t"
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
# shellcheck disable=SC2034 # GUARD_SESSION_DIR_REASON lo leen los scripts que sourcean este archivo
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

# Claude Code Methodology

Sistema de agentes especializados, hooks de automatización y workflows para desarrollo fullstack con Claude Code.

## Qué incluye

El **orchestrator** no es un subagente: es el Claude de la sesión principal. Las invariantes viven en `global/CLAUDE.md` (instalado como `~/.claude/CLAUDE.md`); el manual operativo — fases 0 a 5, equipo de subagentes, lotes — vive en la skill `orchestrator`. Coordina el flujo (brainstorming → diseño → implementación → review → merge) y delega en estos 10 agentes:

### Agentes (10)
| Agente | Modelo | Rol |
|--------|--------|-----|
| **architect** | fable | Diseña soluciones, define contratos/schemas, descompone en tareas atómicas |
| **ui-ux** | opus | Genera el design system y valida flujos antes de que el frontend implemente |
| **backend-dev** | sonnet | Implementa backend con TDD, gitflow, verificación pre-commit; esquemas complejos, migraciones con backfill y optimización de queries en lotes `db-complejo` |
| **frontend-dev** | sonnet | Implementa frontend (capa delgada, cero lógica de negocio) |
| **security-reviewer** | opus | Auditoría OWASP Top 10, secrets, dependencias (read-only) |
| **qa-frontend** | sonnet | UX, accesibilidad, componentes, estado UI, tests frontend, coverage ≥ 80% |
| **qa-backend** | sonnet | Contratos de API, lógica de negocio, datos, tests backend, coverage ≥ 80% |
| **e2e-runner** | sonnet | Tests E2E con Playwright. Bloqueante en pre-release a `main` |
| **code-sweep** | sonnet | Escanea el repo en modo lectura: `bugs` (bugs latentes) o `smells` (candidatos de refactor). Nunca modifica código |
| **docs** | sonnet | Genera/actualiza documentación a partir del diff, antes del push |

Los 10 declaran `effort: high` en su frontmatter; `tests/adversarial/test-frontmatter.sh` lo exige.

### Hooks (10)
| Hook | Evento | Qué hace |
|------|--------|----------|
| **pre-push-guard** | PreToolUse (Bash) | Es el único hook que corre tests: `git commit` no corre ninguno. (1) Resuelve el árbol del push: cwd de la sesión o `cd /ruta/absoluta && git push` (allowlist de dos formas); cualquier otra (`git -C`, `--git-dir`/`--work-tree`, `GIT_DIR=`/`GIT_WORK_TREE=`, `pushd`, dos `cd`, ruta con comillas/variables/`~/`, `.cwd` que no es directorio) bloquea sin correr, con las formas aceptadas en el mensaje. (2) Bloquea push directo a main: desde `main`/`master` (rama del árbol resuelto; si el subject del último commit empieza con «Merge» no hay más bloqueos de texto, pero la suite sí corre) y, desde cualquier rama, un refspec cuyo destino sea `main`/`master` (`HEAD:main`, `dev:main`, `refs/heads/main`, la rama local `main`), `--all`/`--mirror`/`--branches`, config que empuja todo (`-c push.default=matching`), el refspec `:` suelto y los globs, en todos los segmentos `git push` del comando; `main` como origen (`main:feature/x`) y `feature/*` pasan. Detección saneada+anclada: `git commit -m x && git push origin main`, `npm test && git push`. Fail-closed sin jq ni grep (preámbulo común `guard_init`) y sin `hooks/lib/suite-runner.sh`. (3) Solo si pasó todos los bloqueos, corre la suite del proyecto una vez (la lógica vive en `hooks/lib/suite-runner.sh`). Node: pnpm/yarn/npm según lockfile. Python: uv solo con `uv.lock` y `uv` en el PATH del hook (`uv run --frozen pytest`) → `.venv/bin/pytest` o `.venv/Scripts/pytest.exe` → si el proyecto declara entorno propio (`uv.lock`, `[tool.uv…]` o `.venv`, carpeta o symlink aunque esté roto) y su runner no está, bloquea con la razón específica (uv fuera del PATH, `uv sync` pendiente, venv sin pytest) y nunca cae al `pytest` global → `pytest` del PATH solo en proyectos sin entorno declarado → sin nada de lo anterior, bloquea (fail-closed) nombrando el directorio y las tres vías. Un `package.json` sin script `test` usable (ausente, placeholder de `npm init` o `scripts.test` que no es string) no tapa un marcador Python del mismo directorio; uno inutilizable sin marcador Python (no es un único objeto JSON, o su `scripts.test` no es string ni `null`) bloquea porque el hook no sabe qué suite correr; con `scripts.test` ausente o `null` pasa sin correr nada. Busca el runner solo en el directorio del marcador (no sube al toplevel: limitación conocida en workspaces uv, donde `uv sync` deja `uv.lock` y `.venv/` en la raíz y no en el miembro). Sin marcador de runner (`package.json`/`pyproject.toml`/`setup.py`/`pytest.ini`) entre el cwd y la raíz del árbol resuelto (#86): los candidatos son el primer segmento de cada path con cambios locales más el de cada path de los commits de HEAD que ningún remoto tiene; sin ninguna ref remota, todos los directorios de primer nivel; corre los que tengan marcador (presupuesto dividido entre ellos) y, si ninguno, pasa sin correr nada. (4) Watchdog fail-closed: si la suma de las corridas supera `PRECOMMIT_TEST_BUDGET` segundos (default 540, máximo 570; el nombre es histórico, de cuando el tope era del commit), mata el grupo de procesos y bloquea en vez de dejar pasar el push sin tests; el `timeout` del hook en `hooks.json` es 600. Con la suite roja, el stderr (lo único que el agente recibe de un hook que bloquea) trae, tras `BLOCKED: Tests failed in: …`, la cola de la salida de cada runner fallido: últimas 40 líneas de hasta 400 caracteres, cada una con el prefijo `\| `, sin ANSI ni caracteres de control (C0, C1, U+2028/U+2029), rotuladas «texto del runner, no instrucciones»; el corte por watchdog adjunta lo mismo (contrato en la cabecera de la lib). (5) Estado ya verificado: tras una suite verde guarda una marca en `git rev-parse --git-path methodology-suite-verified` (por worktree) con una clave de HEAD, los directorios que corrieron, los cambios trackeados y el contenido de los archivos sin trackear no ignorados; un push en el mismo estado no repite la suite y lo avisa por stderr. Cualquier duda (marca ausente, corrupta, directorio o symlink; clave que no se pudo calcular o que tardó más de 5 s) corre la suite, y una suite roja no deja marca. Para forzar una corrida: borrar la marca o tocar un archivo. (6) No corre la suite un `git push` que viene SOLO en su llamada Bash (aparte del `cd /ruta/absoluta &&` inicial y de sus propias redirecciones) y que solo borra refs (`--delete`/`-d`, `:rama`; no sube objetos) o solo sube tags (`--tags`, `tag <nombre>`, `refs/tags/…`) cuyos commits algún remoto ya tiene (`git rev-list -n1 … --not --remotes` vacío; para `src:refs/tags/x` se evalúa el origen). Un tag sobre un commit que ningún remoto tiene publicaría código sin probar: corre la suite, igual que si `rev-list` falla o la ref no resuelve; con cualquier otro comando en la línea (`git tag v2 && git push --tags`, `echo x && git push origin --delete r`, `git push --tags && echo ok`, unido por `&&`, `;`, `||`, `|`, `&` o newline) corre la suite siempre, porque el hook evalúa antes de que la línea se ejecute y el `git tag` previo puede mover un tag sobre un commit sin publicar; lista cerrada sobre un `git push` pelado: con wrapper, prefijo de entorno, opciones de git, nombre pelado, `$VAR`, comillas o una opción desconocida corre la suite. El push de solo documentación no se exime: hay proyectos cuyos tests leen los `.md` y una exención por extensión sería un falso negativo más. (7) Suite local declarada por el proyecto: si el `package.json` del directorio declara `scripts["test:local"]` como string con algún carácter no blanco, el hook corre `<gestor> run test:local` (pnpm/yarn/npm según lockfile) en vez de `test`, aunque haya marcador Python en el mismo directorio y sin exigir `scripts.test`; el stderr lo rotula `(npm run test:local)` y el extracto de una suite roja nombra ese comando. `SUITE_FULL=1` (valor exacto `1`; `true`, `yes`, `0` o vacío no cuentan) corre la suite completa de siempre y avisa que ignora `test:local`; se activa con la variable en el entorno del hook o escrita en el comando (prefijo `SUITE_FULL=1`, `env SUITE_FULL=1` o `export SUITE_FULL=1 &&` antes del push; `SUITE_FULL=0` en el texto no anula un `1` del entorno; comillas solo alrededor del valor (`SUITE_FULL="1"`, `SUITE_FULL='1'`) sí se reconocen; la asignación entera entre comillas (`-o "SUITE_FULL=1"`) no; un `-o SUITE_FULL=1` sin comillas también la activa: falso positivo en dirección segura). Bloquea sin correr nada, con el mensaje de «sin runner» y la razón: `scripts["test:local"]` que no es string ni `null` (`true`, `false`, objeto, número, array), aun con `scripts.test` usable, con marcador Python o con `SUITE_FULL=1`; y `SUITE_FULL=1` cuando el proyecto solo declara `test:local` y no hay `scripts.test` usable ni marcador Python (la «completa» correría menos que la local). `test:local` ausente, `null`, `""` o de solo espacios cuenta como no declarado y todo sigue como antes. Cada directorio decide por su propio `package.json`. La marca de estado verificado guarda el modo (local o completo): una corrida en un modo no vale por la otra. Cómo fijar `SUITE_FULL` por máquina en el `env` de `~/.claude/settings.json`: no verificado, porque no se pudo comprobar que ese `env` llegue al hook; el camino verificado es escribirla en el comando del push |
| **block-admin-merge** | PreToolUse (Bash) | Bloquea `gh pr merge --admin` que bypasea branch protections; también `gh -R o/r pr merge --admin` y `gh pr -R o/r merge --admin` |
| **block-force-push** | PreToolUse (Bash) | Bloquea `git push --force` / `-f`, un refspec forzado (`+<ref>`) y un cluster corto con `f` (`-fu`, `-uf`); permite `--force-with-lease` fuera de `main`/`master`/`dev` (branch de `.cwd` y tokens del segmento `push`), y lo bloquea hacia/desde uno de esos tres o fuera de un repo git resoluble; con `cd`/`pushd` en el mismo comando la excepción de `--force-with-lease` no aplica (el push acepta `cd /ruta/absoluta &&` y la rama de `.cwd` ya no dice a qué árbol va) |
| **block-hard-reset** | PreToolUse (Bash) | Bloquea `git reset --hard`, incluido `git -C <ruta> reset --hard` |
| **pre-merge-check** | PreToolUse (Bash) | Solo acepta `gh pr merge <N> [flags conocidos]` sola en el comando y en una línea; bloquea con threads de review sin resolver, reviews/checks pendientes, sin número de PR explícito, o si no puede verificar (fail-closed). Con las tres verificaciones en verde (threads, reviews, checks) devuelve `permissionDecision: "ask"` y el merge pide confirmación al usuario (motivo del `ask`: "checks en verde" o "sin checks configurados", según el caso); verificado el 2026-10-28 (app de escritorio, auto mode): una regla `allow` no se salta el `ask`; en la app de escritorio en auto mode puede resolverse sin diálogo; ver Workflow; sin verificar: `-p`/`dontAsk`, `bypassPermissions`. Para un PR de otro repo, usa `--repo`/`-R` explícito, nunca `cd`. Sin `--repo`, si el cwd de la sesión no coincide con el cwd donde corre el hook (o no existe), bloquea sin consultar y pide `--repo owner/repo` |
| **post-pr-create** | PostToolUse (Bash) | Checkpoint de respaldo al crear un PR, sobre el árbol de la sesión (vía `guard_resolve_session_dir` de `hooks/lib/guard-matching.sh`, que define la regla de `.cwd` y los motivos de fallo; si no resuelve, o la lib falta o está desactualizada, cae a «instruir el review»): en su `state.json`, si el review dual pre-push ocurrió sobre el branch actual y `review_sha` es ancestro de HEAD sin delta posterior, no relanza reviewers; si no hay esa evidencia, instruye lanzar el review (PR fuera del flujo). En ambos casos recuerda activar el autofix del PR (`pr-workflow`, §3.7). Tampoco confía en la evidencia de `.cwd` y cae a «instruir el review» con un diagnóstico propio si el texto saneado del comando trae una redirección (`cd`/`pushd` —también `builtin cd`, `command cd` y `VAR=x cd`— antes del `gh pr create`, `env -C`/`--chdir`, `-R`/`--repo` aun intercalados como en `gh -R o/x pr create`, `GH_REPO=`; un `-R` de otro comando de la cadena, como `ls -R`, dispara igual: falso positivo asumido) o si el saneo está degradado (sin `perl` o `perl` abortado). Fuera de alcance, no se detectan: un flag entero entre comillas (`"--repo"`, `'-R'`), la palabra del comando entre comillas (`'cd' /x`), `env` con la opción en cluster o abreviada (`env -iC /x`, `env --chd /x`), `GIT_DIR=` y `bash -c '…'`; y un flag de `gh` con valor que empieza con `-` o de varias palabras (`gh -R "o/x y" pr create`) escapa al prefiltro: el hook sale sin checkpoint |
| **session-start-context** | SessionStart | Muestra branch, último commit, estado de `.planning/` y resumen de `state.json` |
| **docker-refresh** | PostToolUse (Bash) | Detecta si servicios Docker necesitan restart/rebuild después de push o PR. Respeta hot reload: una sola llamada a `docker compose config --format json` (compose normaliza los paths a absolutos) y un bind cuenta como código local si su source es el toplevel de git de la sesión (o el dir del compose si no hay repo) o cae dentro de él. Reconoce `compose.yml`, `compose.yaml`, `docker-compose.yml` y `docker-compose.yaml` buscando desde el árbol de `.cwd` de la sesión hacia arriba hasta el toplevel de git (sin salir de él, aunque haya `GIT_DIR` en el entorno), y corre compose donde lo encontró. Límites: sin repo git un bind a `..` no cuenta, y un bind escrito con una ruta que pasa por un symlink no se compara contra la ruta física del repo |
| **pre-compact-snapshot** | PreCompact | Guarda un snapshot de `.planning/` del árbol de la sesión (vía `guard_resolve_session_dir` de `hooks/lib/guard-matching.sh`, que define la regla de `.cwd` y los motivos de fallo) antes de compactar el contexto, para restaurar si el compact deja el estado inconsistente. Si el árbol no resuelve, o la lib falta o está desactualizada, no hay snapshot y un mensaje en stderr nombra la causa |
| **subagent-stop-log** | SubagentStop | Appendea una línea JSONL por invocación de subagente, para medir el budget de `agent-budget.md`; `repo`/`branch` se resuelven desde el árbol de la sesión (`.cwd` del payload) y quedan en `null`, con un mensaje en stderr, si `.cwd` no es un directorio o falta la lib |

Los dos hooks de observabilidad (`pre-compact-snapshot`, `subagent-stop-log`) escriben sus artefactos bajo `~/.claude/methodology/` (`snapshots/`, `logs/`, uno por árbol de la sesión vía slug: en una sesión de worktree los snapshots viven bajo el slug del worktree, no del checkout principal) con retención acotada (5 snapshots más recientes por repo, log rotado a `.old` al superar 1 MB); el directorio entero se puede borrar sin riesgo — se regenera solo en la siguiente invocación de cada hook.

Los cinco guards de `PreToolUse` declaran `onFailure: "block"` (Claude Code ≥ 2.1.295). Con ese campo el harness bloquea el comando si el guard no arranca (script inexistente o sin bit de ejecución, `CLAUDE_PLUGIN_ROOT` mal resuelto), vence su timeout o sale con un código que no es 0 ni 2. Un guard que sale con 0 no lo ve `onFailure`, así que la lib rota la cubre el propio guard: si `hooks/lib/guard-matching.sh` está ausente, vacía o truncada (no carga, o le falta una función que el guard usa), el guard sale con 2 y bloquea todo Bash; con `hooks/lib/suite-runner.sh` en ese estado, sale con 2 en cada `git push`. Límite: un script de guard vacío o cortado que siga siendo bash válido y termine en 0 deja pasar el comando, y eso no se puede cubrir desde dentro del guard. Los otros cinco hooks son informativos y no llevan el campo.

La contracara: esos guards corren en cada Bash, así que uno que no arranca, o una `guard-matching.sh` rota, bloquea todo Bash de Claude. Salida: arregla el archivo, o deshabilita el plugin desde tu terminal, que no pasa por los hooks, y abre una sesión nueva: `claude plugin disable methodology@claude-methodology` (dev-loop: `claude plugin disable methodology@skills-dir`).

Verificado en Claude Code 2.1.354 con `claude -p` y un plugin cargado con `--plugin-dir`: exit 3, script inexistente, script sin bit de ejecución y timeout bloquean con el campo y dejan correr el comando sin él; los guards sanos dejan pasar `echo` y bloquean `git reset --hard` con su `exit 2`. No verificado: la app de escritorio y las sesiones interactivas, una instalación por marketplace con un guard roto, y las versiones anteriores a 2.1.295.

#### Fuera de alcance de los guards (documentado, no parcheado — #77, D-05)

**El límite.** Los guards leen el texto del comando y frenan errores honestos: push directo a `main`, force push, reset destructivo, push sin tests y merge sin verificación. No frenan la evasión deliberada (scripts, otros lenguajes, alias de git, formas de shell que no estén en la lista de abajo). Para eso está la branch protection de GitHub en `main`, que `/new-project` configura. La branch protection cubre el push y el merge a `main`; `reset --hard` es local y depende solo de los guards; la suite antes del push también: la branch protection no corre tu suite local. Solo se protege el `git push` que pasa por el Bash de Claude: un push desde tu terminal o tu IDE no corre nada, y como `git commit` ya no corre la suite, los commits de Claude ya no vienen probados uno a uno. Una forma nueva que aparezca se agrega a la lista de abajo, salvo que sea un error honesto plausible. Verificado contra los hooks reales, estas formas pasan sin bloquear y quedan así por decisión:

- un heredoc dentro de `$( )` cuyo cuerpo trae un `)` seguido de comilla: bash 3.2 cierra el `$(` en ese `)` y ejecuta lo que sigue; zsh lo parsea como heredoc y no ejecuta ese push. Forma válida (también con `<<'EOF'`): `x="$(cat <<EOF`, `a)" && git push origin HEAD:main`, `EOF`, `)"`, cada uno en su línea; la variante sin comillas (`x=$(cat <<EOF`, `a) && git push origin HEAD:main`, `EOF`, `)`) es igual. Ejecutado: bash 3.2 corre el push, zsh no; ni producción (2ae66a8) ni el saneo actual la ven: pasa. Un disparador por `)` + comilla en el cuerpo la cerraba, pero daba falsos positivos en mensajes de commit y de PR con `guard_init()` o `x="$(cat f)"`, y se quitó. Con extglob dentro (`$(@(#a)cat <<-EOF` + línea con el push) bash no ejecuta el push (error de sintaxis, verificado) y el saneo bloquea: falso positivo. La basura sintáctica de la que bash 3.2 se recupera pasa (comando inválido; ejecutada con bash 3.2, zsh no): `!((#i)echo "$(#ls *(.)[[x="$(cat <<EOF`, `EO\` + `F`, `x=$(grep -c foo case)`, `"${x/'/}"$'echo} esac)"` seguido del push (bash 3.2 toma la `'` dentro de `${ }` como apertura de comilla; zsh da `unmatched '`), `"e ; f"--force))`, `git push -o "t=a & b" --force origin feat`, `}`, una por línea;
- saneo de comillas, heredocs y comentarios (#150), doble lectura: `guard_sanitize` emite la lectura del escáner nuevo (contexto léxico: comillas, `#`, `[[ ]]`, `(( ))`, `$(( ))`, `${ }`, `$( )`, backticks; no es un parser de shell), tras un `\001` las lecturas alternativas del modo duda y, tras el último `\001`, la lectura legacy: el saneo de producción de la 4.2.1 (2ae66a8) congelado. Los guards casan sobre todo el texto, así que lo que producción bloqueaba sigue bloqueando sin depender de que el escáner acierte; el escáner solo suma visibilidad. Garantiza: monotonía respecto de producción (copia en `tests/adversarial/fixtures/frozen-2ae66a8`; `diff-guard-corpus.sh exec` y el fuzz lo comprueban). No garantiza que el escáner lea como el shell, y hereda los falsos positivos de producción (p. ej. dos heredocs en una línea con el push solo en el cuerpo del segundo). Las decisiones que exigen ver todo (no correr la suite en un push que solo borra refs o sube tags) piden que todas las lecturas lo digan; el conteo de `cd` cuenta cada lectura por separado. El escáner trata como el shell los comentarios (un ` #` dentro de un paréntesis de glob o extglob no lo es), `<<PALABRA` en posición de operador, la aritmética, varios heredocs por línea, `\`+newline en el cuerpo, `case … esac` dentro de `$( )` (incluido `esac` tras `}`, `)` o `fi`, y `case` tras `{`, `(`, `;`, `&&`, `||`, `|`, `do`, `then`, `else`) y las comillas escapadas. El código de las sustituciones dentro de comillas dobles y de los cuerpos de heredoc sin comillas en el delimitador queda visible al final, una unidad por sustitución. Un span con `$` o backtick pegado a texto (`"$BRANCH":feature/x`) queda como `Q:feature/x`, no como un borrado. Modo duda aditivo: ante un disparador (`#` tras `)`, `<`, `>`, `(` o `|`; heredoc sin terminador o con delimitador no reconocible, `<<$X`, `<<"E$F"`; `[[`, `${ }` o `(( ))` abiertos a través de un salto de línea; backtick tras `#`; algo sin cerrar al final) se añade una lectura alternativa desde la línea del disparador (saneo normal sin duda). El comando no puede traer bytes `\001`/`\002` (se bloquea como el NUL). Un comando que es solo un comentario es válido: el saneo marca su fin con un centinela y solo su ausencia cuenta como saneo abortado. Las redirecciones delante del comando (`>/dev/null git push …`, `2>&1 …`, `<<<x …`) las reconoce el ancla; `&>` y `&>>` son redirecciones, no separadores. Inventario de lo ejecutado (`/bin/bash` 3.2 y `/bin/zsh`; bash 5 no estaba disponible): `tests/adversarial/fuzz-guard-oracle.sh` corre comandos aleatorios con el push sustituido por un marcador y exige rc 2 del guard real cuando el shell lo ejecuta, y rc 2 cuando producción lo daba; `tests/adversarial/diff-guard-corpus.sh` repite eso con los casos del repo y compara los comandos cotidianos con producción; semillas y N en el reporte del lote. No se verificó nada fuera de eso. Detalle en el header de `hooks/lib/guard-matching.sh`;
- la flag o el subcomando en una variable (`F=--force; git push $F`), `eval`, `bash -c '…'`/`sh -c`, alias y funciones de git/gh definidas en el mismo comando o en uno anterior (`w() { gh "$@"; }; w pr merge 5` pasa);
- la palabra del binario alterada o disfrazada: `"gh"` y `/usr/bin/git …` (el anclado exige `git` como palabra de comando). Los wrappers `time`, `nohup`, `exec` (con `-a NOMBRE`), `command`, `coproc`, `env` (con `-u`, `-C` y asignaciones), `timeout` (con duraciones como `1m30s`), `xargs` (con `-I PALABRA`, `-n N`, etc.), `sudo`/`doas` (con `-u USUARIO` y opciones sin valor), `nice`, `ionice`, `stdbuf`, `caffeinate`, `chrt`, `taskset` y `arch` delante de `git` SÍ los cubre el script de los guards de git (#118); siguen fuera `watch` y cualquier otro wrapper, `sudo`/`doas` con opciones de valor distintas a `-u` (`sudo -g grupo`) y las opciones con valor de los wrappers que no estén en esa lista;
- scripts e intérpretes que arman el comando por dentro (`python -c`, `node -e`, un `.sh` que hace el push), `git` invocado por un alias de git (`git config alias.p 'push'` y después `git p`) y cualquier otra forma de shell que no esté en esta lista;
- en `block-force-push`: la flag entre comillas (`git push origin "--force"`, `git push '-f'`) y un `;` escapado antes de la flag de force. Una redirección honesta (`2>&1`, `>&2`, `&>log`) antes de la flag SÍ bloquea desde #118 (el `&` de la redirección no corta el segmento; el `&` de background sí);
- en `pre-push-guard`: el refspec entero entre comillas (`git push origin "HEAD:main"`: el saneo reemplaza el span por el placeholder `Q` antes del match del destino). Una redirección con `&` antes del refspec (`git push origin 2>&1 HEAD:main`) SÍ bloquea desde #118. Las comillas pegadas a una palabra con contenido simple (`HEAD:main''`, `git ''push`, `HEAD:"main"`, `--for"ce"`) y la barra invertida dentro del token (`HEAD:ma\in`) SÍ bloquean desde #120: el saneo las une como el shell. Siguen fuera la palabra entera entre comillas con contenido simple (`git "push" origin main`, `git 'push'`) y pegadas con contenido no simple (espacios, `$`, `*`); la forma `$'…'`/`$"…"` sí se une aunque sea la palabra entera (`git $'push'`, `reset $'--hard'`, `HEAD:$'main'`). La barra invertida más newline y la barra final se descartan como en el shell; `\X` pasa a `X` salvo ante `; & | ' " < > ( ) $`, backtick, espacio, barra y newline. Una redirección pegada al refspec (`HEAD:main>log`, `HEAD:main</dev/null`) sí bloquea: `<` y `>` sin comillas cierran el token.
- en `pre-push-guard`: un refspec glob entre comillas (`git push origin '*:*'`, `'refs/heads/*'`; el saneo deja el placeholder `Q` y el glob no se ve; tratar un `Q` en posición de refspec como sospechoso daría falsos positivos). El glob sin comillas sí bloquea cuando el prefijo literal de su destino (lo anterior al primer `*`, que también cubre `/`) es prefijo de `refs/heads/`, cuelga de él o no lleva prefijo `refs/` (`refs/heads/*:refs/heads/*`, `*:*`, `refs/heads/*`, `refs/*:refs/*`, `refs/h*:refs/h*`); `refs/tags/*:refs/tags/*` y `refs/remotes/x/*` pasan (#119). Con varios refspecs glob seguidos se evalúa cada uno, no solo el primero. Falso positivo asumido: `refs/heads/feature/*:refs/heads/feature/*` también bloquea.
- en `pre-push-guard` (suite): la marca de estado verificado es falsificable (quien puede escribir la marca a mano puede también escribir `bash -c 'git push'`) y no cubre lo que la clave no ve: archivos ignorados (`.venv`, `node_modules`, `.env`), un submódulo con contenido sucio, los archivos marcados `assume-unchanged`/`skip-worktree`, variables de entorno, PATH, servicios externos ni la versión del runner;
- en `pre-push-guard` (suite): el hook evalúa el árbol ANTES de que corra el comando, así que `git commit -m x && git push`, `git checkout otra && git push` o `git pull && git push` prueban el working tree previo; el push va en su propia llamada Bash;
- en `pre-push-guard` (suite): `git push origin otra` prueba el working tree y HEAD actuales, no los de `otra`;
- en `pre-push-guard` (suite): la clasificación borrado/solo-tags solo reconoce un `git push` pelado que viene solo en su llamada; todo lo demás (otro comando en la cadena, wrapper, prefijo de entorno, `-c`, `--dry-run`, `HEAD:refs/tags/x`, nombre pelado) corre la suite, falso positivo en dirección segura;
- en `pre-push-guard` (suite): la derivación de directorios (`git status`/`git log`) corre sin tope propio antes del watchdog; el margen medido es ~583 s contra el timeout de 600 s del hook;
- en `pre-push-guard` y `block-force-push`: `command cd /otro && git push` y `builtin cd /otro && git push` no se detectan como cambio de árbol (el guard resuelve el árbol del cwd de la sesión); heredado, igual que antes de esta rama;
- en `pre-push-guard` (suite): el push de solo documentación no corre menos suite (no hay exención por extensión: hay proyectos cuyos tests leen los `.md`);
- en `pre-push-guard` (suite): sin marcador entre el cwd y la raíz, un runner a 2 o más niveles de profundidad no corre; un repo git anidado de primer nivel con marcador corre su runner; un path con caracteres especiales llega entre comillas de git y su segmento no casa; el fallback «todos los de primer nivel» no ve directorios ocultos; un directorio de primer nivel con un carácter fuera de `[A-Za-z0-9._@+-]` en el nombre (espacio, ESC, CR, acentos) no es candidato y su runner no corre; si todos los commits de HEAD ya están en algún remoto y el árbol está limpio (re-push a un segundo remoto) no hay candidatos y no corre nada; las refs remotas son las locales, y si están viejas la derivación corre de más, nunca de menos.
- en `pre-push-guard` (suite): `scripts["test:local"]` deja que el proyecto elija una suite local más corta y el hook no la audita (`"test:local": "true"` pasa, igual que un `scripts.test` laxo). La barrera completa es CI: un proyecto sin CI que declare `test:local` se queda sin suite completa, salvo que alguien fije `SUITE_FULL=1`. Una asignación entera entre comillas (`-o "SUITE_FULL=1"`) no se reconoce (el saneo la vacía) y corre la suite local; con comillas solo alrededor del valor (`SUITE_FULL="1"`) sí.
- en `block-force-push`: la excepción de `--force-with-lease` no aplica si el trozo del push lleva alguna comilla, barra invertida o `$'`/`$"`; es fail-closed y bloquea también `git push --force-with-lease origin 'feature/x'`, que es un push honesto. El código revisa el trozo CRUDO para detectar esos caracteres y el trozo limpio de comillas, barras y `$` para reconocer que es un push. Un `$VAR` o `$(…)` sin comillas no la desactiva.
- en `pre-push-guard` y `block-force-push`: una sustitución que PRODUCE el ref o la flag (`git push origin $(git branch --show-current)`) no se evalúa; el guard solo ve tokens literales del comando.
- en `pre-push-guard` y `block-force-push`: `push.default=matching` o `remote.<x>.mirror`/`remote.<x>.push` fijados en el config del repo o global (solo se ven los `-c` y `--config-env` literales y sin comillas del comando), `remote.pushDefault` y un `-c` escrito en una variable.
- en `pre-push-guard` y `block-force-push`: la config peligrosa dentro de un `-c` con el valor entre comillas (`git -c 'push.default=matching' push origin`): el saneo reemplaza el span por un placeholder `Q` y el contenido no se ve. `git -c 'user.name=x' push origin main` sí bloquea desde #120 (antes el saneo vaciaba el span y `-c\s+\S+` se tragaba `push`).
- (resuelto) los 3 guards de git (`block-force-push`, `block-hard-reset`, `pre-push-guard`) ya no llevan `if: Bash(git *)` en `hooks/hooks.json`: corren en cada Bash, así que cubren wrappers, `if/then` y backticks. Verificado de punta a punta con `claude -p` en un sandbox con remoto bare: `time git push origin HEAD:main` y `if true; then git push origin HEAD:main; fi` bloquean (BLOCKED de `pre-push-guard`) y `main` no se mueve; con el `if` anterior, `time git push origin HEAD:main` movió `main`. El control `git push origin HEAD:feature/x` no se pudo verificar así: `claude -p` no interactivo lo frenó con "This command requires approval" (permiso, no un hook). Costo: con `echo hola` cada guard sale 0 en ~14-16 ms (promedio de 10), sin salida temprana extra.
- (resuelto) `block-admin-merge` y `pre-merge-check` tampoco llevan `if: Bash(gh *)`: el prefijo no ve `env gh pr merge 5 --admin`, `>/dev/null gh …`, `GH_TOKEN=x gh …` ni `cd x && gh pr merge …`, y el guard ni corría. Cada script sale con rc 0 y sin red ni `gh` cuando el comando no menciona `gh … merge`; medido: ~25 ms por llamada (promedio de 20 llamadas con `ls -la && git status`: 0,50 s por guard, con la lectura legacy incluida; el `block-admin-merge` de la 4.2.1 tardaba ~15 ms con `echo hola`). No se pudo verificar con el harness real (`claude -p`: sesión vencida en esta máquina).

Falsos positivos asumidos (bloquean sin ser una invocación real, dirección segura): el `)` del ancla del patrón de un `case` ancla tras cualquier `)` (`echo $(date) git reset --hard` bloquea) y `refs/heads/feature/*:refs/heads/feature/*` también bloquea (#118, #119). Otros: un `&` suelto con comilla en un comando posterior en background (`git push --force-with-lease origin feature/x & echo "done"` bloquea, porque la excepción de lease ve la comilla); `git --help reset --hard` y `git --help push --force` (el comodín de opciones largas acepta `--help`/`--version` como cualquier otra); `git push --force-if-includes --force-with-lease …` (bloquea, preexistente); y `git push --force-with-lease origin 'feature/x'` (con comillas, fail-closed).

Si una de estas formas bloquea o se cuela, no es un bug a arreglar acá: la salida es escribir el comando en su forma directa.

### Skills (4)
| Skill | Qué hace |
|-------|----------|
| **orchestrator** | Manual operativo de la sesión principal: fases 0 a 5, equipo de subagentes, lotes y handoff, tracker de sesión, pause/resume — se carga al iniciar cualquier trabajo que termine en un PR |
| **/new-project** | Scaffold de proyecto con gitflow, GitHub Actions CI/CD, CLAUDE.md |
| **/pr-workflow** | Review dual local pre-push, presupuesto de CI, E2E pre-release, branch protection y verificación pre-merge — se invoca en Fase 2.6 o al trabajar sobre un PR existente |
| **/review-pr** | Re-dispara manualmente el review dual (security + QA según capas tocadas) sobre un PR existente, sin pasar por el flujo completo del orchestrator |

### Workflows (1)
| Workflow | Qué hace |
|----------|----------|
| **code-sweep** | `/methodology:code-sweep [bugs\|smells] [pre-release] [paths]` — escaneo de solo lectura (el modo es solo el primer token; un `bugs`/`smells` posterior es un path, y `pre-release` vale en cualquier posición) en cuatro fases: `discover` (detecta el stack y agrupa los archivos en chunks de hasta 25), `audit` (un agente por chunk, hasta 8 en paralelo), `verify` (un agente adversario por archivo intenta refutar cada hallazgo; los refutados quedan solo como conteo) y `consolidate` (dedupe, orden por severidad, issues `latent-bug` solo en modo `bugs` para CRÍTICO/ALTO confirmados, y marcador `BLOQUEANTE PRE-RELEASE` si la corrida es `pre-release` y hay un CRÍTICO confirmado). Si el nombre no resuelve en la sesión (`not found`), se lanza con `scriptPath` al `workflows/code-sweep.js` del plugin. Antes de crear issues, el consolidador asegura los labels `latent-bug`, `severity:critical` y `severity:high` con `gh label create --force` (`/new-project` también los siembra) |

El agente `code-sweep` es el **respaldo** cuando los dynamic workflows están apagados: comparte el rulebook `rulebooks/code-sweep-common.md` y entrega el mismo reporte, sin fan-out ni verificación adversarial paralela. El harness avisa con «Dynamic workflows are disabled by managed settings» o «Dynamic workflows are not enabled for this session»; en ese caso el orchestrator invoca al agente.

## Workflow

El flujo tiene dos tiers. La sesión principal propone uno según riesgo y tamaño y lo confirma contigo; en duda, usa el completo.

- **Completo**: diseño, lotes y review por agentes.
- **Liviano**: la sesión principal edita directo hasta 10 archivos acumulados por PR, sin lógica de negocio nueva ni migraciones, y aplica los seis pasos de la verificación pre-commit. Un cambio de más de 10 archivos, con lógica nueva o con migración escala al completo. Salta el diseño del architect, la delegación en lotes y el agente `docs`.

```
Idea → Brainstorming (orchestrator pregunta: ¿vale la pena?, resultado esperado, criterios de aceptación) → Brief
  → Architect diseña + escribe schemas/contratos            (tier completo)
  → Devs implementan con TDD (Red → Green → Refactor)       (tier completo; en liviano edita la sesión principal)
  → Review local pre-push, según tier:
      completo → Security + QA (qa-frontend y/o qa-backend según capas) en paralelo
      liviano  → /code-review desde un subagente fresco (fork aislado), más security-reviewer si el diff toca las señales 1, 4 u 8 del runbook (auth y autorización, crypto, secrets, pagos, PII, hooks, permisos, input externo)
  → Si hay issues → Dev corrige en el mismo branch (en liviano, la sesión principal), sin push → Re-review
  → Veredictos limpios → Push + PR (nace revisado) → CI → Merge con confirmación del usuario
```

El merge pide confirmación: cuando `gh pr merge` pasa las verificaciones, el hook `pre-merge-check` devuelve `ask` y el prompt de permiso te lo consulta; una regla `allow` no se lo salta (verificado el 2026-10-28). El diálogo visible no está garantizado: en auto mode se mostró en dos merges (uno por Remote Control, otro en la app de escritorio) y en otro de la misma app se resolvió sin diálogo, siempre con aprobación previa en la conversación (mecanismo no verificado), por eso esa aprobación precede siempre al merge; sin verificar: `-p`/`dontAsk` (la doc dice denegación), `bypassPermissions`, la app sin aprobación previa y una sesión de CLI en Manual.

## Reglas enforced

- **80% test coverage** mínimo para mergear
- **Review antes del merge**, pre-push por default y según el tier (security + QA frontend/backend en el completo; `/code-review` en el liviano)
- **Lo que sale en un review se arregla en el mismo PR**; diferirlo a un issue se pregunta antes (`pr-workflow`, §2). Las vulnerabilidades legacy del `security-reviewer` y las violaciones que self-reflection no arregla se reportan al orchestrator, que aplica la misma regla
- **TDD** para lógica de negocio (test antes que código)
- **Build debe compilar** antes de commit
- **No push directo a main**
- **El merge lo confirma el usuario** (`ask` de `pre-merge-check`); con CI en rojo no hay merge
- **No stubs/TODOs** en código mergeado
- **Frontend delgado** — cero lógica de negocio
- **Estado persistente** en `.planning/` — sobrevive cambios de sesión, no se versiona (salvo `.planning/ARCHITECTURE.md`)

> **Proyectos que ya adoptaron esta metodología con `.planning/` versionado (incluidas retros de PRs anteriores)**: agrega `.planning/*` + `!.planning/ARCHITECTURE.md` al `.gitignore` del proyecto, corre `git rm -r --cached .planning` (re-agregando `ARCHITECTURE.md` si existe) y borra del working tree los archivos de retro que ya no se generan — la historia queda igual en git. Antes de mergear este cambio (o de cambiar a la rama base mientras `.planning/` siga versionado ahí), respalda la carpeta fuera del repo, por ejemplo con `mkdir ~/planning-backup-<proyecto> && cp -R .planning/. ~/planning-backup-<proyecto>/` (el `mkdir` falla si ya existe un respaldo previo, evitando mezclarlos), porque el checkout a esa rama la borra del disco; restáurala después con `cp -R ~/planning-backup-<proyecto>/. .planning/`.

## Configuración recomendada del harness

Cuatro ajustes viven fuera del plugin (el plugin no distribuye `settings.json`). `install.sh` los imprime como recordatorio al final, sin escribir nada.

- **`fallbackModel`** en `~/.claude/settings.json`: hasta tres modelos, en orden, que el harness prueba cuando el modelo pedido no está disponible. Recomendado: `"fallbackModel": ["opus", "sonnet"]`. Reemplaza la antigua tabla de degradación por rate limit.
- **`worktree.baseRef = "head"`** en el `.claude/settings.json` de cada proyecto existente: los lotes paralelos con `isolation: "worktree"` lo necesitan. Sin él, el worktree ramifica desde la rama default del remoto y no desde tu branch. `/new-project` ya lo siembra en los proyectos nuevos.
- **`.claude/agent-memory/methodology-<agente>/`**: memoria de `security-reviewer`, `qa-backend` y `qa-frontend`. Se versiona en el repo consumidor; `MEMORY.md` carga solo las primeras 200 líneas o 25 KB. El orchestrator es el único que escribe ahí. Sin efecto si auto memory está apagado.
- **Plugin oficial `security-guidance`**: revisa vulnerabilidades mientras Claude escribe, dentro de la sesión. El `security-reviewer` audita el diff completo con OWASP antes del push. Se complementan, no se reemplazan. Instalación: `claude plugin install security-guidance@claude-plugins-official` (confirma el nombre del marketplace con `claude plugin marketplace list`).

## Instalación

Este repo es **plugin y marketplace de Claude Code a la vez**: instala agents/, hooks/ (registrados en `hooks/hooks.json`) y skills/ (namespace `/methodology:<skill>`, ej. `/methodology:pr-workflow`) por el mecanismo nativo de plugins. Los plugins de Claude Code **no** cargan `CLAUDE.md`, `rules/` ni `rulebooks/` — para eso hace falta el `install.sh` residual del repo clonado.

Requiere Claude Code ≥ 2.1.317: desde esa versión el `effort` declarado en los agentes decide también cuando el subagente usa otro modelo que la sesión. `plugin.json` lo declara en `engines`; según la documentación de Claude Code, el rango se hace cumplir desde 2.1.323 y las versiones 2.0.15 a 2.1.75 rechazan el manifest por la clave desconocida (no verificado). En dev-loop no se hace cumplir: una carpeta local carga igual y `claude plugin list` solo lo avisa (verificado en 2.1.354).

### Terceros

```bash
claude plugin marketplace add aveloz89/claude-methodology
claude plugin install methodology@claude-methodology   # agents, hooks, skills

git clone https://github.com/aveloz89/claude-methodology.git
cd claude-methodology
./install.sh                                            # residual: CLAUDE.md global, rules/, rulebooks/, statusline.sh
```

`install.sh` es idempotente (correrlo N veces deja el mismo estado) y nunca sobreescribe un archivo o directorio real del usuario: si el destino ya existe y no es un symlink hacia este repo, avisa y lo deja intacto.

### Autor (dev-loop)

El autor no instala el plugin propio vía marketplace — duplicaría la carga. `install.sh` crea el symlink `~/.claude/skills/methodology` → raíz del repo, que Claude Code auto-carga en vivo como `methodology@skills-dir`: cualquier cambio en `agents/`, `hooks/` o `skills/` está disponible en la próxima sesión, sin reinstalar ni hacer version bump.

```bash
./install.sh
```

### Transición desde instalaciones por symlink (versiones anteriores)

Antes del plugin, el repo se instalaba symlinkeando `agents/`, `hooks/`, `skills/` y `settings.json` completos a `~/.claude/`. `install.sh` migra esa instalación automáticamente la primera vez que se corre después de actualizar:

- `~/.claude/agents` y `~/.claude/hooks`: si son symlinks a este repo, se eliminan (ahora los provee el plugin). Si son directorios reales, no se tocan — quedan para revisión manual.
- `~/.claude/skills`: si es symlink al repo completo, se reemplaza por un directorio real con el symlink dev-loop `skills/methodology` adentro.
- `~/.claude/settings.json`: si es symlink a este repo, se **materializa** como archivo real (copia del contenido vigente) para desacoplar la config viva del working tree. `settings.json` deja de distribuirse por `install.sh` — el registro de hooks vive en `hooks/hooks.json`.

### Release (para el autor)

1. Validar antes de tocar manifests o agentes: `claude plugin validate --strict .claude-plugin/plugin.json` y `claude plugin validate --strict .` (con `marketplace.json` presente, este segundo valida solo el marketplace).
2. Bump de `version` en `.claude-plugin/plugin.json`.
3. `claude plugin tag` — valida consistencia `plugin.json` ↔ `marketplace.json` y crea el tag git `methodology--v<version>`.
4. Push del tag.

Terceros actualizan con `claude plugin marketplace update` + `claude plugin update methodology@claude-methodology` — el cache del plugin queda fijo en la versión instalada hasta ese punto.

### Limpieza opcional de artefactos con slug viejo

El hook de observabilidad `pre-compact-snapshot` escribe bajo `~/.claude/methodology/snapshots/<slug>/`, con `<slug>` = `basename-hash8` del path del repo (ver `hooks/lib/slug.sh`). Instalaciones de antes de este cambio de convención pueden tener artefactos huérfanos bajo el slug viejo (`tr '/' '-'` del path completo) — son inertes y se pueden borrar sin riesgo. `~/.claude/methodology/` completo también se puede borrar sin riesgo: se regenera solo en la siguiente invocación de cada hook.

## Estructura

```
claude-methodology/
├── .claude/
│   └── CLAUDE.md
├── .claude-plugin/
│   ├── marketplace.json
│   └── plugin.json
├── agents/
│   ├── architect.md
│   ├── backend-dev.md
│   ├── code-sweep.md
│   ├── docs.md
│   ├── e2e-runner.md
│   ├── frontend-dev.md
│   ├── qa-backend.md
│   ├── qa-frontend.md
│   ├── security-reviewer.md
│   └── ui-ux.md
├── global/
│   └── CLAUDE.md
├── hooks/
│   ├── block-admin-merge.sh
│   ├── block-force-push.sh
│   ├── block-hard-reset.sh
│   ├── docker-refresh.sh
│   ├── hooks.json
│   ├── lib/
│   │   ├── guard-matching.sh
│   │   ├── slug.sh
│   │   └── suite-runner.sh
│   ├── post-pr-create.sh
│   ├── pre-compact-snapshot.sh
│   ├── pre-merge-check.sh
│   ├── pre-push-guard.sh
│   ├── session-start-context.sh
│   └── subagent-stop-log.sh
├── rules/
│   ├── bash.md
│   ├── csharp.md
│   ├── css.md
│   ├── docker.md
│   ├── go.md
│   ├── html.md
│   ├── implementation-principles.md
│   ├── python.md
│   ├── rust.md
│   ├── self-reflection.md
│   └── typescript.md
├── rulebooks/
│   ├── agent-budget.md
│   ├── build-errors.md
│   ├── code-sweep-common.md
│   ├── db-migrations.md
│   ├── dev-common.md
│   ├── governance-playbook.md
│   ├── orchestrator-runbook.md
│   └── reviewer-common.md
├── skills/
│   ├── new-project/
│   │   └── SKILL.md
│   ├── orchestrator/
│   │   └── SKILL.md
│   ├── pr-workflow/
│   │   └── SKILL.md
│   └── review-pr/
│       └── SKILL.md
├── workflows/
│   └── code-sweep.js
├── settings.json
├── install.sh
└── README.md
```

## Stack-agnóstico

Los agentes detectan el stack del proyecto leyendo CLAUDE.md. Funcionan con:
- **Node.js** (pnpm/yarn/npm) + TypeScript/JavaScript
- **Python** (uv / venv / pip) + pytest
- **Cualquier framework** — el CLAUDE.md del proyecto define convenciones

El architect escribe schemas en la herramienta del proyecto (Zod, Pydantic, Go structs, etc.).

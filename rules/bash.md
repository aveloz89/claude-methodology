---
paths:
  - "**/*.sh"
  - "**/*.bash"
---

# Bash Review Rules

Reglas idiomáticas para revisar shell. El agente `qa-backend` lee este archivo cuando el PR contiene archivos `.sh` o `.bash`.

Buena parte del shell de este sistema son **hooks que deciden si un comando se ejecuta**. Ahí un error no produce un bug: produce un guard que deja pasar lo que debía bloquear. Por eso la sección de fail-closed va primero.

## Guards: fail-closed por defecto

- **Si no puedes verificar, bloquea.** Un guard que no logra consultar lo que necesita —falta un binario, la API no responde, el parseo devuelve vacío— bloquea con su razón, nunca pasa en silencio. "No pude verificar" y "está todo bien" no son el mismo estado
- **Declara las dependencias al inicio** con `command -v <bin> > /dev/null 2>&1 || bloquear`. Un `grep` o un `jq` ausente que se descubre a mitad del script ya dejó pasar medio camino
- **Degradar es una decisión, no un accidente.** Si un paso opcional falla y el script sigue, el comentario tiene que decir por qué esa dirección es la segura. Si no puedes escribir esa frase, la dirección probablemente no es segura
- **Cuidado con la cadena vacía como resultado degradado** de una función cuyo valor se compara o se grepea: el match no encuentra nada y el guard pasa. Si el consumidor solo decide bloquear o no bloquear, devuelve el input **sin procesar**: produce falsos positivos, que es la dirección segura. Si el consumidor **extrae un dato** del texto —un número de PR, un nombre de repo—, el texto sin procesar tampoco es seguro: un señuelo dentro de un span quoted le gana al valor real, y "más bloqueo" se convierte en "verificar la cosa equivocada". Ahí el modo degradado bloquea. El caso real está en `hooks/pre-merge-check.sh`

## Quoting y expansión

- **Comillas siempre** — `"$var"`, `"$@"`, `"${arr[@]}"`. Sin comillas, bash re-parsea el valor: word splitting y glob expansion sobre datos que no controlas
- **`"$@"` nunca `$*`** para reenviar argumentos
- **Arrays para comandos, no strings.** `cmd=(npm test -w "$ws"); "${cmd[@]}"` — así un nombre con `;` o backticks viaja como un único argv y no se reinterpreta. Un comando armado como string y ejecutado con `eval` o sin comillas es inyección esperando el input correcto
- **Nada de `eval` ni `sh -c` con datos** que vengan de archivos, de `git`, de una API o del usuario
- **`${var:?mensaje}`** para exigir que una variable esté seteada, en vez de fallar tres líneas después con un path vacío. **Misma excepción que `set -e`**: en un hook que debe responder siempre, `${var:?}` mata el script con exit 1, que el harness lee como error no bloqueante y deja pasar el comando. Ahí valida y bloquea explícitamente

## Errores y estado de salida

- **`set -euo pipefail`** en scripts que ejecutan trabajo. **No** en hooks que deben decidir y responder siempre: ahí un `set -e` mata el script antes de que emita su veredicto, y el harness recibe silencio en vez de un bloqueo. Que un `exit 1` o un `set -e` en un hook deje pasar el comando vale para hooks sin `onFailure: "block"`; con ese campo, cualquier código distinto de 0 o 2 bloquea
- **Captura `$?` en la línea inmediatamente siguiente** a lo que quieres medir. Cualquier comando en medio —incluido un `echo`— lo pisa. Y `local var=$(cmd)` enmascara el status con el del propio `local`: declarar y asignar en líneas separadas
- **El exit code de un pipeline es el del último comando.** `pipefail` devuelve el del último que **falló**, no el del primero: si te importa el primero, léelo de `${PIPESTATUS[0]}`
- **Ojo con los exit codes invertidos**: `grep -q` sale 1 cuando no encuentra, que suele ser el caso *bueno*. Encadenar eso con `&&` o bajo `set -e` produce falsos rojos. Y elige el idioma según lo que estás preguntando: `grep -c <patrón>` cuenta lo que **sí** matchea —compararlo contra 0 responde "no hay ninguna ocurrencia de X"—, mientras que `grep -cv <patrón-permitido>` cuenta lo que **no** matchea —compararlo contra 0 responde "todo lo que hay cae dentro de lo permitido"—. Confundirlos da un check que no mide lo que dice medir: el conteo de `grep -cv X` puede ser idéntico sobre un archivo con X y sobre uno sin X, porque no lleva información sobre la presencia del patrón

## Portabilidad

- **macOS no es GNU.** `sed -i` pide argumento, `ps -o etimes=` no existe, `timeout` no viene instalado, `date -d` es otra cosa. Si el script corre en la máquina de alguien, verifica los flags **ahí**, no en la documentación de coreutils
- **Prefiere lo que existe en ambos**: `ps -o etime=`, `perl -e 'alarm'` en vez de `timeout`, `mktemp -d` sin plantilla
- **Resuelve rutas sin binarios externos** cuando puedas: `"${0%/*}"` es el idioma para dirname cuando `$0` trae al menos un `/`

## Procesos y limpieza

- **Matar un subshell no mata a sus hijos.** `kill -9 "$pid"` sobre el shell que lanzó un pipe deja al hijo huérfano corriendo. Usa `pkill -P "$pid"` o el grupo de procesos
- **Acota en tiempo todo lo que pueda no terminar** —un regex sobre input no confiable, una espera de red—: `perl -e 'BEGIN{alarm N}'` o un watchdog explícito. Un proceso colgado en un hook cuelga la sesión entera
- **Limpia lo que creas**: `trap 'rm -rf "$tmp"' EXIT` para directorios temporales, `git worktree remove` para worktrees

## Regex

- **Nada de cuantificadores anidados sobre texto solapado.** `(?:(?!X).*\n?)*` con `.` matcheando newline es backtracking exponencial: consume línea por línea con `[^\n]*\n` para que cada iteración avance exactamente un salto y no haya ambigüedad
- **Prefiere no-greedy cuando la semántica es "hasta el primero"** — un delimitador de cierre, un terminador de bloque. Greedy se estira hasta el último y se traga lo que hay en medio
- **Prueba el regex contra la realidad que va a parsear**, no contra el caso feliz que tenías en mente

## Testing

- **Los tests de shell corren binarios reales en directorios temporales**, no mocks: `mktemp -d`, fixtures escritos ahí, y aserciones sobre efectos observables (exit code, archivos marcador) en vez de sobre internals
- **Fixture con heredoc: delimitador entre comillas** (`<<'EOF'`) salvo que quieras expansión. Sin comillas, `$(...)` y `$var` del cuerpo se evalúan al escribir el archivo
- **Un test que verifica un fix debe romperse si reviertes el fix** — ver el corolario del principio 5 en `implementation-principles.md`

## Red flags

- Un guard que sale 0 por un camino que no verificó nada
- `eval`, `sh -c` o variables sin comillas en la línea que ejecuta el trabajo
- `$?` leído lejos de lo que mide
- `set -e` en un hook que tiene que responder siempre
- Un flag de GNU en un script que corre en macOS
- Un comentario que afirma una garantía absoluta ("ningún modo de falla…", "el único caso es…"): se escribe como inventario de lo verificado, no como absoluto

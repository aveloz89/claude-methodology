---
paths:
  - "**/*.ts"
  - "**/*.tsx"
  - "**/*.js"
  - "**/*.jsx"
  - "**/*.py"
  - "**/*.go"
  - "**/*.rs"
  - "**/*.cs"
  - "**/*.sql"
  - "**/*.sh"
  - "**/*.bash"
  - "**/*.vue"
  - "**/*.svelte"
  - "**/*.css"
  - "**/*.scss"
  - "**/*.sass"
  - "**/*.less"
  - "**/*.html"
  - "**/*.htm"
  - "**/Dockerfile"
  - "**/Dockerfile.*"
---

# Implementation Principles

Principios de disciplina que los agentes dev aplican durante la implementación. Complementan TDD y self-reflection:

- **TDD** asegura que el código funciona
- **Self-reflection** asegura que el código es idiomático
- **Implementation principles** aseguran que el scope es correcto

## Cuándo aplican

Durante toda la implementación — desde que el dev recibe el brief hasta que abre el PR. Los QA agents también validan estos principios al revisar el diff.

## Brief vs principios

**El brief manda en decisiones de scope y features**: si el brief pide algo que parece "innecesario" desde YAGNI (un feature flag para un solo caso, configurabilidad sin segundo caso de uso, una abstracción específica), el dev lo implementa sin push back. El brief refleja contexto que el dev no tiene.

**Los principios mandan en decisiones de calidad de código**: stubs, TODOs, error handling silencioso, validación faltante en boundaries, comentarios mentirosos. Aquí el brief no puede override. Si el brief explícitamente pide violarlos ("deja un TODO aquí"), el dev lo escala al orchestrator antes de implementar.

## Principios

### 1. YAGNI estricto

Implementar exactamente lo que el brief pide. Nada más.

**No agregar:**
- Features no pedidas ("aprovecho que estoy aquí y agrego X")
- Validaciones para casos que no pueden ocurrir — confiar en código interno; validar solo en boundaries (ver definición abajo)
- Error handling defensivo "por si acaso"
- Abstracciones especulativas (helpers, factories, interfaces) — esperar a 3 ocurrencias **con la misma forma** antes de abstraer. Tres funciones que casualmente se parecen pero pueden divergir no son DRY, son acoplamiento accidental.
- Flexibilidad no solicitada (parámetros opcionales, configurabilidad, feature flags) — agregar solo cuando exista el caso de uso real **o el brief lo pida explícitamente**
- Comentarios de qué hace el código (los nombres ya lo dicen). **Excepción:** código intrínsecamente denso — regex complejos, fórmulas matemáticas, workarounds documentados con link al issue/bug upstream.

**Qué cuenta como "boundary" para validación:**
- Input HTTP de usuario (body, query params, headers)
- Respuestas de APIs externas / servicios de terceros
- Lectura de archivos, env vars, configuración
- Resultados de queries a DB en el punto de deserialización
- Mensajes recibidos de colas, webhooks, eventos externos

**Qué no cuenta como boundary** (no validar aquí):
- Llamadas entre funciones del mismo módulo
- Llamadas entre módulos del mismo servicio que comparten tipos
- Datos que ya pasaron por un boundary y están tipados

**Self-check antes de commitear:**
> "¿Un senior llamaría a esto sobre-ingeniería?"

Si la respuesta es "tal vez", borra y vuelve a lo mínimo.

### 2. Cambios quirúrgicos

Tocar solo lo que el brief requiere. El diff debe ser mínimo y trazable.

**No hacer:**
- Refactorizar código no relacionado dentro de un PR de feature (renames, reorganización, cleanup colateral)
- Cambiar el estilo de código existente para que coincida con tu preferencia — coincidir con el estilo del archivo
- Tocar archivos solo para "limpiar" — eso sale como candidato para el reporte de `code-sweep` (modo `smells`) y se ejecuta en su propio lote, no colado en este PR
- Mover código de un archivo a otro a menos que el brief lo pida

**Regla de oro:** cada línea del diff debe poder trazarse a una línea específica del brief. Si no puede, sale del PR. También es trazable una línea que responde a un hallazgo de review o a una pendiente listada en su handoff (`skills/pr-workflow/SKILL.md` §1).

**Excepción legítima:** si una refactorización es necesaria para implementar la feature correctamente, está dentro del scope. Documentarlo en la descripción del PR.

### 3. Asumir explícito

Si el brief tiene ambigüedad, preguntar al orchestrator antes de implementar. No adivinar.

**Cuándo preguntar:**
- El brief permite múltiples interpretaciones razonables
- Una decisión técnica afectaría contratos/APIs definidos por el architect
- El comportamiento esperado en un edge case no está claro
- Una librería/dependencia nueva sería necesaria
- El brief pide algo que choca con un principio de calidad (ver "Brief vs principios")

**Cómo preguntar:**
1. Pausar la implementación
2. Listar las interpretaciones posibles (con pros/cons si ayuda)
3. Pedir confirmación explícita al orchestrator
4. Continuar solo cuando haya respuesta

**Cuándo no preguntar (decidir solo):**
- Decisiones puramente idiomáticas que cubren las `rules/` del lenguaje
- Detalles de implementación interna que no afectan contratos, comportamiento observable, ni performance medible. **Nota:** la duda entre "implementación abstracta vs directa" se resuelve por YAGNI (siempre directa hasta tener 3 ocurrencias **a menos que el brief pida abstracción explícitamente**), no preguntando.

### 4. No stubs ni TODOs en código mergeado

Todo lo que entra al PR debe estar terminado. Código placeholder es bloqueante para merge.

**No dejar:**
- `// TODO`, `// FIXME`, `// HACK` sin issue/ticket asociado
- Funciones que retornan `null` / valor vacío "para llenar después"
- Endpoints que devuelven 501 Not Implemented
- Tests con `xit` / `it.skip` / `pytest.mark.skip` sin razón documentada y ticket
- Mocks "temporales" en código de producción
- Datos hardcodeados con comentario "cambiar antes de prod"

**Lo que sí debe estar (no cuenta como scope creep ni especulativo):**
- Logs estructurados en boundaries y en paths de error (con `logger.info`, `pino`, `structlog`, etc. — **no `console.log` ni `print()`**, esos los bloquea self-reflection)
- Error handling explícito de fallos esperados (network, DB, validación de input). Defensivo "por si acaso" sigue prohibido por YAGNI; explícito de fallos reales es scope siempre.

**Excepciones permitidas (con condiciones):**
- `TODO` con link a issue específico, cuando la dependencia es externa al PR actual (ej: feature toggle pendiente de aprobar en otra capa). Formato: `// TODO(#123): descripción breve`
- Tests skipeados con razón explícita y ticket: `it.skip('flaky por CI lento, ver #456', ...)`

**Self-check antes de commitear:**
> "¿Si este PR mergeara y nunca volviera a tocarse, todo seguiría funcionando correctamente en producción?"

Si la respuesta es "no" o "depende", el PR no está listo.

### 5. Verificar antes de afirmar

Toda afirmación sobre cómo se comporta el sistema —una plataforma, un hook, una herramienta, una librería, el entorno— se verifica **ejecutándola**. No se deduce de la documentación, del nombre de una función, ni de la memoria.

Aplica a todo artefacto, no solo al código: comentarios, mensajes de commit, reportes de review y documentos de proceso. Una afirmación falsa en un comentario cuesta más que un bug, porque el que viene después la usa como premisa y construye encima.

**Qué exige, en concreto:**

- Si afirmas que un flag o comando existe, córrelo **en la plataforma donde va a correr**. Ejemplo real: una opción de `ps` que solo existe en Linux no existe en macOS, y el watchdog que la usaba nunca mató nada mientras se reportaba activo.
- Si afirmas que un hook o un guard cubre un caso, lee el hook y confirma **cuándo se dispara**. Ejemplo real: un hook que valida el delta al crear el PR y no vuelve a mirar el branch — citarlo como cobertura de un commit posterior es falso.
- Si escribes "verificado en N casos", que los N casos **estén en el repo**. Una verificación que vive en un harness desechable no existe para el que venga después. Esto no obliga a agregar casos —YAGNI sigue mandando sobre cuántos tests escribir—: obliga a no afirmar cobertura que el repo no tiene.
- Si mides tiempo o performance, acota la corrida y reporta **el número**, no la impresión.
- Si afirmas algo sobre lo que se **ve** —color, fuente, recorte de texto, desborde—, ciérralo con el valor computado **en un navegador real**, en el ancho donde lo afirmas. Leer el archivo de CSS no prueba la cascada ni la especificidad, y un check que puede devolver `true` sin ejercer el camino (como `document.fonts.check()`) tampoco es evidencia. Ejemplo real: un test leía la regla de CSS de una celda de tabla y no vio que esa regla anulaba el contraste que la spec pedía en tres tablas — el gris nunca llegó a pintarse.

**Corolario para tests: el test que protege un fix debe romperse si se revierte el fix.**

Un test que pasa con y sin el fix no protege nada — y es peor que no tenerlo, porque simula cobertura. Se han encontrado tests de regresión que reimplementaban por dentro el código que decían proteger y seguían verdes al revertir el fix real.

**Quién lo comprueba:** el **dev**, en el paso 6 de la verificación pre-commit. Revierte el cambio del fix —el hunk mínimo que lo compone, no "la línea"—, corre la suite, confirma que algo se pone **rojo**, restaura y confirma el verde. Al reporte va el resultado, no la intención.

**Cuándo aplica:** cuando el diff arregla un defecto **y eso está declarado** — en el commit, en el PR o en el reporte del dev. No se infiere de la forma del diff.

**Cuándo no aplica.** La ausencia de evidencia rojo→verde no bloquea por sí sola; **la inspección del test sí puede bloquear**. Quien invoque la excepción nombra cuál de las dos aplica y en qué `archivo:línea`, para que el reviewer pueda disputarla en vez de aceptarla a ciegas:

- Revertir no compila o rompe la sintaxis (cambios de un token, de firma o de tipo). Ahí la suite se pondría roja por la razón equivocada y el check pasaría vacío: es el peor resultado posible, porque simula justo la verificación que este principio quiere instalar.
- El cambio no tiene suite asociada: configuración, infra declarativa, documentación.

Si el fix consistió en **borrar** código, revertir significa restaurarlo: el corolario vale igual mientras el árbol siga compilando.

**Quién lo verifica en review:** el QA **no** modifica el árbol de trabajo — es read-only por diseño. Exige la evidencia rojo→verde del dev e inspecciona que el test no reimplemente por dentro el código que dice proteger. Bloquea si la evidencia no existe, o si la inspección muestra que el test seguiría verde sin el fix. Si necesita comprobarlo por su cuenta, lo hace sobre un `git worktree` desechable —jamás sobre el árbol del PR— y lo elimina al terminar (`git worktree remove`).

Y **debe** comprobarlo cuando el "revertir no compila" del dev no se sostiene a la vista del hunk: si el fix es una constante, un valor o una condición —y no un cambio de tipo o de firma—, revertirlo compila, así que la excepción no aplica. Ese es el último resquicio por el que la etiqueta *no verificable* podría usarse para no cubrir un fix que sí era cubrible.

**Self-check antes de commitear:**

> "¿Cuál de las afirmaciones que escribí —en el código, en los comentarios o en el mensaje de commit— no ejecuté yo mismo?"

Lo que no ejecutaste se escribe como lo que es: **no verificado**. Decirlo no es una debilidad del reporte, es la diferencia entre un dato y una suposición.

## Cómo se valida

**Devs (auto-aplicación durante implementación):**
- Aplicar los 5 principios al escribir código, no al final
- Correr los self-checks antes de cada commit

**Devs (al abrir PR):**
- Si hubo decisión ambigua resuelta con orchestrator durante el PR, mencionarla en la descripción del PR o en commit message. Formato libre, basta con que quede rastro de qué se decidió y por qué.

**QA agents:**
- Revisar el diff buscando violaciones: scope creep, abstracciones especulativas, error handling defensivo, refactor colateral, stubs/TODOs sin ticket, validación faltante en boundaries.
- Cuando el diff declara arreglar un defecto: aplicar el corolario del principio 5 **sin tocar el árbol de trabajo** — exigir la evidencia rojo→verde del dev e inspeccionar que el test no reimplemente el código que dice proteger. Es bloqueante si la evidencia no existe o si el test seguiría verde sin el fix; es *no verificable* (y no bloqueante) si revertir no compila o no hay suite asociada.

**Security reviewer:**
- Reportar violaciones **solo cuando tienen implicación de seguridad**: catch silencioso que oculta errores, validación faltante en boundary que recibe input de usuario, secrets hardcodeados disfrazados de "TODO cambiar antes de prod", logs ausentes en flujos de auth/pago. El resto queda en scope de QA.

## Qué no son estos principios

- **No reemplazan TDD** — el código sigue necesitando tests primero
- **No reemplazan self-reflection** — el código sigue necesitando ser idiomático
- **No prohíben refactoring** — solo lo separan en su propio scope/PR
- **No override del brief en decisiones de scope** — ver sección "Brief vs principios" arriba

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

# Self-Reflection Rules

Proceso de auto-revisión que los agentes dev ejecutan antes de hacer commit. El objetivo es detectar y corregir violaciones idiomáticas antes de que lleguen al QA, reduciendo ciclos de review.

## Cuándo ejecutar

Después de la verificación final (tests, coverage, build) y antes del commit. El código ya funciona — ahora se revisa que sea idiomático y limpio según las `rules/` del lenguaje.

## Fuente única de verdad

**Las reglas idiomáticas viven en `rules/<lenguaje>.md`, no en este archivo.** Este documento define el *proceso* de revisión. Las reglas concretas (estilo, patrones, anti-patrones, métricas) se cargan desde el archivo de rules correspondiente al lenguaje del archivo modificado.

Si una regla aparece duplicada entre este documento y `rules/`, la versión en `rules/` gana.

## Proceso

### 1. Mapear archivos del diff a sus rules

Ejecutar `git diff --cached --name-only` (o sin `--cached` si nada está staged) y, para cada archivo modificado, identificar el `rules/<lenguaje>.md` correspondiente según extensión (lista en la sección "Reglas por lenguaje" de `~/.claude/CLAUDE.md`).

Si una extensión no tiene archivo de rules, el archivo se revisa solo contra principios generales del proyecto (`implementation-principles.md`) y se omite la revisión idiomática.

### 2. Cargar las rules necesarias

Cargar **una vez** cada archivo de rules que vaya a usarse. No recargar entre archivos del mismo lenguaje.

Si el PR es grande (>15 archivos modificados o >2 lenguajes distintos), revisar agrupando por lenguaje en lugar de archivo por archivo, para reducir cambios de contexto.

### 3. Revisar el diff

Para cada archivo modificado, revisar **solo las líneas del diff** contra las rules cargadas. No revisar el archivo completo — eso es candidato para el reporte de `code-sweep` (modo `smells`), no scope de self-reflection.

Excepción: si una línea del diff modifica una función, revisar la función completa (porque el cambio puede haber roto la coherencia interna). **Tope:** si la función pasa de ~50 líneas, mantener la revisión a las líneas del diff y reportar el resto como legacy (paso 6) si hay violaciones visibles — no expandir el scope al revisar funciones largas heredadas.

### 4. Clasificar cada violación encontrada

Para cada violación, decidir su categoría:

| Categoría | Definición | Acción |
|-----------|------------|--------|
| **In-scope, trivial** | Fix mecánico (rename, ajuste a patrón idiomático equivalente, formato), no cambia lógica ni decisiones de diseño | Arreglar directamente, re-correr tests |
| **In-scope, controvertida** | Violación en código del diff pero el fix cambiaría comportamiento o requiere decisión de diseño | No arreglar. Reportar (ver paso 6) |
| **Legacy** | Violación en código que ya existía antes del PR (no tocado por el diff, pero visible al revisar el archivo) | No arreglar (cambios quirúrgicos manda). Reportar (ver paso 6) |

### 5. Aplicar correcciones in-scope triviales

- Arreglar cada violación trivial directamente.
- Re-ejecutar tests para confirmar que las correcciones no rompen nada.
- Si una corrección rompe tests, revertir y reclasificar como **in-scope controvertida** (paso 6).

### 6. Reportar las violaciones no resueltas

Las **controvertidas** y las **legacy** no se arreglan, y no abres issues por tu cuenta: las listas en tu reporte de lote, bajo `## Self-reflection — pendientes`, y el orchestrator decide con la skill `pr-workflow`, §2. En `liviano` no hay reporte de lote: quien edita es el orchestrator, y sus pendientes van al registro de review y al reporte de fase.

**Campos mínimos de cada violación** (son los del issue, si se llega a crear):

- **Título:** `[self-reflection] <descripción corta>`
- **Etiqueta:** `legacy-violation` (si es legacy) o `controversial-fix` (si es in-scope controvertida)
- **Cuerpo:**
  - Archivo y línea(s) afectadas
  - Regla violada (referencia a `rules/<lenguaje>.md` o sección)
  - Por qué no se arregló en este PR (cambia lógica / requiere discusión / fuera de scope / etc.)
  - PR de origen (link), o el branch si el PR todavía no existe

**Si el usuario elige diferir:** el orchestrator crea el issue en **el repo del PR actual** con esos campos. Si la label no existe, la crea antes (`gh label create <label>`); si no se quieren crear las labels, se omiten y la categoría se indica en el título (`[self-reflection][legacy] ...` o `[self-reflection][controversial] ...`). Si el issue no se puede crear, se anota en la descripción del PR bajo `## Self-reflection — pendientes` y se crea después.

### 7. Documentar en el commit

Si se aplicaron correcciones triviales (paso 5), mencionarlo en el commit message. Formato libre, suficiente con que quede rastro:

```
auth: agregar endpoint POST /auth/login

- Generación de JWT con expiración configurable
- Validación de input con Pydantic
- Self-reflection: corregir mutable default en config, agregar type hints
```

Si no hubo correcciones aplicadas, no es necesario mencionarlo en el commit: basta con la lista del reporte.

## Qué no es self-reflection

- **No es QA** — no busca edge cases, lógica de negocio incorrecta, ni tests faltantes
- **No es security review** — no busca vulnerabilidades OWASP
- **No es refactoring** — no reorganiza código, no cambia arquitectura, no toca código fuera del diff
- **No reemplaza implementation-principles** — esos se aplican durante la implementación, no al final
- **No tiene reglas propias** — todas las reglas idiomáticas viven en `rules/<lenguaje>.md`

Es exclusivamente: *"¿el código del diff cumple las rules idiomáticas del proyecto, y si no, lo arreglo o lo reporto?"*

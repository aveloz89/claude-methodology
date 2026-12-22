# Governance Playbook

Decision trees para escenarios de fallo. El orchestrator consulta este documento cuando algo sale mal durante el flujo de trabajo.

---

## 1. QA encuentra stubs/TODOs

```
QA reporta stub/TODO
  → BLOQUEANTE — no se pushea (review pre-push, el default) / no se mergea (post-PR)
  → Orchestrator asigna fix al dev original
  → Dev corrige en el mismo branch (el del feature/PR)
  → Re-review de QA
  → Si persisten stubs → repetir hasta que estén todos resueltos
```

**No hay excepciones.** Código placeholder nunca se mergea.

## 2. Security encuentra vulnerabilidad

```
Security reporta vulnerabilidad
  ├─ Critical/High → BLOQUEANTE
  │   → Dev corrige en el mismo branch (el del feature/PR)
  │   → Re-review de security
  │   → No se pushea (pre-push) ni se mergea (post-PR) hasta que security apruebe
  │
  └─ Medium/Low → NO BLOQUEANTE (con condiciones)
      → Por defecto se arregla en este PR; el camino de issue vale solo si el usuario eligió diferir (pr-workflow §2)
      → Se puede mergear SI:
        1. Se crea un issue con el hallazgo
        2. El issue se asigna al sprint actual o siguiente
        3. Security lo acepta como follow-up
      → Si security no acepta → se trata como bloqueante
```

## 3. Coverage < 80%

```
QA reporta coverage < 80%
  → BLOQUEANTE — no se pushea (review pre-push, el default) / no se mergea (post-PR)
  → Dev agrega tests en el mismo branch
  → Re-ejecuta coverage
  → Re-review de QA
  → Repetir hasta coverage ≥ 80%
```

## 4. Hook falla silenciosamente

```
Sospecha de que un hook no se ejecutó
  → Verificar en hooks/hooks.json (registro de hooks del plugin) que el hook está registrado
  → Ejecutar el hook manualmente para confirmar que funciona:
      bash hooks/<nombre-del-hook>.sh
  → Si el hook tiene bug:
      → Arreglar en un hotfix branch
      → Testear manualmente
      → PR a main
  → Si el hook no estaba registrado:
      → Agregar a hooks/hooks.json
      → Correr tests/adversarial/test-plugin-manifest.sh (verifica la paridad)
      → Verificar con un test manual
  → Revisar si algún PR pasó sin la protección del hook:
      → Si sí, revisar esos PRs manualmente
```

## 5. PR mergeado con issues

```
Se descubre un problema en código ya mergeado
  ├─ Es un bug de seguridad (critical/high)
  │   → Hotfix inmediato:
  │     git checkout main && git checkout -b hotfix/fix-descripcion
  │   → Fix + test + PR a main
  │   → Después de merge, integrar a dev
  │
  ├─ Es un bug funcional
  │   → Evaluar severidad con el usuario
  │   → Si afecta producción → hotfix (igual que seguridad)
  │   → Si no es urgente → feature branch normal desde dev
  │
  └─ Es deuda técnica / code smell
      → Crear issue para tracking
      → Resolver en el próximo ciclo de refactoring
      → No hacer hotfix por deuda técnica
```

## 6. Agente produce output degradado

```
Output del agente es de baja calidad / incorrecto / incompleto
  → Paso 1: Re-ejecutar el agente con el mismo prompt
     → Si mejora → fue un outlier nondeterminístico, continuar
  → Paso 2: Si persiste, revisar el prompt del agente
     → ¿Cambió el contexto que recibe?
     → ¿El archivo del agente fue modificado recientemente?
     → git log agents/<agente>.md para ver cambios
  → Paso 3: Si el prompt está correcto, hacer review manual
     → El orchestrator o el usuario revisan el output directamente
     → Abre un issue si el patrón se repite
  → Paso 4: Si es un patrón recurrente
     → Ajustar el prompt del agente
     → Agregar el caso como test de validación (tests/validation/)
```

## 7. Conflicto entre security y QA

```
Security y QA tienen opiniones contradictorias
  ├─ Es un tema de seguridad
  │   → Security tiene la última palabra
  │   → El concern de QA queda en el registro de review; el orchestrator decide con pr-workflow §2
  │
  ├─ Es un tema de funcionalidad
  │   → QA tiene la última palabra
  │   → El concern de security queda en el registro de review; el orchestrator decide con pr-workflow §2
  │
  └─ Es ambiguo / no está claro quién decide
      → Escalar al usuario para decisión
      → Documentar la decisión en .planning/STATE.md
```

**Precisiones:**

- "Tema de seguridad" significa auth, datos sensibles, inyección o secrets. Ahí security **no es negociable**.
- QA gana en UX, accesibilidad y contratos funcionales **cuando la objeción de security cae fuera de su scope** — es decir, cuando no es seguridad genuina sino preferencia.
- Si los reviewers mantienen su postura después de un round de aclaración, ya es zona gris: escalas al usuario con el resumen de ambas posturas. No decides tú.

## 8. Build falla después de merge

```
Build falla en main o dev después de merge
  → No revertir automáticamente sin avisar al usuario
  → Paso 1: Invocar al dev del lote afectado con rulebooks/build-errors.md para diagnóstico
  → Paso 2: Si el fix es trivial (< 5 min)
     → Hotfix en el mismo branch
  → Paso 3: Si el fix es complejo
     → Revertir el merge: git revert <merge-commit>
     → Crear nuevo feature branch para arreglar
     → PR con el fix + el código original corregido
```

## 9. Contexto agotado durante implementación (sesión del usuario)

```
El harness compacta el contexto solo
  → pre-compact-snapshot guarda .planning/ antes de compactar
  → Si la sesión queda inconsistente tras compactar: aplicar Pause / Resume
    de la skill orchestrator y restaurar .planning/ desde el snapshot
    (~/.claude/methodology/snapshots/<slug>/)
```

## 10. Budget agotado en una invocación de agente

Distinto de #9 — acá el corte es del *sub-agente* (dev, qa, etc.), no de la sesión del usuario. Causa raíz típica: el orchestrator pasó demasiadas tareas en una invocación.

El fallback completo (leer `HANDOFF.md`, confirmar commits per-tarea, reinvocar bajo el cap de 5) y su prevención viven en `rulebooks/agent-budget.md` — no se duplican acá. Si el agente se cortó sin aplicarlo: sin commits, re-invoca desde cero con el cap; con commits parciales, continúa desde la última tarea completada. Abre un issue si el patrón se repite.

## 11. Worktree de subagente huérfano o merge de rama `worktree-*` con conflicto

Aplica al modo `isolation: "worktree"` de lotes paralelos (runbook, "Fase 2"). Las ramas `worktree-*` no se limpian solas.

```
Queda un worktree o una rama worktree-* sin integrar, o su merge da conflicto
  → Paso 1: git worktree list y git branch --list 'worktree-*' para ver qué quedó
  → Paso 2: Si el directorio sigue en .claude/worktrees/, inspeccionar los cambios
    sin commitear (git -C <ruta> status) antes de tocarlo — no borrar a ciegas
  → Paso 3: Si el trabajo del dev es valioso
     → Desde el checkout principal: git merge --no-ff <rama-worktree>
     → Si el merge da conflicto: los lotes no eran disjuntos
       → git merge --abort, detener y escalar al usuario con el diff del conflicto
  → Paso 4: Si es descartable
     → git worktree remove .claude/worktrees/<nombre> (o git worktree prune si el directorio ya no existe)
  → Paso 5: git branch -d <rama-worktree> (con -D solo si el usuario lo confirma)
```

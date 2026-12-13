# NOTCH — Rediseño visual y funciones de productividad

**Fecha:** 2026-12-13
**Estado:** aprobado (dirección A + portador geométrico)
**Entregas:** v1.8.0 → v1.8.4

## Objetivo

Convertir NOTCH de "panel que muestra cosas" en una herramienta de productividad
diaria: capturar rápido, enfocar, medir el tiempo y decidir qué hacer ahora.
Todo dentro del mismo lenguaje visual, con la app viviendo en el notch.

## No objetivos

- IA/red sobre selección, traducción o resúmenes: rompe el espíritu local.
- Gestor de ventanas: hay apps específicas y llenaría el notch de ruido.
- Avisos de postura/hidratación: ya existen toasts y `awake`; más ruido.
- Reemplazar Apps como Obsidian/Things/Notion: NOTCH captura y enlaza, no gestiona.

## Sistema de diseño: «Instrumento de precisión»

Referencia: calculadoras Dieter Rams, OP-1, etiquetadoras mecánicas.
El panel ya vive sobre negro; el sistema se define una vez y lo heredan panel,
Ajustes y las 8 funciones.

### Tokens (SwiftUI, un solo sitio: `NotchTheme.swift`)

| Token | Valor | Uso |
|---|---|---|
| `Theme.base` | `#0A0A0B` | fondo del panel/Ajustes |
| `Theme.surface` | `#141416` | módulo elevado |
| `Theme.surfaceHi` | `#1C1C1F` | hover / fila activa |
| `Theme.ink` | `#F2F0EC` | texto primario |
| `Theme.ink2` | `#A8A5A0` | secundario |
| `Theme.ink3` | `#6E6B66` | metadatos |
| `Theme.hairline` | blanco 8% | filetes de 1 px |
| `Theme.accent` | `NotchSettings.accent` | <10% de superficie |
| `Theme.radius` | `10` | **único** radio |
| `Theme.space` | `4/8/12/16/24/32` | única escala |
| `Theme.dur` | `120/220/420 ms` con `easeOut` | movimiento |
| sombra | solo ventanas flotantes | panel y popups |

Tipografía: SF Pro Display para títulos (`.system(size:weight:)`), SF Mono
(`.notchMono`) para etiquetas, cifras y datos. Prohibido mezclar otros pesos
en la misma jerarquía: se cambia **una** dimensión a la vez (tamaño, o color).

### Reglas

1. Un solo radio (10). Nada de cápsulas decorativas.
2. Filetes (`hairline`) en vez de tarjetas dentro de tarjetas.
3. Sin degradados salvo el lavado de carátula y el indicador de música.
4. Cero emoji en UI; iconos SF Symbols.
5. Cada módulo: título en mono 11 con kerning 1.2 + filete inferior.
6. Movimiento mínimo: aparición 220 ms, hover 120 ms; nada rebota.
7. Contraste mínimo 4.5:1 para texto; 3:1 para texto ≥19 pt.

## Rediseño de Ajustes (v1.8.0)

Se conserva **toda** la funcionalidad (búsqueda, grupos, permisos, actualizador,
desinstalador, asistente, atajos). Cambia la piel y la composición:

- Sidebar 236 pt: marca arriba, buscador, grupos con **índice numerado**
  (`01 Entrada`, `02 Sistema`…) y filete vertical de 1 px; fila activa con
  barra de acento a la izquierda (3×18) en vez de fondo redondeado.
- Contenido: cada página abre con un **encabezado de módulo**: número, título
  grande SF Pro (22 semibold), subtítulo en `ink2`, filete. Los controles se
  agrupan en filas con etiqueta a la izquierda y control a la derecha, separadas
  por hairlines; sin cajas anidadas.
- Pie del sidebar: versión, estado de permisos (3 puntos), botón salir.
- Ventana 820×600 por defecto; contenido máximo 640 pt de ancho de lectura.
- Se eliminan sombras internas y degradados de marca (queda un bloque de acento
  plano con el icono).
- Todos los estados: hover, focus visible (anillo de acento 2 px con offset 2),
  disabled a 35% de opacidad, pressed con desplazamiento de 1 px.

## Muñeco de Shelf: «Portador geométrico» (v1.8.0)

Sustituye a `ShelfBuddy` (figura humana de bloques). Piezas: cuerpo cápsula
vertical 26×34, visor horizontal de 14×6 con el acento, dos bracitos cápsula,
pies dos rectángulos. Sin cara realista.

Estados:

| Estado | Animación |
|---|---|
| Reposo | respiración vertical ±1 px, 3.2 s, bucle |
| Parpadeo | visor baja a 1 px, 120 ms, cada 4–7 s aleatorio |
| Arrastre encima | se inclina 6°, visor más brillante |
| Suelta archivo | salto 0→-6→0, 320 ms, destello del acento |
| Error de acción | cabecea ±4°, 220 ms |

Accesibilidad: `accessibilityHidden(true)` (decorativo); el estado se comunica
por el texto `shelf.lastAction`.

## v1.8.1 — Snippets + captura universal

### Snippets

- `SnippetStore` (`ObservableObject`): `[Snippet(id, trigger, body, createdAt)]`
  persistido en `Application Support/NOTCH/snippets.json`.
- Trigger: `;;` + palabra (`;;dir`, `;;gracias`). Validación: minúsculas, sin
  espacios, 2–24 caracteres, único.
- Expansión global opt-in (Ajustes → Atajos → "Expandir snippets"):
  `CGEventTap` de teclado que mantiene un buffer de 32 caracteres; al coincidir
  con un trigger, borra `trigger.count` caracteres con `CGEvent` de borrado y
  escribe el cuerpo vía portapapeles + ⌘V (mismo camino que `ReplyService`).
  Requiere Input Monitoring; si falta, la fila muestra el botón de permisos.
- Alternativa siempre disponible: paleta ⌘K → "Snippet: …" que copia el cuerpo
  y cierra; y un atajo global opcional "Insertar snippet" que abre un selector.
- Seguridad: nunca expande contraseñas; el cuerpo no se registra en logs; el
  tap se desactiva al bloquear pantalla.

### Captura universal con enrutado

- Atajo global por defecto `⌥⌘Space` (configurable) abre una fila de captura.
- Prefijos: `#` nota, `!` tarea, `@` evento (fecha natural `mañana 17:00`),
  sin prefijo = nota.
- Reutiliza `QuickNoteStore.save`, `TaskStore.add`, y crea evento vía
  `CalService` si hay permiso de escritura; si no, guarda en nota con el texto.
- `Esc` cancela; `⏎` guarda y muestra confirmación de 2 s.

## v1.8.2 — Modo enfoque real + tiempo por proyecto

### Enfoque

- `FocusMode` nuevo, sobre `FocusTimerStore`: al iniciar una sesión de foco
  (no descanso) aplica perfil: ocultar apps de una lista negra
  (`NSRunningApplication.hide()`), silenciar toasts no críticos y activar
  No Molestar si existe el atajo `Enfoque` de Shortcuts (ejecución opcional;
  si no existe, solo oculta apps y lo indica).
- Al pausar/terminar, restaura las apps que estaban visibles.
- Lista negra editable por chips en Ajustes → Comportamiento.
- No fuerza el cierre de apps: solo oculta (reversible, sin pérdida de datos).

### Tiempo por proyecto

- Cada sesión de foco guarda `FocusSession(id, project, startedAt, endedAt,
  kind: focus|break)` en `focus-sessions.json`.
- Proyecto: texto libre con autocompletado de los usados; vacío = "General".
- Panel → pestaña Enfoque: "Hoy 2 h 15 min · esta semana 9 h 40 min" + barras
  por proyecto (7 días).
- Exportar CSV desde Ajustes → Datos.

## v1.8.3 — «Mi día» + hábitos

### Mi día

- Nueva pestaña `hoy` (primera tras Shelf) que responde "¿qué hago ahora?":
  1. Próximo evento (hora, título, cuenta atrás) o "Sin eventos hoy".
  2. Primeras 3 tareas por prioridad y fecha; tocar completa.
  3. Clima y sesión de foco activa (si hay).
  4. Botón "Preparar reunión" en el próximo evento: crea nota con plantilla
     (título, hora, asistentes si el evento los trae, tres viñetas).
- Sin permiso de calendario: muestra clima + tareas y una fila "Activar
  calendario" que abre la guía de permisos. Nunca pantalla vacía.

### Hábitos

- `HabitStore`: `[Habit(id, name, icon, createdAt, [String: Bool])]` con claves
  `yyyy-MM-dd`, persistido en `habits.json`.
- UI: fila de 5 píldoras con icono y racha (`🔥` prohibido → icono
  `flame.fill` en acento); tocar alterna el día de hoy con animación de 220 ms.
- Racha = días consecutivos hacia atrás desde hoy; se rompe si ayer no está
  marcado y hoy tampoco.
- Límite 8 hábitos; borrar pide confirmación.

## v1.8.4 — Buscar en todo + notas de reunión

### Buscar en todo (⌘K)

- Fuentes, en orden y agrupadas: acciones internas (ya existe), snippets,
  pestañas de Safari y Chrome (AppleScript, solo si están abiertas), archivos
  recientes (`NSDocumentController.shared.recentDocumentURLs` + Escritorio
  modificado en 7 días, máx. 20), y tareas.
- Debounce 120 ms; cada fuente corre en background y publica al main; la lista
  se reordena sin robar la selección si el usuario ya se movió.
- Selección + `⏎` ejecuta: abrir URL/archivo, copiar snippet, ir a la tarea.
- Sin resultados: "Nada con «q»" + sugerencia de crear tarea/nota.

### Notas de reunión

- Observer de `CalService`: 2 min antes de un evento con enlace de reunión
  (Meet/Zoom/Teams) muestra toast con "Preparar nota"; al aceptar crea nota
  con plantilla y abre la pestaña Notas.
- Solo para eventos de hoy y máximo una vez por evento (`eventID` recordado en
  `UserDefaults`).
- Si Calendar está denegado, la función no se anuncia.

## Datos y persistencia

- Todo en `~/Library/Application Support/NOTCH/` (JSON atómico, fechas epoch).
- Esquema versionado (`schema: 1`) y migración tolerante: un JSON corrupto se
  renombra a `.bak` y se arranca vacío, nunca crashea.
- Retención: sesiones de foco 365 días; snippets y hábitos indefinidos.

## i18n y accesibilidad

- Claves nuevas en es/en/fr/de; `I18nKeysTests` debe seguir verde.
- VoiceOver: cada fila de hábito anuncia "Hábito X, racha N, marcado/no";
  snippets anuncian trigger y longitud, no el cuerpo.
- Teclado: todo alcanzable con Tab; focus visible; `Esc` cierra sin guardar.
- Reduce Motion: sustituye animaciones por cambios de opacidad.

## Pruebas

- `NotchCoreTests` (puro): parseo de rutas de captura, validación de triggers
  de snippet, racha de hábitos, agregación de sesiones por proyecto/semana,
  fechas naturales de `@`.
- `I18nKeysTests`: duplicados y claves literales existentes.
- Manual GUI con `Scripts/dev-build.sh` + `ScreenGrab` para capturas:
  Ajustes (cada página), Shelf con drop, paleta, Mi día, Enfoque.
- `swift test` verde antes de cada release; humo `--monitor-once`.

## Criterios de aceptación

- v1.8.0: Ajustes y panel usan solo tokens; ninguna vista con radio/sombra
  ad-hoc; muñeco con 5 estados; build + tests verdes; captura revisada.
- v1.8.1: `;;dir` expande en TextEdit y VS Code con permiso; sin permiso, la
  paleta inserta; captura `!` crea tarea persistida y visible.
- v1.8.2: iniciar foco oculta apps de la lista y las restaura al parar; la
  sesión aparece en el resumen semanal.
- v1.8.3: Mi día abre en <150 ms con datos cacheados; hábito marcado sobrevive
  reinicio; racha correcta en 3 días simulados.
- v1.8.4: ⌘K encuentra una pestaña de Safari por título y la abre; nota de
  reunión se crea una sola vez por evento.

## Riesgos

- `CGEventTap` de expansión es el punto delicado (permisos, apps Electron).
  Mitigación: opt-in, fallback por paleta, y desactivar si el tap se corta.
- No Molestar no tiene API pública estable: se usa Shortcuts si existe y se
  degrada con elegancia.
- Rediseño de Ajustes toca 2.546 líneas: se hace por sustitución de piezas
  (sidebar, encabezados, filas), manteniendo bindings y páginas intactas.

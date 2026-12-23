# NOTCH

[![CI](https://github.com/adrian-9559/NOTCH/actions/workflows/ci.yml/badge.svg)](https://github.com/adrian-9559/NOTCH/actions/workflows/ci.yml)
[![Versión](https://img.shields.io/github/v/tag/adrian-9559/NOTCH?label=versi%C3%B3n&color=blue)](https://github.com/adrian-9559/NOTCH/releases)
[![macOS](https://img.shields.io/badge/macOS-14%2B-black)](https://www.apple.com/macos/)
[![Licencia MIT](https://img.shields.io/badge/Licencia-MIT-green)](LICENSE)

> **La sala de control de tus agentes de IA, en el notch.**

NOTCH es una app para macOS que vive en la muesca (notch) de tu MacBook y la
convierte en un centro de control: **monitoriza en vivo los 16 agentes de IA
más usados** (Claude Code, Codex, Cursor, Copilot, OpenCode…), te avisa
cuando uno te necesita y te deja **responder sin cambiar de ventana**.
Alrededor de esa idea reúne todo lo que un desarrollador consulta a diario:
estantería para archivos, terminal integrada, temporizador con keep-awake,
mediciones del Mac, servidores locales, clima, música de Spotify o Music.app,
agenda, tareas, notas, portapapeles y un lanzador global.

Todo ocurre **en local, en tu Mac**: sin cuentas, sin analítica y sin
telemetría. Tus datos no salen del equipo.

![Panel de Agentes de NOTCH: agentes en marcha, subagentes y sesiones de OpenCode](docs/screenshots/agentes.png)

**Contenido:** [Capturas](#capturas) · [Características](#características) ·
[Requisitos](#requisitos) · [Instalación](#instalación) ·
[Primer uso](#primer-uso) · [Atajos](#atajos-de-teclado) ·
[Cómo detecta a los agentes](#cómo-detecta-a-los-agentes) ·
[Privacidad](#privacidad) · [Desarrollo](#desarrollo) ·
[Documentación](#documentación) · [Licencia](#licencia)

## Capturas

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/shelf.png" alt="Shelf: dropzone para arrastrar archivos al notch"><br><em>Shelf — arrastra archivos al notch y consérvalos hasta mañana.</em></td>
    <td width="50%"><img src="docs/screenshots/focus.png" alt="Focus: temporizador y keep awake con anillos"><br><em>Focus — timer con presets y keep awake ajustable.</em></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/mac.png" alt="Mac: anillos de CPU, memoria y batería"><br><em>Mac — CPU, memoria, batería y almacenamiento en vivo.</em></td>
    <td width="50%"><img src="docs/screenshots/tiempo.png" alt="Tiempo: hora local, temperatura, viento, humedad y próximas horas"><br><em>Tiempo — hora local y clima (Open-Meteo, sin clave).</em></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/musica.png" alt="Música: carátula, título y controles desde el notch"><br><em>Música — el panel se tiñe con el color de la carátula.</em></td>
    <td width="50%"><img src="docs/screenshots/servidores.png" alt="Servidores: puertos abiertos con opción de abrir y cerrar"><br><em>Servidores — qué escucha en tu Mac, abierto o cerrado de verdad.</em></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshots/terminal.png" alt="Terminal integrada con shells y lanzadores de agentes"><br><em>Terminal — shells reales (PTY) y lanzadores de agentes.</em></td>
    <td width="50%"><img src="docs/screenshots/notas.png" alt="Notas: nota rápida e historial del portapapeles"><br><em>Notas — nota rápida y portapapeles local.</em></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img src="docs/screenshots/ajustes.png" alt="Ajustes de NOTCH con índice de módulos e idioma" width="860"><br><em>Ajustes — ventana propia con buscador, módulos numerados e idioma ES/EN/FR/DE.</em></td>
  </tr>
</table>

## Qué es NOTCH

Si trabajas con agentes de IA en terminal o en el editor, conoces el problema:
tu agente termina, se bloquea esperando un «yes», o lleva minutos trabajando…
y tú estás mirando otra ventana. NOTCH lo resuelve desde el notch:

- Una **fila de luces** muestra el estado de cada agente con su color.
- Cuando un agente **te necesita**, su tarjeta aparece con la pregunta y tres
  botones — **Allow**, **Responder…** y **Abrir** — para resolverlo en un clic.
- Cuando **termina de verdad**, sale una píldora con su color (sin spam entre
  subtareas) y se oculta sola.
- Con el **panel cerrado**, el notch sigue hablando: píldora de canción con el
  color de la carátula, halo de música sonando, icono del clima y temperatura.

Y mucho más allá de los agentes: NOTCH es también tu estantería temporal, tu
temporizador, tu parte meteorológico, tu medidor del Mac y tu portapapeles.
Todo en un panel suspendido del borde superior de la pantalla, con la
identidad visual «instrumento de precisión» (grafito casi negro, filetes de un
píxel, acento único) y tipografía Departure Mono empaquetada en la app.

En Macs sin notch físico, NOTCH dibuja un **notch virtual** centrado arriba:
funciona igual.

## Características

### Agentes de IA en vivo (16)

Monitoriza lazándose solo, por procesos y archivos de sesión locales — sin
Screen Recording, sin red y sin tocar tus sesiones:

Claude Code · Codex · Cursor · GitHub Copilot · Antigravity · Gemini CLI ·
OpenCode · Kilo · Pi · Qwen Code · Cline · Crush · Hermes Agent · Kimi Code ·
Grok · Droid

- **Estados por agente:** `working` (trabajando), `waiting` (te necesita),
  `done` (ha terminado), `crashed` (sesión reciente, proceso muerto) e `idle`,
  con % de CPU, proyecto, tokens y «hace cuánto» en las sesiones de OpenCode
  (con separación entre conversaciones principales y subagentes).
- **Responder sin salir del notch:** Allow (aprueba con un clic), Responder…
  (escribe y envía; en iTerm entra directo, en el resto cae en el campo o en
  el portapapeles con degradado documentado) y Abrir (trae su ventana).
- **Auto-send opcional:** con permiso de Accesibilidad, la respuesta se envía
  sola con Enter.
- **Avisos con calma:** píldora al terminar la petición completa (no por
  subagente), silencio por agente durante 1 h, enfriamiento entre avisos y
  posponer avisos 5/30/60 minutos. Solo avisa de agentes que lanzaste tú.
- **Mensajes de WhatsApp y Telegram** como píldora expandible en el notch
  (los lee por Accesibilidad, solo si lo activas).

### Shelf — estantería temporal

Arrastra archivos (o capturas de pantalla, que entran solas) al notch y
quedan **kept for a day**: a las 24 h se retiran solos, el original nunca se
toca. Por archivo: miniatura, **AirDrop**, comprimir en **Zip**, convertir a
**JPG**, pasar a **PDF**, ver, copiar la ruta y **entregarlo a un agente**
(«To agent»). Las imágenes llevan **OCR local (Vision)** para que puedas
buscar por el texto de tus capturas. Un muñeco geométrico con ojos que
parpadean celebra cada entrega.

### Terminal integrada

Shells reales con emulador VT100/xterm (SwiftTerm + PTY — no es una
imitación): abre, cierra y trabaja sin salir del panel, con botones directos
para lanzar `opencode`, `claude`, `codex` o `gemini`. Las terminales se
cierran al salir de la app.

### Focus — timer, cronómetro y keep awake

- **Timer** con anillo grande, presets (15/25/50/90) y minutos a medida,
  **cronómetro**, modo Pomodoro y descanso de ojos al terminar.
- **Keep awake** con cuenta atrás o modos ∞/Auto: evita el reposo de la
  **pantalla** y/o del **salvapantallas**, a tu elección.
- **Modo examen:** silencia píldoras y avisos externos mientras rindes; al
  salir te dice cuántos avisos se silenciaron.

### Mac — mediciones, procesos, servidores y limpieza

- **MEDICIONES:** anillos en vivo de CPU (núcleos E·P y pico), memoria
  (usada/total, presión y swap), batería (carga, salud, ciclos, potencia y
  tiempo restante) y almacenamiento, con gráfica de las últimas 24 h.
- **Qué carga el Mac:** top de procesos con PID, memoria y usuario; toca uno
  para ver el detalle y **terminarlo**.
- **Agent Servers:** puertos en escucha ya mapeados a su agente.
- **LIMPIEZA por niveles** — seguro (temporales y logs), «se re-descarga»
  (cachés de Puppeteer, Playwright, Serena, Codegraph…), destructivo (vacuum
  de la base de OpenCode sin perder sesiones, worktrees limpios, ficheros
  enormes con borrado definitivo y doble confirmación). «Limpiar todo» jamás
  toca lo destructivo, y solo corre con todo parado.

### Servidores

Vista dedicada de los servicios locales: comprueba **si cada puerto está
abierto o cerrado de verdad**, dice si da a la red local o solo a localhost,
qué lo sirve (Next.js, Postgres…) y en qué carpeta vive. Buscador por
puerto/proceso, orden, detalle y **Abrir/Cerrar** con confirmación.

### Tiempo

Hora local y parte completo vía **Open-Meteo (sin clave ni registro)**:
temperatura, estado, viento, humedad, máx/mín, próximas 12 h y 5 días, en
ºC o ºF. Usa tu ubicación (solo si la concedes), la ciudad que busques (se
recuerda) o la zona horaria del sistema. Con el notch cerrado, la tira muestra
**el icono del parte a la izquierda y la temperatura a la derecha** (se
refresca cada 15 min).

### Música

Reproductor para **Music.app y Spotify**: carátula con el vinilo asomando,
título, barra de progreso y controles ⏮ ▶/⏸ ⏭. Mientras suena, **todo el
panel se tiñe con el color dominante de la carátula**, el notch cerrado se
envuelve en un aura de ese color y al cambiar de canción sale la píldora con
la miniatura. En Music.app puedes guardar en Favoritas y añadir a listas
(existentes o nuevas) desde el propio panel; en Spotify, abrir el tema con un
toque.

### Agenda y Tareas

- **Agenda:** tus eventos de Calendario de Apple (iCloud; Google y Outlook
  aparecen vía Cuentas de Internet del sistema), con cuenta atrás hasta el
  próximo evento y la agenda del día.
- **Tareas personales** (sin agentes): calendario mensual con puntos por día,
  filtro al tocar un día, *quick-add* (Hoy/Mañana), secciones En curso /
  Pendientes / Hechas / Archivadas, y recordatorios con fecha + aviso a tu
  elección (píldora, sistema, ambas o nada; el planificador avisa una sola vez).

### Notas y portapapeles

- **Nota rápida:** tapa, escribe, Enter. Se guarda en local
  (`~/NOTCH-notes/notes.md`), puede ir también a tu *daily note* de Obsidian
  si configuras el vault, o a Notas de Apple con un botón. El atajo de nota
  rápida (⌥ derecho) se puede activar/desactivar en Ajustes → Atajos.
- **Portapapeles estilo Win+V:** historial **solo en memoria** (se borra al
  salir), popup junto al cursor — arrastrable, con buscador (`/`), fijar
  entradas (sobreviven a «Vaciar» y al tope), borrar por fila y hora en cada
  elemento; navegación ↑ ↓ + Enter, 1–8 y Esc. Auto-pegar opcional.

### Actividad

Tu historial local como **heatmap de 12 semanas** (mensual y con leyenda
Menos/Más): total, racha actual y mejor marca, media diaria por periodos
(día/semana/mes) y **ranking por agente** con barras proporcionales.

### Lanzador global y paleta de comandos

- **Lanzador:** busca apps, archivos recientes, calcula al momento y busca en
  tus notas, tareas, portapapeles e historial de agentes. Todo local.
- **Paleta de comandos (⌘K):** busca pestañas y acciones y ejecútalas sin
  levantar las manos del teclado.

### Atajos globales a tu medida

Siete acciones con **atajo asignable** (acorde completo tipo ⌘⌥V, o doble
toque de una sola tecla): portapapeles, abrir/cerrar panel, paleta de
comandos, modo examen, temporizador, mantener despierto y ajustes. Las teclas
duplicadas se marcan en ámbar. Además, **App Intents** para usar NOTCH desde
Atajos de macOS, con botón «Crear atajos» que abre la app Atajos con las
acciones listas para encadenar.

### Ajustes y actualizaciones

Ventana propia (760 pt) con buscador y módulos numerados — General,
Apariencia, Comportamiento, Atajos, Avisos, Guía de permisos, Conexiones y
Datos, más Novedades, Privacidad y Condiciones:

- **Asistente guiado de permisos:** pide cada permiso con el diálogo del
  sistema, uno a uno, con una simulación animada de para qué sirve.
- Idioma de la interfaz en **español, inglés, francés o alemán**; color de
  acento, opacidad y tamaño máximo del panel; retardo de apertura por hover;
  abrir al iniciar sesión («login item»).
- **Actualizaciones automáticas:** comprueba GitHub y, si hay un zip más
  nuevo, lo instala y relanza. La pantalla de **Novedades** es su changelog
  por versión, dentro de la app.
- En macOS 26 el panel y los avisos usan el **Liquid Glass real** del sistema.

## Requisitos

- **macOS 14 Sonoma o posterior** (Apple silicon o Intel).
- Opcional: uno o varios agentes instalados de la lista anterior (NOTCH
  funciona igual sin ninguno: timer, música, clima, notas…).
- El notch físico es **opcional**: sin él, NOTCH dibuja un notch virtual.
- Para compilar: Xcode con Swift 5.9+ (el paquete así lo declara) o las
  Command Line Tools equivalentes.

## Instalación

Dos formas oficiales, con el manual completo en
[`docs/INSTALL.md`](docs/INSTALL.md):

**Forma 1 — desde el zip (usuario final).** Descarga `NOTCH.zip` del
[último release](https://github.com/adrian-9559/NOTCH/releases), ábrelo,
arrastra `NotchApp.app` a **Aplicaciones** y ábrelo. Con el repo clonado,
puedes automatizarlo:

```sh
git clone https://github.com/adrian-9559/NOTCH.git
cd NOTCH
sh Scripts/install.sh
```

**Forma 2 — build local (sin cuenta Apple).**

```sh
Scripts/make-release.sh --local
```

Quedan `dist/NotchApp.app` y `dist/NOTCH.zip` (firmado ad-hoc: la primera vez
hay que hacer **clic derecho → Abrir**). La forma notarizada para repartirla
(`Scripts/make-release.sh` a secas, con `Scripts/notary-setup.sh` una sola
vez) está en el manual de instalación.

## Primer uso

1. Abre NOTCH: aparece **`● NOTCH`** en la barra de menús (con contador
   `(N)` cuando hay agentes activos).
2. Pasa el ratón por el centro superior de la pantalla para desplegar el
   panel, o elige **Abrir notch** en su menú.
3. Los permisos son **opcionales y granulares** — sin uno, esa función no
   corre y el resto sigue igual:

| Permiso | Para qué | Dónde |
|---|---|---|
| Accesibilidad | Auto-responder a agentes y leer banners de WhatsApp/Telegram | Privacidad y seguridad → Accesibilidad |
| Calendario | Agenda y eventos en Tareas | Privacidad y seguridad → Calendario |
| Notificaciones | Avisos de recordatorios de tareas | Privacidad y seguridad → Notificaciones |
| Monitoreo de entrada *(opcional)* | Atajo global del portapapeles | Privacidad y seguridad → Entrada |
| Acceso total a disco *(opcional)* | La limpieza mide también Papelera y Descargas | Privacidad y seguridad → Acceso total a disco |

En **Ajustes → Avisos** una fila te dice en verde o ámbar si falta alguno, y
el **Asistente de permisos** te los pide todos uno a uno. Para desinstalar:
borra la app, `~/Library/Application Support/NOTCH` y, si quieres,
`tccutil reset All com.notch.dev` (detalle en el manual de instalación).

## Atajos de teclado

| Atajo | Acción |
|---|---|
| `⌘K` | Paleta de comandos (pestañas y acciones) |
| `⌘,` | Ajustes |
| **Doble toque de ⌘ derecho** | Popup del portapapeles (legado por defecto; asignable a cualquier acorde) |
| `⌥` derecho | Nota rápida (activable en Ajustes → Atajos) |
| Hover en el notch | Abre el panel (con retardo configurable 0–3 s) |

Y las siete acciones asignables (portapapeles, panel, paleta, modo examen,
temporizador, keep-awake y ajustes) aceptan **acordes completos** — por
ejemplo `⌘⌥V` para el portapapeles — pulsando la combinación al asignarla en
Ajustes → Atajos. Dentro del popup del portapapeles: ↑ ↓ mover, `↵` elegir,
`1`–`8` saltar a una entrada, `/` buscar y `Esc` cerrar.

## Cómo detecta a los agentes

Sin Screen Recording y sin red: combina procesos vivos y archivos de sesión
locales con actividad reciente. El estado sale de una heurística simple —
`working` (CPU alta o actividad < 60 s), `waiting` (patrón de
aprobación/pregunta en el log reciente), `done` (quieto > 5 min), `crashed`
(sesión reciente sin proceso) e `idle` el resto.

<details>
<summary>Rutas de sesión que lee (por agente)</summary>

- **Claude Code:** `~/.claude/sessions`, `~/.claude/ide`, `~/.claude.json`
- **Codex:** `~/.codex/logs_2.sqlite`, `~/.codex/state_5.sqlite`, `~/.codex/ipc`
- **Copilot:** `~/.copilot/session-state`, `~/.copilot/logs`
- **OpenCode:** `~/.local/share/opencode/opencode.db`, `~/.local/share/opencode/shell`
- **Cursor/VS Code:** `~/Library/Application Support/Code/User/workspaceStorage`
- **Resto** (Gemini, Qwen, Cline, Crush, Hermes, Kimi, Grok, Droid,
  Antigravity, Kilo, Pi): su carpeta en `~/.*` + nombre de proceso; si no
  existe, degrada a detección por proceso.

</details>

Si instalas un CLI de IA que NOTCH aún no conoce, lo audita en su registro
`NOTCH-UNMAPPED` (ver la guía de usuario, «Solución de problemas»).

## Privacidad

- **Nada sale de tu Mac:** sin cuentas, sin analítica, sin telemetría ni
  servicios propios. Historial y tareas viven en
  `~/Library/Application Support/NOTCH`, las notas en `~/NOTCH-notes`, los
  ajustes en las preferencias de la app y el portapapeles solo en memoria.
- La **única petición de red propia** es el parte del tiempo a
  `api.open-meteo.com` (sin clave, sin registro, sin identificadores) y la
  comprobación de actualizaciones contra los releases de este repo.
- Los permisos son opt-in, los pide siempre macOS y se revocan en
  Ajustes del sistema → Privacidad; sin ellos NOTCH degrada sin romperse
  (por ejemplo, el reply se copia y pegas tú con `⌘V`).

## Estructura del proyecto

```
Sources/NotchCore/    # Motor puro (solo Foundation, sin AppKit): tipos de agente,
                      # detectores, MonitorEngine, geometría/hover del notch,
                      # reglas del limpiador. Testeado en Tests/NotchCoreTests.
Sources/NotchApp/     # La app (AppKit/SwiftUI, macOS 14+): SessionStore como
                      # fuente de verdad, ventana del notch, pestañas
                      # (Shelf, Terminal, Focus, Mac, Servidores, Tiempo,
                      # Agenda, Lanzador, Actividad, Agentes, Música,
                      # Notas, Tareas), avisos, atajos, ajustes y actualizador.
Tests/NotchCoreTests/ # Tests del motor (87): detección, layouts, atajos…
Scripts/              # dev-build (firma estable), install, make-release, notary-setup
.github/workflows/    # CI: swift build + swift test en macos-15 con Xcode 26
docs/                 # INSTALL.md · USER_GUIDE.md · DEVELOPER.md · screenshots/
```

La regla de dependencias es estricta: `NotchApp → NotchCore`, y **nada en
Core importa AppKit**. La UI nunca lee el motor directamente: todo pasa por
`SessionStore`.

## Desarrollo

```sh
swift build
swift test
swift run NotchApp -- --monitor-once   # imprime los agentes que ve el motor y sale
Scripts/dev-build.sh mac               # build + firma estable + abre en la pestaña Mac
```

La app de desarrollo se firma con requisito estable
(`designated => identifier "com.notch.dev"`) para que macOS conserve los
permisos entre builds. Banderas útiles al lanzarla:

| Bandera | Qué hace |
|---|---|
| `--open --tab <id>` | Abre el panel en la pestaña indicada (`agents`, `shelf`, `mac`…) |
| `--settings [--settings-page <id>]` | Abre Ajustes (y salta a un apartado) |
| `--clipboard` | Muestra el popup del portapapeles |
| `--screenshot <ruta.png>` | Captura la pantalla a ese PNG a los 3 s |
| `--check-update` | Comprueba GitHub por el mismo camino que el botón de actualización |

### Modelo de ramas

```
main                  # estable, lo publicado (protegida)
develop               # integración, TODO nace de aquí (protegida)
  feature/<nombre>    # funcionalidad nueva
  fix/<nombre>        # arreglo
```

Ambas ramas largas están protegidas en GitHub (ruleset): **solo se entra por
pull request, con el check `build` de CI en verde y la rama actualizada**;
sin force-push ni borrado. Cada cambio sube de versión (`AppVersion.current`
es la única fuente) y deja su entrada en Novedades: parche para `fix/*`,
menor para `feature/*`. El detalle completo está en
[`docs/DEVELOPER.md`](docs/DEVELOPER.md) — lectura obligatoria antes del
primer commit.

## Documentación

- [**Manual de instalación**](docs/INSTALL.md) — zip notarizado o build local,
  permisos, actualizar y desinstalar.
- [**Guía de usuario**](docs/USER_GUIDE.md) — el notch, las pestañas, la
  shelf, las minis y la privacidad, con solución de problemas.
- [**Guía de desarrollo**](docs/DEVELOPER.md) — arquitectura, tests, cómo
  añadir un agente nuevo y el versionado continuo.
- Dentro de la app: **Ajustes → Novedades** (changelog por versión).

## Problemas frecuentes

- **«NOTCH está dañado» al abrirlo:** es el zip local sin notarizar — clic
  derecho → Abrir la primera vez (o usa el zip de un release).
- **No veo a mi agente:** comprueba que su proceso corre y que tiene archivos
  de sesión recientes; `swift run NotchApp -- --monitor-once` muestra qué ve
  el motor.
- **El reply no llega solo:** sin Accesibilidad el texto queda en el
  portapapeles; pega con `⌘V` en la ventana del agente.
- **Doble ⌘ no abre el portapapeles:** necesita Monitorización de entrada;
  en el popup de Notas puedes usar el historial en su lugar.

El resto está en el [manual de instalación](docs/INSTALL.md#6-problemas-frecuentes).

## Licencia

NOTCH se distribuye bajo la **licencia MIT** — consulta [`LICENSE`](LICENSE).
Copyright © 2026 Adrián Escribano Pérez.

La tipografía Departure Mono empaquetada en la app se distribuye bajo la
SIL Open Font License 1.1 (ver `Sources/NotchApp/Resources/OFL-DepartureMono.txt`)
y el emulador de terminal es [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

NOTCH no está afiliado ni respaldado por los fabricantes de los agentes
monitorizados (Anthropic, OpenAI, Cursor, GitHub, Google…); sus marcas
pertenecen a sus respectivos dueños.

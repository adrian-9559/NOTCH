# NOTCH — Manual de instalación

Dos formas de instalarlo. Elige según para quién lo prepares:

| | **Forma 1 — desde el zip** | **Forma 2 — build local** |
|---|---|---|
| Para quién | Cualquier usuario final | Tú, o pruebas rápidas |
| Cuenta Apple | Solo la necesita **quien fabrica** el zip (Developer ID) | **Ninguna** |
| Gatekeeper | Abre directamente (notarizado) | Hay que hacer **clic derecho → Abrir** la primera vez |
| Comando | `Scripts/make-release.sh` | `Scripts/make-release.sh --local` |

**Requisitos comunes**

- macOS 14 Sonoma o posterior (Apple silicon o Intel).
- El notch físico es **opcional**: en Macs sin muesca NOTCH dibuja un notch virtual.
- Nada más: sin cuentas, sin telemetría, sin dependencias que instalar.

---

## Forma 1 — Instalar desde el zip (recomendada)

### 1.1 · Fabricar el zip (quien lo reparte)

Una sola vez, crear las credenciales de notarización:

```sh
Scripts/notary-setup.sh
```

> Pide certificado **«Developer ID Application»** (Apple Developer Program,
> cuenta de pago) y guarda las credenciales en el llavero. El script te
> dice exactamente qué crear si no lo tienes.

Compilar, firmar, **notarizar** y empaquetar:

```sh
Scripts/make-release.sh
```

Salen dos artefactos en `dist/`:

- `dist/NOTCH.zip` — el que se reparte (3,6 MB, ya sellado por Apple).
- `dist/NotchApp.app` — la app ya instalable.

### 1.2 · Instalar (usuario final)

1. Descarga `NOTCH.zip` (release de GitHub, AirDrop, USB…).
2. Ábrelo: se extrae `NOTCH.app`.
3. **Arrástralo a `/Applications`**.
4. Ábrelo desde Launchpad, Spotlight o Aplicaciones.

Aparece el indicador **`● NOTCH`** en la barra de menús; el notch queda
listo. La primera vez macOS pedirá los permisos (ver §3).

#### Variante automática

Con el repo clonado, un solo comando descarga el último release y lo deja
listo para arrastrar:

```sh
git clone https://github.com/adrian-9559/NOTCH.git
cd NOTCH
sh Scripts/install.sh
```

---

## Forma 2 — Build local (sin cuenta Apple)

Sirve para usarlo en tu propio Mac o para pasárselo a alguien sin pasar
por Apple Developer. La app se firma **ad-hoc**, así que Gatekeeper la
marca como no identificada.

```sh
Scripts/make-release.sh --local
```

Eso compila en **Release** y deja `dist/NOTCH.zip` + `dist/NotchApp.app`.

### En el Mac de destino

1. Extrae el zip y mueve `NOTCH.app` a `/Applications`.
2. **Primera apertura: clic derecho → Abrir → Abrir** (o dos clics
   izquierdos y «Abrir» en el diálogo). Con eso macOS deja de avisar.
3. A partir de ahí se abre normal desde Launchpad o Spotlight.

> **Si lo pasas por USB o AirDrop** a veces no lleva cuarentena y abre
> directamente sin el paso2.

### Solo para desarrollo (compilar en caliente)

```sh
Scripts/dev-build.sh        # build + copia + firma estable + abre
Scripts/dev-build.sh mac    # …abriendo directamente la pestaña Mac
swift test                  #71 tests
```

---

## 3 · Permisos que pide la primera vez

Todo es local y cada permiso es opcional: sin él, esa función no corre,
pero el resto sigue igual.

| Permiso | Para qué | Dónde concederlo |
|---|---|---|
| **Control de accesibilidad** | Leer los banners de WhatsApp/Telegram y auto-responder a los agentes | Privacidad y seguridad → Control de accesibilidad → **NOTCH** |
| **Grabación de pantalla** | NOTCH capta la pantalla él mismo (verificación de interfaz) | Privacidad y seguridad → Grabación de pantalla → **NOTCH** |
| **Calendario** | Pestaña Agenda y recordatorios | Privacidad y seguridad → Calendario → **NOTCH** |
| **Notificaciones** | Píldoras de recordatorios de tareas | Privacidad y seguridad → Notificaciones → **NOTCH** |
| **Acceso total a disco** *(opcional)* | LIMPIEZA mide también Papelera y Descargas | Privacidad y seguridad → Acceso total a disco → **NOTCH** |
| **Monitoreo de entrada** *(opcional)* | Atajo global del portapapeles | Privacidad y seguridad → Monitoreo de entrada → **NOTCH** |

**Atajo:** en **Ajustes → Avisos** hay una fila que te dice en verde o
ámbar si falta alguno, con botón **«Dar permiso»** que abre exactamente
el panel de sistema correspondiente.

> Si macOS pide «reiniciar la app» tras conceder, cierra NOTCH y ábrelo
> otra vez (Ajustes → pie → **Terminar NOTCH**, y vuelve a abrirlo).

---

## 4 · Actualizar

1. Fabrica (o descarga) el nuevo `NOTCH.zip`.
2. Sustituye `NOTCH.app` en `/Applications` por la nueva.
3. Ábrelo.

**Los permisos se conservan**: la app está firmada con requisito estable
`designated => identifier "com.notch.dev"`, así que macOS la reconoce
como la misma aplicación aunque cambie el build.

---

## 5 · Desinstalar

```sh
rm -rf /Applications/NOTCH.app
rm -rf ~/Library/"Application Support"/NOTCH     # datos, historial, tareas
tccutil reset All com.notch.dev                  # opcional: borra los permisos
```

---

## 6 · Problemas frecuentes

**«NOTCH está dañado» / «no viene de un desarrollador identificado»**
→ Es el zip **local (Forma 2)**: clic derecho → Abrir. Si quieres que
abra sin avisos, rehaz el release con `Scripts/make-release.sh` (Forma 1).

**«Se me cierra solo»**
→ Mira el último informe:

```sh
ls -t ~/Library/Logs/DiagnosticReports/NotchApp-*.ips | head -1
```

y pásamelo: el `Exception Type` y los primeros frames dicen dónde revienta.

**Concedí un permiso y sigue pidiéndolo**
→ Cierra NOTCH (`Terminar NOTCH` en su pie de Ajustes) y ábrelo otra vez:
macOS solo aplica el cambio al arrancar el proceso responsable.

**No aparece el notch**
→ Pasa el ratón por el centro superior de la pantalla. Si no, abre el menú
`● NOTCH` → Ajustes → **Comportamiento** → «Abrir al pasar el ratón».

**Limpieza: dice «FDA» en una fila**
→ El sistema protege esa ruta: necesita **Acceso total a disco** (§3).

---

## 7 · Más documentación

- [Guía de usuario](USER_GUIDE.md) — notch, pestañas, shelf, minis, privacidad.
- [Guía de desarrollo](DEVELOPER.md) — arquitectura, tests y modelo de ramas.
- `NotchNews` en Ajustes → **Novedades**: changelog completo por versión.

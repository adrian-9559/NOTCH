#!/bin/bash
# Build + copia + FIRMA ESTABLE para desarrollo local.
#
# Por qué importa la firma: TCC guarda el "designated requirement" de
# la app para decidir de quién son los permisos (carpetas, accesibilidad,
# grabación). Con la firma adhoc por defecto ese requisito es el cdhash
# del binario, que CAMBIA EN CADA BUILD: macOS ve una app nueva cada vez
# y vuelve a pedir todos los permisos.
#
# Con `designated => identifier "com.notch.dev"` el requisito no cambia
# entre builds, así que se concede una vez y se queda concedido.
#
# Uso:  Scripts/dev-build.sh [pestaña]      (por defecto: shelf)
set -euo pipefail
cd "$(dirname "$0")/.."

APP=".build/out/Products/Debug/NotchApp.app"
EXE="$APP/Contents/MacOS/NotchApp"
TAB="${1:-shelf}"

swift build

# El bundle de recursos debe vivir en Contents/Resources (que es donde
# lo busca Bundle.module, primer candidato) y NO en la raíz del .app:
# en la raíz codesign no puede sellarlo y la firma FALLA con
# "unsealed contents present in the bundle root".
# Van TODOS los bundles (NotchApp y NotchCore): si falta uno, la app
# revienta al acceder a sus recursos.
for b in "$APP"/NOTCH_*.bundle; do
  [ -d "$b" ] || continue
  mkdir -p "$APP/Contents/Resources"
  mv "$b" "$APP/Contents/Resources/"
done
# Los bundles de librerías (NOTCH_NotchCore.bundle) los deja SPM en la
# carpeta de build, NO dentro del .app: también van a Resources.
for b in .build/out/Products/Debug/NOTCH_*.bundle; do
  [ -d "$b" ] || continue
  mkdir -p "$APP/Contents/Resources"
  cp -R "$b" "$APP/Contents/Resources/"
done

cp .build/out/Products/Debug/NotchApp "$EXE"

# Identificador y requisito estables: sin esto, cada build caduca los
# permisos concedidos y la app vuelve a pedirlos todo el rato.
codesign --force --sign - \
  --identifier com.notch.dev \
  --requirements '=designated => identifier "com.notch.dev"' \
  "$APP"

codesign --verify --strict "$APP"

pkill -x NotchApp 2>/dev/null || true
sleep 1
open "$APP" --args --open --tab "$TAB"

echo "OK  requisito: $(codesign -d -r- "$APP" 2>&1 | tail -n 1)"

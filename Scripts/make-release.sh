#!/bin/bash
# Compila NOTCH en Release y lo empaqueta como .app + .zip.
#
#   Scripts/make-release.sh --local   → ad-hoc, SIN cuenta Apple.
#                                       Sirve para USB o para que el
#                                       receptor haga UN clic derecho
#                                       → Abrir la primera vez.
#   Scripts/make-release.sh           → Developer ID + notarización:
#                                       abre del tirón en cualquier Mac.
#
# El modo completo necesita (solo la primera vez):
#   Scripts/notary-setup.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP_ID="com.notch.dev"
TEMPLATE=".build/out/Products/Debug/NotchApp.app"
RELEASE_BIN=".build/out/Products/Release/NotchApp"
OUT_DIR="dist"
APP="$OUT_DIR/NotchApp.app"
ZIP="$OUT_DIR/NOTCH.zip"
PROFILE="${NOTCH_NOTARY_PROFILE:-notch}"
LOCAL=0
[ "${1:-}" = "--local" ] && LOCAL=1

fail() { echo "✗ $*" >&2; exit 1; }

# ── 0. requisitos (solo el modo completo) ────────────────────────
IDENTITY=""
if [ "$LOCAL" -eq 0 ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)
    [ -n "$IDENTITY" ] || fail "no hay certificado «Developer ID Application».
  Ejecuta primero:  Scripts/notary-setup.sh
  (o usa  Scripts/make-release.sh --local  si no quieres cuenta Apple)"
    xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
        || fail "faltan credenciales de notarización.
  Ejecuta primero:  Scripts/notary-setup.sh"
fi

# ── 1. Release ───────────────────────────────────────────────────
echo "→ compilando Release…"
swift build -c release

# ── 2. montar el .app ────────────────────────────────────────────
echo "→ montando $APP …"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$TEMPLATE/Contents/Info.plist" "$APP/Contents/Info.plist"
cp "$RELEASE_BIN" "$APP/Contents/MacOS/NotchApp"
chmod +x "$APP/Contents/MacOS/NotchApp"

# Bundle de recursos (fuentes + reglas del limpiador): Bundle.module
# lo busca PRIMERO en Contents/Resources, así que ahí es donde debe
# vivir. Van TODOS: NotchApp (fuentes) y NotchCore (JSON de reglas);
# si falta uno, la app revienta al tocarlo.
for B in .build/out/Products/Release/NOTCH_*.bundle .build/out/Products/Debug/NOTCH_*.bundle; do
    [ -d "$B" ] || continue
    cp -R "$B" "$APP/Contents/Resources/"
done
ls -d "$APP/Contents/Resources/"NOTCH_*.bundle >/dev/null 2>&1 \
    || fail "no encuentro ningún NOTCH_*.bundle (faltan recursos)"

# ── 3. firmar ────────────────────────────────────────────────────
if [ "$LOCAL" -eq 1 ]; then
    echo "→ firmando ad-hoc (requisito estable: abre tras un clic derecho)"
    codesign --force --sign - \
        --identifier "$APP_ID" \
        --requirements "=designated => identifier \"$APP_ID\"" \
        "$APP"
else
    echo "→ firmando con: $IDENTITY"
    # --options runtime y --timestamp son OBLIGATORIOS para notarizar.
    codesign --force --options runtime --timestamp \
        --sign "$IDENTITY" \
        --identifier "$APP_ID" \
        --requirements "=designated => identifier \"$APP_ID\"" \
        "$APP"
fi
codesign --verify --strict "$APP"

# ── 4. zip ───────────────────────────────────────────────────────
echo "→ empaquetando…"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# ── 5. notarizar + pegar ticket (solo modo completo) ─────────────
if [ "$LOCAL" -eq 0 ]; then
    echo "→ notarizando (esto tarda)…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
    echo "→ pegando el ticket (staple)…"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    rm -f "$ZIP"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
fi

echo
echo "OK   $APP"
echo "OK   $ZIP   ($(du -h "$ZIP" | cut -f1))"
echo "     $(codesign -d -r- "$APP" 2>&1 | tail -n 1)"
echo
if [ "$LOCAL" -eq 1 ]; then
    echo "Modo LOCAL (sin cuenta Apple): en el otro Mac la primera vez"
    echo "  hay que hacer clic derecho → Abrir → Abrir. Después abre"
    echo "  normal. Si lo pasas por PENDRIVE ni eso: los archivos de"
    echo "  medios extraíbles no reciben cuarentena."
else
    echo "Notarizado: se abre del tirón en cualquier Mac."
fi

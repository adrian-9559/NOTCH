#!/bin/bash
# Configuración ÚNICA para poder notarizar NOTCH.
#   Scripts/notary-setup.sh
#
# Comprueba que exista el certificado «Developer ID Application»,
# muestra tu Team ID (lo necesitarás) y guarda las credenciales de
# notarización en el llavero. Después ya no hay que volver a tocarlo:
#
#   Scripts/make-release.sh        → build + firma + notariza + zip
set -euo pipefail

PROFILE="${NOTCH_NOTARY_PROFILE:-notch}"

fail() { echo "✗ $*" >&2; exit 1; }

# ── 1. certificado ───────────────────────────────────────────────
LINE=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)

if [ -z "$LINE" ]; then
    cat >&2 <<'EOF'
✗ No tienes el certificado «Developer ID Application».

  1. Xcode → Settings → Accounts → + → entra con tu Apple ID
     (necesitas cuenta de pago, Apple Developer Program)
  2. Con la cuenta añadida: Manage Certificates → + →
     «Developer ID Application»
  3. Vuelve a ejecutar este script

  Si Xcode no te ofrece «Developer ID Application» en el paso 2,
  créalo desde el navegador:
     developer.apple.com/account → Certificates → +
     → Developer ID Application
  (pide un CSR: Keychain Access → Certificate Assistant →
   Request a Certificate From a Authority)
EOF
    exit 1
fi

TEAM=$(printf '%s' "$LINE" | sed -n 's/.*(\(.*\))$/\1/p')
echo "✓ certificado: $LINE"
echo "  Team ID:      ${TEAM:-?}   ← lo pide el paso siguiente"
echo

# ── 2. credenciales de notarización ──────────────────────────────
if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo "✓ credenciales ya guardadas (perfil «$PROFILE»): nada que hacer."
else
    echo "→ guardar credenciales de notarización. Pedirá:"
    echo "     • Apple ID (el mismo del paso 1)"
    echo "     • Contraseña de la APP — NO la de tu cuenta."
    echo "       Se crea en:  appleid.apple.com → Sign-In and Security"
    echo "                    → App-Specific Passwords"
    echo "     • Team ID:     ${TEAM:-el de tu cuenta}"
    echo
    xcrun notarytool store-credentials "$PROFILE" \
        || fail "no se guardaron las credenciales."
    echo
    echo "✓ listo. Ahora ejecuta:  Scripts/make-release.sh"
fi

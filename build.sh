#!/usr/bin/env bash
# ==============================================================================
# PixelBoard (fork seguro) - Compila los parches desde el codigo fuente, parchea
# tu Gboard SIN conexion a internet y lo firma con TU clave.
#
# Basado en PixelBoard de Akshay Kadam (https://github.com/Akshayykadam/PixelBoard).
#
# Antes, una sola vez:  tools/build-deps.sh   (compila Morphe y sus herramientas)
#
# Uso:  ./build.sh <gboard.apk | gboard.apks | carpeta_con_splits>
#
# Variables (con sus valores por defecto):
#   PIXELBOARD_WORK            /mnt/datos/pixelboard   (donde dejo build-deps.sh todo)
#   PIXELBOARD_KEYSTORE        ~/.local/share/pixelboard-fork/geol-pixelboard.p12
#   PIXELBOARD_KEY_ALIAS       geol
#   PIXELBOARD_KEYSTORE_PASS_FILE  <carpeta del keystore>/clave.txt
#   JAVA_HOME_17               /usr/lib/jvm/java-17-openjdk  (compilar)
#   JAVA_HOME_PATCH            /usr/lib/jvm/java-25-openjdk  (parchear, Java 21+)
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [[ $# -ne 1 || "$1" == "-h" || "$1" == "--help" ]]; then
    sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
fi
INPUT="$(realpath "$1")"

WORK="${PIXELBOARD_WORK:-/mnt/datos/pixelboard}"
export M2="$WORK/m2"
export GRADLE_USER_HOME="$WORK/gradle-home"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
JAVA17="${JAVA_HOME_17:-/usr/lib/jvm/java-17-openjdk}"
JAVA_PATCH="${JAVA_HOME_PATCH:-/usr/lib/jvm/java-25-openjdk}"
PATCHER_JAR="$WORK/deps/desktop/morphe-desktop/build/libs/morphe-desktop-1.16.0-all.jar"

KEYSTORE="${PIXELBOARD_KEYSTORE:-$HOME/.local/share/pixelboard-fork/geol-pixelboard.p12}"
export PIXELBOARD_KEY_ALIAS="${PIXELBOARD_KEY_ALIAS:-geol}"
PASS_FILE="${PIXELBOARD_KEYSTORE_PASS_FILE:-$(dirname "$KEYSTORE")/clave.txt}"

# --- Comprobaciones -----------------------------------------------------------
[[ -f "$PATCHER_JAR" ]] || { echo "❌ Falta el parcheador. Ejecuta primero: tools/build-deps.sh"; exit 1; }
[[ -f "$KEYSTORE" ]]    || { echo "❌ No encuentro tu clave de firma: $KEYSTORE"; exit 1; }
[[ -f "$PASS_FILE" ]]   || { echo "❌ No encuentro la contraseña de la clave: $PASS_FILE"; exit 1; }
[[ -x "$JAVA17/bin/java" && -x "$JAVA_PATCH/bin/java" ]] || { echo "❌ Falta Java 17 o Java 21+"; exit 1; }
export PIXELBOARD_KEYSTORE_PASS="$(cat "$PASS_FILE")"

# --- 1. Compilar los parches desde el codigo fuente ---------------------------
PATCH_VERSION=$(grep -E "^version\s*=" pixelboard-patches/gradle.properties | cut -d'=' -f2 | tr -d ' ')
echo "=== 🎹 Compilando los parches desde el código fuente (v$PATCH_VERSION) ==="
(cd pixelboard-patches && JAVA_HOME="$JAVA17" ./gradlew --no-daemon -q "-Dmaven.repo.local=$M2" clean :patches:buildAndroid)
MPP="pixelboard-patches/patches/build/libs/patches-${PATCH_VERSION}.mpp"
[[ -f "$MPP" ]] || { echo "❌ No se generó $MPP"; exit 1; }

# --- 2. Preparar la entrada (un .apk, un .apks o una carpeta con splits) -----
mkdir -p output
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
if [[ -d "$INPUT" ]]; then
    echo "=== 📦 Uniendo los splits de $INPUT ==="
    python3 -I - "$INPUT" "$WORKDIR/gboard.apks" <<'EOF'
import glob, os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
apks = sorted(glob.glob(os.path.join(src, '*.apk')))
if not any(os.path.basename(a) == 'base.apk' for a in apks):
    sys.exit('❌ La carpeta debe contener base.apk')
with zipfile.ZipFile(dst, 'w', zipfile.ZIP_STORED) as z:
    for a in apks:
        z.write(a, os.path.basename(a))
EOF
    INPUT_APK="$WORKDIR/gboard.apks"
    BASE_APK="$INPUT/base.apk"
elif [[ "$INPUT" == *.apks || "$INPUT" == *.apkm || "$INPUT" == *.xapk ]]; then
    INPUT_APK="$INPUT"
    unzip -q -o "$INPUT" base.apk -d "$WORKDIR" || { echo "❌ El paquete no contiene base.apk"; exit 1; }
    BASE_APK="$WORKDIR/base.apk"
else
    INPUT_APK="$INPUT"
    BASE_APK="$INPUT"
fi

# --- 3. Parchear SIN red y firmar con tu clave --------------------------------
NONET=()
if unshare -rn true 2>/dev/null; then
    NONET=(unshare -rn)
    echo "=== 🔒 Parcheando sin conexión a internet ==="
else
    echo "⚠️  No se pudo aislar la red (unshare); el parcheo se hará con red disponible."
fi
"${NONET[@]}" "$JAVA_PATCH/bin/java" -jar "$PATCHER_JAR" patch \
    --patches="$MPP" \
    --options-file=options.json \
    --striplibs=arm64-v8a \
    --signer="$PIXELBOARD_KEY_ALIAS" \
    --keystore="$KEYSTORE" \
    --keystore-password="$PIXELBOARD_KEYSTORE_PASS" \
    --keystore-entry-alias="$PIXELBOARD_KEY_ALIAS" \
    --keystore-entry-password="$PIXELBOARD_KEYSTORE_PASS" \
    --temporary-files-path="$WORKDIR/tmp" \
    -o=output/PixelBoard-seguro.apk \
    -r=output/patching-result.json \
    "$INPUT_APK"

# --- 4. Restaurar XML originales dañados por el parcheador y volver a firmar --
python3 -I tools/sanitize_apk_resources.py output/PixelBoard-seguro.apk "$BASE_APK" "$KEYSTORE"

# --- 5. Verificar la firma ----------------------------------------------------
APKSIGNER=$(ls -d "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
"$APKSIGNER" verify --print-certs output/PixelBoard-seguro.apk | grep -E 'DN:|SHA-256'
echo "🎉 Listo: output/PixelBoard-seguro.apk"

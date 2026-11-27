#!/usr/bin/env bash
# ==============================================================================
# PixelBoard (fork seguro) - Compila desde el codigo fuente todas las herramientas
# que necesita el parcheo, sin usar ningun .jar precompilado de Morphe ni JitPack.
#
#   smali (2 versiones), ARSCLib, morphe-patcher 1.8.0 y 1.14.0,
#   morphe-patches-gradle-plugin 1.3.3, morphe-library-jvm 1.4.0, jadb 1.2.3
#   y morphe-desktop 1.16.0 (el parcheador).
#
# Todo se publica en un repositorio Maven local ($M2) y se guarda bajo $WORK.
# Las librerias de terceros (Kotlin, Guava, etc.) se bajan de Maven Central/Google.
#
# Uso:  tools/build-deps.sh [carpeta_de_trabajo]
#       (por defecto /mnt/datos/pixelboard). Requiere JDK 17, git, curl, unzip,
#       python3 y Android SDK (ANDROID_HOME).
# ==============================================================================
set -euo pipefail

FORK_TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="${1:-/mnt/datos/pixelboard}"
DEPS="$WORK/deps"
export M2="$WORK/m2"
export GRADLE_USER_HOME="$WORK/gradle-home"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
export JAVA_HOME="${JAVA_HOME_17:-/usr/lib/jvm/java-17-openjdk}"
export PATH="$JAVA_HOME/bin:$PATH"
STRIP="python3 -I $FORK_TOOLS/strip_remote_repos.py"
G=(--no-daemon -q "-Dmaven.repo.local=$M2")

mkdir -p "$DEPS" "$WORK/tools"

clone() { # clone <repo-url> <carpeta> <tag-o-commit>
    local url="$1" dir="$2" ref="$3"
    if [[ ! -d "$dir/.git" ]]; then
        git clone -q "$url" "$dir"
    fi
    git -C "$dir" -c advice.detachedHead=false checkout -q "$ref"
}

check_wrapper() { # aborta si gradle-wrapper.jar no es el oficial de su version
    local dir="$1" v local_sum official
    v=$(grep distributionUrl "$dir/gradle/wrapper/gradle-wrapper.properties" | grep -oE 'gradle-[0-9.]+' | head -1 | sed 's/gradle-//')
    local_sum=$(sha256sum < "$dir/gradle/wrapper/gradle-wrapper.jar" | cut -c1-64)
    official=$(curl -sfL "https://services.gradle.org/distributions/gradle-$v-wrapper.jar.sha256")
    if [[ "$local_sum" != "$official" ]]; then
        echo "❌ $dir: gradle-wrapper.jar no coincide con el oficial de Gradle $v" >&2
        exit 1
    fi
}

drop_gpg_signing() { # quita el bloque signing { useGpgCmd() ... } (solo publicamos en local)
    python3 -I - "$1" <<'EOF'
import re, sys
p = sys.argv[1]; s = open(p, encoding='utf-8').read()
s = re.sub(r'\nsigning \{\n(?:[^\n]*\n)*?\}\n', '\n// fork-seguro: firma GPG desactivada (solo publicacion local)\n', s)
open(p, 'w', encoding='utf-8').write(s)
EOF
}

# --- Gradle 8.5 oficial para smali (su wrapper no coincide con el oficial) -----
GRADLE85="$WORK/tools/gradle-8.5/bin/gradle"
if [[ ! -x "$GRADLE85" ]]; then
    (cd "$WORK/tools"
     curl -sfLO https://services.gradle.org/distributions/gradle-8.5-bin.zip
     echo "$(curl -sfL https://services.gradle.org/distributions/gradle-8.5-bin.zip.sha256)  gradle-8.5-bin.zip" | sha256sum -c
     unzip -q -o gradle-8.5-bin.zip)
fi

# --- smali (fork de Morphe), dos versiones -----------------------------------
for v in d92701d947 d856bad65f; do
    d="$DEPS/smali-$v"
    clone https://github.com/MorpheApp/smali "$d" "$v"
    sed -i "s/^        group = 'com.android.tools.smali'$/        group = rootProject.findProperty('pubGroup') ?: 'com.android.tools.smali'/; s/^    version = parent.version$/    version = rootProject.findProperty('pubVersion') ?: parent.version/" "$d/build.gradle"
    (cd "$d" && "$GRADLE85" "${G[@]}" -PpubGroup=com.github.MorpheApp.smali -PpubVersion="$v" publishToMavenLocal -x test -x javadoc)
    echo "✅ smali $v"
done

# --- ARSCLib ----------------------------------------------------------------
clone https://github.com/REAndroid/ARSCLib "$DEPS/ARSCLib" a28c6fb2a7
(cd "$DEPS/ARSCLib" && "$GRADLE85" "${G[@]}" -I "$FORK_TOOLS/arsclib-publish.gradle" publishToMavenLocal -x test)
echo "✅ ARSCLib"

# --- morphe-patcher 1.8.0 (para compilar los parches) ------------------------
d="$DEPS/morphe-patcher-1.8.0"
clone https://github.com/MorpheApp/morphe-patcher "$d" v1.8.0
check_wrapper "$d"; $STRIP "$d/build.gradle.kts"; drop_gpg_signing "$d/build.gradle.kts"
(cd "$d" && ./gradlew "${G[@]}" publishToMavenLocal -x test -x apiCheck)
echo "✅ morphe-patcher 1.8.0"

# --- plugin de Gradle 1.3.3 (sin inyectar jitpack ni GitHub Packages) --------
d="$DEPS/morphe-patches-gradle-plugin"
clone https://github.com/MorpheApp/morphe-patches-gradle-plugin "$d" v1.3.3
check_wrapper "$d"; $STRIP "$d/build.gradle.kts"; drop_gpg_signing "$d/build.gradle.kts"
python3 -I - "$d/src/main/kotlin/app/morphe/patches/gradle/SettingsPlugin.kt" <<'EOF'
import sys
p = sys.argv[1]; s = open(p, encoding='utf-8').read()
start = '            maven { repository -> repository.url = URI("https://jitpack.io") }'
end = '        }\n    }\n\n    /**\n     * Adds the required plugins'
if start in s:
    i = s.index(start); j = s.index(end)
    s = s[:i] + '            // fork-seguro: sin jitpack ni GitHub Packages.\n' + s[j:]
    open(p, 'w', encoding='utf-8').write(s)
EOF
(cd "$d" && ./gradlew "${G[@]}" publishToMavenLocal -x test)
echo "✅ morphe-patches-gradle-plugin 1.3.3"

# --- jadb 1.2.3 (Java puro, sin dependencias: se compila con javac) ----------
d="$DEPS/desktop/jadb"
mkdir -p "$DEPS/desktop"
clone https://github.com/MorpheApp/jadb "$d" v1.2.3
out="$WORK/build-jadb"; rm -rf "$out"; mkdir -p "$out/classes"
javac -nowarn --release 17 -d "$out/classes" $(find "$d/src" -name '*.java')
mkdir -p "$M2/app/morphe/jadb/1.2.3"
jar --create --file "$M2/app/morphe/jadb/1.2.3/jadb-1.2.3.jar" -C "$out/classes" .
cat > "$M2/app/morphe/jadb/1.2.3/jadb-1.2.3.pom" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>app.morphe</groupId>
  <artifactId>jadb</artifactId>
  <version>1.2.3</version>
</project>
EOF
echo "✅ jadb 1.2.3"

# --- morphe-patcher 1.14.0, morphe-library-jvm 1.4.0 y morphe-desktop 1.16.0 --
clone https://github.com/MorpheApp/morphe-patcher "$DEPS/desktop/morphe-patcher" v1.14.0
clone https://github.com/MorpheApp/morphe-library "$DEPS/desktop/morphe-library" v1.4.0
clone https://github.com/MorpheApp/morphe-desktop "$DEPS/desktop/morphe-desktop" v1.16.0
for p in morphe-patcher morphe-library morphe-desktop; do
    d="$DEPS/desktop/$p"
    check_wrapper "$d"; $STRIP "$d/build.gradle.kts" "$d/settings.gradle.kts"; drop_gpg_signing "$d/build.gradle.kts"
done
(cd "$DEPS/desktop/morphe-patcher" && ./gradlew "${G[@]}" publishToMavenLocal -x test -x apiCheck)
# Solo la parte JVM: la parte Android (root con libsu) no hace falta en el PC.
(cd "$DEPS/desktop/morphe-library" && ./gradlew "${G[@]}" --no-configuration-cache publishJvmPublicationToMavenLocal -x test)
(cd "$DEPS/desktop/morphe-desktop" && ./gradlew "${G[@]}" shadowJar -x test)
echo "✅ morphe-desktop: $DEPS/desktop/morphe-desktop/build/libs/morphe-desktop-1.16.0-all.jar"

# --- Comprobacion: nada de Morphe/JitPack descargado de internet -------------
if ls "$GRADLE_USER_HOME/caches/modules-2/files-2.1/" 2>/dev/null | grep -qiE '^app\.morphe|reandroid|MorpheApp|topjohnwu'; then
    echo "❌ Se descargo algun artefacto de Morphe/JitPack desde internet" >&2
    exit 1
fi
echo "🎉 Herramientas listas en $M2"

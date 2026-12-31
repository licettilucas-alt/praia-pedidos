#!/usr/bin/env bash
set -euo pipefail

# Script de build completo do APK Praia Pedidos para Linux/CI (sem Gradle/AndroidX)
# Uso: ./scripts/build-apk.sh
# Variáveis opcionais:
#   KEYSTORE_PATH       (padrão: ./praia-pedidos.keystore)
#   KEYSTORE_ALIAS      (padrão: praiapedidos)
#   KEYSTORE_PASS       (padrão: praia123456)
#   KEY_PASS            (padrão: valor de KEYSTORE_PASS)
#   REQUIRE_KEYSTORE=1  (falha se a keystore não existir, evitando gerar chave nova)

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_ROOT"

VERSION_CODE="$(python3 -c 'import json; print(json.load(open("version.json", encoding="utf-8"))["versionCode"])')"
VERSION_NAME="$(python3 -c 'import json; print(json.load(open("version.json", encoding="utf-8"))["versionName"])')"

echo "=========================================="
echo "  Praia Pedidos - Build APK Android v${VERSION_NAME} (code ${VERSION_CODE})"
echo "=========================================="

# 1. Localizar Android SDK
ANDROID_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/opt/android-sdk}}"
if [[ ! -d "$ANDROID_SDK" ]]; then
  echo "ERRO: Android SDK não encontrado em $ANDROID_SDK" >&2
  exit 1
fi

# Preferir android-30 / build-tools 30.0.3 (igual ao build.ps1); caso contrário usar o disponível
if [[ -f "$ANDROID_SDK/platforms/android-30/android.jar" ]]; then
  ANDROID_JAR="$ANDROID_SDK/platforms/android-30/android.jar"
  USING_SDK_30=1
else
  LATEST_PLATFORM="$(ls -1 "$ANDROID_SDK/platforms" | sort -V | tail -n 1)"
  ANDROID_JAR="$ANDROID_SDK/platforms/$LATEST_PLATFORM/android.jar"
  USING_SDK_30=0
fi

if [[ -d "$ANDROID_SDK/build-tools/30.0.3" ]]; then
  BUILD_TOOLS_DIR="$ANDROID_SDK/build-tools/30.0.3"
else
  LATEST_BT="$(ls -1 "$ANDROID_SDK/build-tools" | sort -V | tail -n 1)"
  BUILD_TOOLS_DIR="$ANDROID_SDK/build-tools/$LATEST_BT"
fi

AAPT2="$BUILD_TOOLS_DIR/aapt2"
D8_JAR="$BUILD_TOOLS_DIR/lib/d8.jar"
ZIPALIGN="$BUILD_TOOLS_DIR/zipalign"
APKSIGNER_JAR="$BUILD_TOOLS_DIR/lib/apksigner.jar"

for tool in "$AAPT2" "$D8_JAR" "$ZIPALIGN" "$APKSIGNER_JAR" "$ANDROID_JAR"; do
  if [[ ! -f "$tool" ]]; then
    echo "ERRO: Componente obrigatório do Android SDK não encontrado: $tool" >&2
    exit 1
  fi
done

echo "Usando Android SDK: $ANDROID_SDK"
echo "Usando android.jar: $ANDROID_JAR"
echo "Usando build-tools: $BUILD_TOOLS_DIR"

# 2. Preparar diretórios de build
BUILD_DIR="$PROJECT_ROOT/build"
COMPILED_RES_DIR="$BUILD_DIR/compiled_res"
GEN_DIR="$BUILD_DIR/gen"
CLASSES_DIR="$BUILD_DIR/classes"
DEX_DIR="$BUILD_DIR/dex"
APK_DIR="$BUILD_DIR/apk"
DIST_DIR="$PROJECT_ROOT/dist"

rm -rf "$BUILD_DIR"
mkdir -p "$COMPILED_RES_DIR" "$GEN_DIR" "$CLASSES_DIR" "$DEX_DIR" "$APK_DIR" "$DIST_DIR"

# 3. Carimbo automático de data e hora (horário de Brasília) em build_info.xml e version.json
BUILD_DATE="$(TZ=America/Sao_Paulo date '+%d/%m/%Y às %H:%M')"
mkdir -p "$PROJECT_ROOT/res/values"
cat > "$PROJECT_ROOT/res/values/build_info.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <string name="app_build_date">${BUILD_DATE}</string>
</resources>
EOF

python3 - "$BUILD_DATE" "$VERSION_CODE" "$VERSION_NAME" <<'PYEOF'
import json, sys
build_date, vcode, vname = sys.argv[1], int(sys.argv[2]), sys.argv[3]
with open("version.json", "r", encoding="utf-8") as f:
    data = json.load(f)
ordered = {
    "versionCode": vcode,
    "versionName": vname,
    "updatedAt": build_date,
    "apkUrl": data.get("apkUrl", "https://raw.githubusercontent.com/licettilucas-alt/praia-pedidos/main/dist/praia-pedidos-latest.apk"),
    "notes": data.get("notes", ""),
}
with open("version.json", "w", encoding="utf-8") as f:
    json.dump(ordered, f, indent=4, ensure_ascii=False)
    f.write("\n")
PYEOF
echo "Carimbo do build gravado: $BUILD_DATE"

# 4. Compilar recursos com aapt2
echo "[1/8] Compilando recursos (aapt2 compile)..."
RES_ZIP="$COMPILED_RES_DIR/res.zip"
"$AAPT2" compile --dir "$PROJECT_ROOT/res" -o "$RES_ZIP"

# 5. Linkar recursos + assets + AndroidManifest em APK base e gerar R.java
echo "[2/8] Linkando recursos e assets (aapt2 link)..."
UNALIGNED_APK="$APK_DIR/unaligned.apk"
"$AAPT2" link \
  -o "$UNALIGNED_APK" \
  -I "$ANDROID_JAR" \
  --manifest "$PROJECT_ROOT/AndroidManifest.xml" \
  -A "$PROJECT_ROOT/assets" \
  --java "$GEN_DIR" \
  --min-sdk-version 24 \
  --target-sdk-version 30 \
  --version-code "$VERSION_CODE" \
  --version-name "$VERSION_NAME" \
  --auto-add-overlay \
  "$RES_ZIP"

# 6. Compilar código Java (target bytecode Java 8)
echo "[3/8] Compilando fontes Java (javac --release 8)..."
mapfile -t JAVA_FILES < <(find "$PROJECT_ROOT/src" "$GEN_DIR" -name '*.java' | sort)
if [[ ${#JAVA_FILES[@]} -eq 0 ]]; then
  echo "ERRO: Nenhum arquivo .java encontrado." >&2
  exit 1
fi

JAVAC_FLAGS=(--release 8 -encoding UTF-8 -cp "$ANDROID_JAR" -d "$CLASSES_DIR")
if [[ "$USING_SDK_30" -eq 1 ]]; then
  JAVAC_FLAGS+=(-Xlint:deprecation -Werror)
fi
javac "${JAVAC_FLAGS[@]}" "${JAVA_FILES[@]}"

# 7. Empacotar .class em classes.jar e converter para classes.dex com d8
echo "[4/8] Gerando bytecode Dalvik/ART (d8)..."
CLASSES_JAR="$BUILD_DIR/classes.jar"
jar cf "$CLASSES_JAR" -C "$CLASSES_DIR" .
java -Xmx1024M -cp "$D8_JAR" com.android.tools.r8.D8 \
  --min-api 24 \
  --lib "$ANDROID_JAR" \
  --output "$DEX_DIR" \
  "$CLASSES_JAR"

CLASSES_DEX="$DEX_DIR/classes.dex"
if [[ ! -f "$CLASSES_DEX" ]]; then
  echo "ERRO: classes.dex não foi gerado pelo d8." >&2
  exit 1
fi

# 8. Inserir classes.dex na raiz do APK
echo "[5/8] Adicionando classes.dex ao APK..."
python3 - "$UNALIGNED_APK" "$CLASSES_DEX" <<'PYEOF'
import sys, zipfile
apk_path, dex_path = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk_path, "a", compression=zipfile.ZIP_DEFLATED) as zf:
    zf.write(dex_path, "classes.dex")
PYEOF

# 9. Alinhar APK com zipalign
echo "[6/8] Alinhando APK (zipalign)..."
ALIGNED_APK="$APK_DIR/aligned.apk"
"$ZIPALIGN" -f -p 4 "$UNALIGNED_APK" "$ALIGNED_APK"

# 10. Garantir keystore para assinatura
KEYSTORE_PATH="${KEYSTORE_PATH:-$PROJECT_ROOT/praia-pedidos.keystore}"
KS_ALIAS="${KEYSTORE_ALIAS:-praiapedidos}"
KS_PASS="${KEYSTORE_PASS:-praia123456}"
KEY_PASS="${KEY_PASS:-$KS_PASS}"

if [[ ! -f "$KEYSTORE_PATH" ]]; then
  if [[ "${REQUIRE_KEYSTORE:-0}" == "1" ]]; then
    echo "ERRO: Keystore obrigatória não encontrada em $KEYSTORE_PATH." >&2
    echo "Configure o secret ANDROID_KEYSTORE_BASE64 no GitHub para assinar com a chave original." >&2
    exit 1
  fi
  echo "[7/8] Criando keystore temporária local ($KEYSTORE_PATH)..."
  keytool -genkeypair \
    -v \
    -keystore "$KEYSTORE_PATH" \
    -storetype PKCS12 \
    -alias "$KS_ALIAS" \
    -keyalg RSA \
    -keysize 2048 \
    -validity 10000 \
    -storepass "$KS_PASS" \
    -keypass "$KEY_PASS" \
    -dname "CN=Praia Pedidos, OU=Mobile, O=Praia Pedidos, L=Litoral, ST=SP, C=BR"
else
  echo "[7/8] Usando keystore existente: $KEYSTORE_PATH"
fi

# 11. Assinar e verificar APK final
echo "[8/8] Assinando APK final (apksigner)..."
FINAL_APK="$DIST_DIR/praia-pedidos-v${VERSION_NAME}.apk"
LATEST_APK="$DIST_DIR/praia-pedidos-latest.apk"

java -jar "$APKSIGNER_JAR" sign \
  --ks "$KEYSTORE_PATH" \
  --ks-key-alias "$KS_ALIAS" \
  --ks-pass "pass:$KS_PASS" \
  --key-pass "pass:$KEY_PASS" \
  --out "$FINAL_APK" \
  "$ALIGNED_APK"

java -jar "$APKSIGNER_JAR" verify "$FINAL_APK"
cp -f "$FINAL_APK" "$LATEST_APK"

APK_SIZE_KB="$(python3 -c "import os; print(round(os.path.getsize('$FINAL_APK') / 1024, 1))")"
APK_SHA256="$(sha256sum "$FINAL_APK" | awk '{print toupper($1)}')"

echo ""
echo "BUILD CONCLUÍDO COM SUCESSO!"
echo "APK gerado:   $FINAL_APK (${APK_SIZE_KB} KB)"
echo "Cópia latest: $LATEST_APK"
echo "SHA-256:      $APK_SHA256"

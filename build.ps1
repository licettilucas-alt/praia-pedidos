# Script de build completo do APK Praia Pedidos (Android SDK 30, sem Gradle/AndroidX)
# Uso: .\build.ps1

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $projectRoot

Write-Host "==========================================" -ForegroundColor Cyan
Write-Host "  Praia Pedidos - Build APK Android v1.3.4" -ForegroundColor Cyan
Write-Host "==========================================" -ForegroundColor Cyan

$versionCode = 10
$versionName = "1.3.4"

# 1. Localizar Android SDK
$sdkCandidates = @(
    (Join-Path $env:LOCALAPPDATA "Android\Sdk"),
    $env:ANDROID_HOME,
    $env:ANDROID_SDK_ROOT
) | Where-Object { $_ -and (Test-Path $_) }

if (-not $sdkCandidates -or $sdkCandidates.Count -eq 0) {
    throw "Android SDK não encontrado. Verifique $env:LOCALAPPDATA\Android\Sdk ou ANDROID_HOME."
}

$androidSdk = $sdkCandidates[0]
$buildToolsDir = Join-Path $androidSdk "build-tools\30.0.3"
$androidJar = Join-Path $androidSdk "platforms\android-30\android.jar"

$aapt2 = Join-Path $buildToolsDir "aapt2.exe"
$d8Jar = Join-Path $buildToolsDir "lib\d8.jar"
$zipalign = Join-Path $buildToolsDir "zipalign.exe"
$apksignerJar = Join-Path $buildToolsDir "lib\apksigner.jar"

foreach ($tool in @($aapt2, $d8Jar, $zipalign, $apksignerJar, $androidJar)) {
    if (-not (Test-Path $tool)) {
        throw "Componente obrigatório do Android SDK não encontrado: $tool"
    }
}

# 2. Localizar ferramentas do JDK (java, javac, jar, keytool)
function Resolve-JdkTool {
    param([string]$ToolName)
    $cmd = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    if ($env:JAVA_HOME) {
        $candidate = Join-Path $env:JAVA_HOME ("bin\" + $ToolName + ".exe")
        if (Test-Path $candidate) { return $candidate }
    }
    throw "Ferramenta JDK não encontrada no PATH ou JAVA_HOME: $ToolName"
}

$java = Resolve-JdkTool "java"
$javac = Resolve-JdkTool "javac"
$jarTool = Resolve-JdkTool "jar"
$keytool = Resolve-JdkTool "keytool"

# 3. Validar arquivos essenciais do projeto
$manifestPath = Join-Path $projectRoot "AndroidManifest.xml"
$resDir = Join-Path $projectRoot "res"
$assetsDir = Join-Path $projectRoot "assets"
$indexHtml = Join-Path $assetsDir "index.html"

if (-not (Test-Path $manifestPath)) { throw "AndroidManifest.xml não encontrado." }
if (-not (Test-Path $indexHtml)) { throw "assets\index.html não encontrado. Crie a camada web antes de compilar o APK." }

# Gerar ícones automaticamente se ainda não existirem
$sampleIcon = Join-Path $resDir "mipmap-xxxhdpi\ic_launcher.png"
if (-not (Test-Path $sampleIcon)) {
    $iconScript = Join-Path $projectRoot "scripts\generate-icons.ps1"
    if (Test-Path $iconScript) {
        Write-Host "[0/8] Gerando ícones do aplicativo..." -ForegroundColor Yellow
        & powershell -ExecutionPolicy Bypass -File $iconScript
        if ($LASTEXITCODE -ne 0) { throw "Falha ao gerar ícones." }
    }
}

# 4. Preparar diretórios de build
$buildDir = Join-Path $projectRoot "build"
$compiledResDir = Join-Path $buildDir "compiled_res"
$genDir = Join-Path $buildDir "gen"
$classesDir = Join-Path $buildDir "classes"
$dexDir = Join-Path $buildDir "dex"
$apkDir = Join-Path $buildDir "apk"
$distDir = Join-Path $projectRoot "dist"

if (Test-Path $buildDir) {
    Remove-Item -Path $buildDir -Recurse -Force
}
foreach ($d in @($compiledResDir, $genDir, $classesDir, $dexDir, $apkDir, $distDir)) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}

# 4.5. Carimbo automático de data e hora do build (res\values\build_info.xml + version.json)
$nowBuild = Get-Date
$buildDate = "{0} {1}s {2}" -f $nowBuild.ToString("dd/MM/yyyy"), [char]0x00E0, $nowBuild.ToString("HH:mm")
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$valuesDir = Join-Path $resDir "values"
if (-not (Test-Path $valuesDir)) {
    New-Item -ItemType Directory -Path $valuesDir -Force | Out-Null
}
$buildInfoXmlPath = Join-Path $valuesDir "build_info.xml"
$buildInfoXml = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`n<resources>`n    <string name=`"app_build_date`">$buildDate</string>`n</resources>`n"
[System.IO.File]::WriteAllText($buildInfoXmlPath, $buildInfoXml, $utf8NoBom)

$versionJsonPath = Join-Path $projectRoot "version.json"
if (Test-Path $versionJsonPath) {
    $vObj = [System.IO.File]::ReadAllText($versionJsonPath, $utf8NoBom) | ConvertFrom-Json
    $orderedVersion = [ordered]@{
        versionCode = $versionCode
        versionName = $versionName
        updatedAt   = $buildDate
        apkUrl      = $vObj.apkUrl
        notes       = $vObj.notes
    }
    $versionJsonOut = ($orderedVersion | ConvertTo-Json -Depth 4) + "`n"
    [System.IO.File]::WriteAllText($versionJsonPath, $versionJsonOut, $utf8NoBom)
}
Write-Host ("Carimbo do build gravado: {0}" -f $buildDate) -ForegroundColor Cyan

# 5. Compilar recursos com aapt2
Write-Host "[1/8] Compilando recursos (aapt2 compile)..." -ForegroundColor Yellow
$resZip = Join-Path $compiledResDir "res.zip"
& $aapt2 compile --dir $resDir -o $resZip
if ($LASTEXITCODE -ne 0) { throw "Falha em aapt2 compile." }

# 6. Linkar recursos + assets + AndroidManifest em APK base e gerar R.java
Write-Host "[2/8] Linkando recursos e assets (aapt2 link)..." -ForegroundColor Yellow
$unalignedApk = Join-Path $apkDir "unaligned.apk"
& $aapt2 link `
    -o $unalignedApk `
    -I $androidJar `
    --manifest $manifestPath `
    -A $assetsDir `
    --java $genDir `
    --min-sdk-version 24 `
    --target-sdk-version 30 `
    --version-code $versionCode `
    --version-name $versionName `
    --auto-add-overlay `
    $resZip
if ($LASTEXITCODE -ne 0) { throw "Falha em aapt2 link." }

# 7. Compilar código Java (target bytecode Java 8)
Write-Host "[3/8] Compilando fontes Java (javac --release 8)..." -ForegroundColor Yellow
$javaFiles = @()
$javaFiles += Get-ChildItem -Path (Join-Path $projectRoot "src") -Filter "*.java" -Recurse | ForEach-Object { $_.FullName }
if (Test-Path $genDir) {
    $javaFiles += Get-ChildItem -Path $genDir -Filter "*.java" -Recurse | ForEach-Object { $_.FullName }
}
if ($javaFiles.Count -eq 0) { throw "Nenhum arquivo .java encontrado." }

& $javac --release 8 -encoding UTF-8 -Xlint:deprecation -Werror -cp $androidJar -d $classesDir @javaFiles
if ($LASTEXITCODE -ne 0) { throw "Falha na compilação Java (javac)." }

# 8. Empacotar .class em classes.jar e converter para classes.dex com d8
Write-Host "[4/8] Gerando bytecode Dalvik/ART (d8)..." -ForegroundColor Yellow
$classesJar = Join-Path $buildDir "classes.jar"
& $jarTool cf $classesJar -C $classesDir .
if ($LASTEXITCODE -ne 0) { throw "Falha ao empacotar classes.jar." }

& $java -Xmx1024M -cp $d8Jar com.android.tools.r8.D8 --min-api 24 --lib $androidJar --output $dexDir $classesJar
if ($LASTEXITCODE -ne 0) { throw "Falha na conversão d8." }

$classesDex = Join-Path $dexDir "classes.dex"
if (-not (Test-Path $classesDex)) { throw "classes.dex não foi gerado pelo d8." }

# 9. Inserir classes.dex na raiz do APK
Write-Host "[5/8] Adicionando classes.dex ao APK..." -ForegroundColor Yellow
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($unalignedApk, [System.IO.Compression.ZipArchiveMode]::Update)
try {
    $existing = $zip.GetEntry("classes.dex")
    if ($existing) { $existing.Delete() }
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
        $zip,
        $classesDex,
        "classes.dex",
        [System.IO.Compression.CompressionLevel]::Optimal
    ) | Out-Null
} finally {
    $zip.Dispose()
}

# 10. Alinhar APK com zipalign
Write-Host "[6/8] Alinhando APK (zipalign)..." -ForegroundColor Yellow
$alignedApk = Join-Path $apkDir "aligned.apk"
& $zipalign -f -p 4 $unalignedApk $alignedApk
if ($LASTEXITCODE -ne 0) { throw "Falha no zipalign." }

# 11. Garantir keystore local para assinatura
$keystorePath = Join-Path $projectRoot "praia-pedidos.keystore"
$ksAlias = "praiapedidos"
$ksPass = "praia123456"

if (-not (Test-Path $keystorePath)) {
    Write-Host "[7/8] Criando keystore local (praia-pedidos.keystore)..." -ForegroundColor Yellow
    & $keytool -genkeypair `
        -v `
        -keystore $keystorePath `
        -storetype PKCS12 `
        -alias $ksAlias `
        -keyalg RSA `
        -keysize 2048 `
        -validity 10000 `
        -storepass $ksPass `
        -keypass $ksPass `
        -dname "CN=Praia Pedidos, OU=Mobile, O=Praia Pedidos, L=Litoral, ST=SP, C=BR"
    if ($LASTEXITCODE -ne 0) { throw "Falha ao criar keystore com keytool." }
} else {
    Write-Host "[7/8] Usando keystore existente: praia-pedidos.keystore" -ForegroundColor Yellow
}

# 12. Assinar e verificar APK final
Write-Host "[8/8] Assinando APK final (apksigner)..." -ForegroundColor Yellow
$finalApk = Join-Path $distDir ("praia-pedidos-v{0}.apk" -f $versionName)
$latestApk = Join-Path $distDir "praia-pedidos-latest.apk"
& $java -jar $apksignerJar sign `
    --ks $keystorePath `
    --ks-key-alias $ksAlias `
    --ks-pass "pass:$ksPass" `
    --key-pass "pass:$ksPass" `
    --out $finalApk `
    $alignedApk
if ($LASTEXITCODE -ne 0) { throw "Falha ao assinar APK com apksigner." }

& $java -jar $apksignerJar verify $finalApk
if ($LASTEXITCODE -ne 0) { throw "Falha na verificação da assinatura do APK." }

Copy-Item -Path $finalApk -Destination $latestApk -Force

$apkSizeKb = [Math]::Round((Get-Item $finalApk).Length / 1KB, 1)
Write-Host ""
Write-Host "BUILD CONCLUIDO COM SUCESSO!" -ForegroundColor Green
Write-Host ("APK gerado: {0} ({1} KB)" -f $finalApk, $apkSizeKb) -ForegroundColor Green
Write-Host ("Copia latest: {0}" -f $latestApk) -ForegroundColor Green

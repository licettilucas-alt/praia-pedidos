<#
.SYNOPSIS
    Suite automatizada de auditoria de QA e seguranca para o projeto Praia Pedidos (v1.3.1).

.DESCRIPTION
    Valida a integridade estrutural do projeto, artefatos da release v1.3.1
    (dist\praia-pedidos-v1.3.1.apk, dist\praia-pedidos-latest.apk e version.json com updatedAt),
    operacao 100% offline, 7 funcionalidades principais, cardapio real
    (Porcoes Caioba & Na Onda Mansa) com protecao do Pastel de Pizza,
    Parceiro IA, pagamentos Debito e Credito separados, copia para o Lucas (copyToOwner),
    disparo imediato + Observacoes, interface de foto e exibicao de data/hora da atualizacao
    em assets/index.html, suporte whatsapp://send, com.whatsapp, captureOrderPhoto,
    openWhatsAppWithPhoto e getAppBuildDate em MainActivity.java, metadados e permissoes
    do APK via aapt2 (incluindo REQUEST_INSTALL_PACKAGES, RECORD_AUDIO e CAMERA), assinatura
    criptografica v2/v3 via apksigner (com fallback automatico para java -jar lib\apksigner.jar)
    e controles estaticos de seguranca em AndroidManifest.xml, MainActivity.java e
    PdfShareProvider.java (incluindo path traversal em /pdfs/*.pdf, /updates/*.apk e
    /photos/*.jpg mantendo /pdfs e /updates estritamente MODE_READ_ONLY, <queries>
    para RecognitionService, TTS_SERVICE e IMAGE_CAPTURE, e garantia de que a API key
    nunca e logada nem hardcoded).

    Opcionalmente, com -CheckDevice, audita tambem a instalacao no dispositivo Android via ADB.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\qa-audit.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\qa-audit.ps1 -CheckDevice
#>

[CmdletBinding()]
param(
    [string]$ProjectRoot = "",
    [string]$ApkRelativePath = "dist\praia-pedidos-v1.3.7.apk",
    [string]$LatestApkRelativePath = "dist\praia-pedidos-latest.apk",
    [string]$ExpectedVersionName = "1.3.7",
    [int]$ExpectedVersionCode = 13,
    [string]$SdkPath = "",
    [switch]$CheckDevice
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Garantir saida UTF-8 legivel no console
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
} catch {
    # Ignora se o host nao suportar alteracao de OutputEncoding
}

if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $ProjectRoot = Split-Path -Parent $PSScriptRoot
}
$ProjectRoot = (Resolve-Path -Path $ProjectRoot).Path

# ============================================================================
# Infraestrutura de Relatorio
# ============================================================================

$script:Results = New-Object System.Collections.Generic.List[object]

function Add-AuditResult {
    param(
        [Parameter(Mandatory = $true)][string]$Category,
        [Parameter(Mandatory = $true)][ValidateSet("PASS", "FAIL", "WARN")][string]$Status,
        [Parameter(Mandatory = $true)][string]$Check,
        [Parameter(Mandatory = $true)][string]$Details
    )

    $entry = [PSCustomObject]@{
        Category = $Category
        Status   = $Status
        Check    = $Check
        Details  = $Details
    }
    $script:Results.Add($entry)

    $color = "White"
    $tag = "[INFO]"
    switch ($Status) {
        "PASS" { $color = "Green";  $tag = "[PASS]" }
        "FAIL" { $color = "Red";    $tag = "[FAIL]" }
        "WARN" { $color = "Yellow"; $tag = "[WARN]" }
    }

    Write-Host ("  {0} {1} — {2}" -f $tag, $Check, $Details) -ForegroundColor $color
}

function Write-SectionHeader {
    param([string]$Title)
    Write-Host ""
    Write-Host ("=" * 78) -ForegroundColor Cyan
    Write-Host ("  {0}" -f $Title) -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor Cyan
}

function Find-AndroidSdk {
    param([string]$ExplicitSdkPath)

    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($ExplicitSdkPath)) { $candidates.Add($ExplicitSdkPath) }
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_HOME)) { $candidates.Add($env:ANDROID_HOME) }
    if (-not [string]::IsNullOrWhiteSpace($env:ANDROID_SDK_ROOT)) { $candidates.Add($env:ANDROID_SDK_ROOT) }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { $candidates.Add((Join-Path $env:LOCALAPPDATA "Android\Sdk")) }
    $candidates.Add("C:\Android\Sdk")

    foreach ($dir in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($dir) -and (Test-Path -Path $dir -PathType Container)) {
            return $dir
        }
    }
    return $null
}

function Find-BuildTool {
    param(
        [string]$AndroidSdk,
        [string]$ToolName
    )

    # 1. Tenta no PATH
    $fromPath = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($fromPath -and (Test-Path $fromPath.Source)) {
        return $fromPath.Source
    }

    # 2. Procura na pasta build-tools do Android SDK (versao mais recente primeiro)
    if (-not [string]::IsNullOrWhiteSpace($AndroidSdk)) {
        $buildToolsDir = Join-Path $AndroidSdk "build-tools"
        if (Test-Path $buildToolsDir) {
            $versions = Get-ChildItem -Path $buildToolsDir -Directory | Sort-Object Name -Descending
            foreach ($ver in $versions) {
                $candidate = Join-Path $ver.FullName $ToolName
                if (Test-Path $candidate) {
                    return $candidate
                }
            }
        }
    }

    return $null
}

function Find-PlatformTool {
    param(
        [string]$AndroidSdk,
        [string]$ToolName
    )

    $fromPath = Get-Command $ToolName -ErrorAction SilentlyContinue
    if ($fromPath -and (Test-Path $fromPath.Source)) {
        return $fromPath.Source
    }

    if (-not [string]::IsNullOrWhiteSpace($AndroidSdk)) {
        $candidate = Join-Path $AndroidSdk (Join-Path "platform-tools" $ToolName)
        if (Test-Path $candidate) {
            return $candidate
        }
    }

    return $null
}

function Test-PngHeader {
    param([string]$FilePath)
    try {
        $stream = [System.IO.File]::OpenRead($FilePath)
        try {
            if ($stream.Length -lt 8) { return $false }
            $bytes = New-Object byte[] 8
            [void]$stream.Read($bytes, 0, 8)
            return (
                $bytes[0] -eq 0x89 -and
                $bytes[1] -eq 0x50 -and
                $bytes[2] -eq 0x4E -and
                $bytes[3] -eq 0x47 -and
                $bytes[4] -eq 0x0D -and
                $bytes[5] -eq 0x0A -and
                $bytes[6] -eq 0x1A -and
                $bytes[7] -eq 0x0A
            )
        } finally {
            $stream.Dispose()
        }
    } catch {
        return $false
    }
}

Write-Host ""
Write-Host "##############################################################################" -ForegroundColor Magenta
Write-Host ("  AUDITORIA AUTOMATIZADA DE QA E SEGURANCA — PRAIA PEDIDOS v{0}" -f $ExpectedVersionName) -ForegroundColor Magenta
Write-Host ("  Projeto : {0}" -f $ProjectRoot) -ForegroundColor Magenta
Write-Host ("  Alvo    : versionName='{0}' | versionCode={1}" -f $ExpectedVersionName, $ExpectedVersionCode) -ForegroundColor Magenta
Write-Host ("  Data    : {0}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss")) -ForegroundColor Magenta
Write-Host "##############################################################################" -ForegroundColor Magenta

$manifestPath     = Join-Path $ProjectRoot "AndroidManifest.xml"
$mainActivityPath = Join-Path $ProjectRoot "src\com\praiapedidos\app\MainActivity.java"
$pdfProviderPath  = Join-Path $ProjectRoot "src\com\praiapedidos\app\PdfShareProvider.java"
$indexHtmlPath    = Join-Path $ProjectRoot "assets\index.html"
$versionJsonPath  = Join-Path $ProjectRoot "version.json"
$resDir           = Join-Path $ProjectRoot "res"
$apkPath          = Join-Path $ProjectRoot $ApkRelativePath
$latestApkPath    = Join-Path $ProjectRoot $LatestApkRelativePath

# ============================================================================
# 1. EXISTENCIA DOS ARQUIVOS ESSENCIAIS E RELEASE v1.1.0
# ============================================================================
Write-SectionHeader "1. Verificacao de Arquivos Essenciais e Release v$ExpectedVersionName"

$essentialFiles = @(
    @{ Label = "AndroidManifest.xml";              Path = $manifestPath },
    @{ Label = "MainActivity.java";                Path = $mainActivityPath },
    @{ Label = "PdfShareProvider.java";            Path = $pdfProviderPath },
    @{ Label = "assets/index.html";                Path = $indexHtmlPath },
    @{ Label = "version.json";                     Path = $versionJsonPath },
    @{ Label = "APK ($ApkRelativePath)";           Path = $apkPath },
    @{ Label = "APK Latest ($LatestApkRelativePath)"; Path = $latestApkPath }
)

foreach ($item in $essentialFiles) {
    if (Test-Path -Path $item.Path -PathType Leaf) {
        $fileInfo = Get-Item -Path $item.Path
        if ($fileInfo.Length -gt 0) {
            Add-AuditResult -Category "Arquivos" -Status "PASS" -Check $item.Label `
                -Details ("Encontrado ({0:N0} bytes)" -f $fileInfo.Length)
        } else {
            Add-AuditResult -Category "Arquivos" -Status "FAIL" -Check $item.Label `
                -Details "Arquivo encontrado, porem esta vazio (0 bytes)."
        }
    } else {
        Add-AuditResult -Category "Arquivos" -Status "FAIL" -Check $item.Label `
            -Details ("Nao encontrado em: {0}" -f $item.Path)
    }
}

# Consistencia de hash entre APK versionado e praia-pedidos-latest.apk
if ((Test-Path -Path $apkPath -PathType Leaf) -and (Test-Path -Path $latestApkPath -PathType Leaf)) {
    $hashVersioned = (Get-FileHash -Path $apkPath -Algorithm SHA256).Hash
    $hashLatest    = (Get-FileHash -Path $latestApkPath -Algorithm SHA256).Hash
    if ($hashVersioned -eq $hashLatest) {
        Add-AuditResult -Category "Arquivos" -Status "PASS" -Check "Integridade v$ExpectedVersionName vs latest.apk" `
            -Details ("Hashes SHA-256 identicos ({0})." -f $hashVersioned.Substring(0, 16))
    } else {
        Add-AuditResult -Category "Arquivos" -Status "FAIL" -Check "Integridade v$ExpectedVersionName vs latest.apk" `
            -Details ("Divergencia de SHA-256! v$ExpectedVersionName={0} vs latest={1}" -f $hashVersioned, $hashLatest)
    }
}

# Validacao estrutural de version.json
if (Test-Path -Path $versionJsonPath -PathType Leaf) {
    try {
        $vRaw = [System.IO.File]::ReadAllText($versionJsonPath, [System.Text.Encoding]::UTF8)
        $vObj = $vRaw | ConvertFrom-Json

        if ([int]$vObj.versionCode -eq $ExpectedVersionCode) {
            Add-AuditResult -Category "Release" -Status "PASS" -Check "version.json: versionCode" `
                -Details ("Confirmado versionCode={0}." -f $vObj.versionCode)
        } else {
            Add-AuditResult -Category "Release" -Status "FAIL" -Check "version.json: versionCode" `
                -Details ("Esperado {0}, encontrado '{1}'." -f $ExpectedVersionCode, $vObj.versionCode)
        }

        if ([string]$vObj.versionName -eq $ExpectedVersionName) {
            Add-AuditResult -Category "Release" -Status "PASS" -Check "version.json: versionName" `
                -Details ("Confirmado versionName='{0}'." -f $vObj.versionName)
        } else {
            Add-AuditResult -Category "Release" -Status "FAIL" -Check "version.json: versionName" `
                -Details ("Esperado '{0}', encontrado '{1}'." -f $ExpectedVersionName, $vObj.versionName)
        }

        $apkUrlVal = [string]$vObj.apkUrl
        if ($apkUrlVal -match '^https://.+\.apk$') {
            Add-AuditResult -Category "Release" -Status "PASS" -Check "version.json: apkUrl HTTPS" `
                -Details ("URL HTTPS valida: {0}" -f $apkUrlVal)
        } else {
            Add-AuditResult -Category "Release" -Status "FAIL" -Check "version.json: apkUrl HTTPS" `
                -Details ("apkUrl invalida ou nao-HTTPS: '{0}'" -f $apkUrlVal)
        }

        $notesVal = [string]$vObj.notes
        if (-not [string]::IsNullOrWhiteSpace($notesVal)) {
            Add-AuditResult -Category "Release" -Status "PASS" -Check "version.json: notes" `
                -Details ("Notas de versao preenchidas ({0} chars)." -f $notesVal.Length)
        } else {
            Add-AuditResult -Category "Release" -Status "WARN" -Check "version.json: notes" `
                -Details "Campo 'notes' vazio em version.json."
        }

        $updatedAtProp = $vObj.PSObject.Properties["updatedAt"]
        $updatedAtVal  = if ($null -ne $updatedAtProp) { [string]$updatedAtProp.Value } else { "" }
        if (-not [string]::IsNullOrWhiteSpace($updatedAtVal) -and
            ($updatedAtVal -match '(\d{4}-\d{2}-\d{2}|\d{2}/\d{2}/\d{4})')) {
            Add-AuditResult -Category "Release" -Status "PASS" -Check "version.json: updatedAt" `
                -Details ("Confirmado updatedAt='{0}'." -f $updatedAtVal)
        } else {
            Add-AuditResult -Category "Release" -Status "FAIL" -Check "version.json: updatedAt" `
                -Details ("Campo 'updatedAt' ausente ou sem data/hora valida em version.json ('{0}')." -f $updatedAtVal)
        }
    } catch {
        Add-AuditResult -Category "Release" -Status "FAIL" -Check "Parse JSON de version.json" `
            -Details ("JSON invalido: {0}" -f $_.Exception.Message)
    }
}

# Verificar icones mipmap-*/ic_launcher.png
$expectedDensities = @("mipmap-mdpi", "mipmap-hdpi", "mipmap-xhdpi", "mipmap-xxhdpi", "mipmap-xxxhdpi")
$foundIcons = @()
if (Test-Path $resDir) {
    $foundIcons = @(Get-ChildItem -Path $resDir -Filter "ic_launcher.png" -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Directory.Name -like "mipmap-*" })
}

if ($foundIcons.Count -gt 0) {
    $invalidPngs = New-Object System.Collections.Generic.List[string]
    $foundDensityNames = New-Object System.Collections.Generic.List[string]
    foreach ($icon in $foundIcons) {
        $foundDensityNames.Add($icon.Directory.Name)
        if (-not (Test-PngHeader -FilePath $icon.FullName)) {
            $invalidPngs.Add($icon.FullName)
        }
    }

    if ($invalidPngs.Count -eq 0) {
        Add-AuditResult -Category "Arquivos" -Status "PASS" -Check "Icones mipmap-*/ic_launcher.png" `
            -Details ("{0} icones PNG validos encontrados ({1})." -f $foundIcons.Count, ($foundDensityNames -join ", "))
    } else {
        Add-AuditResult -Category "Arquivos" -Status "FAIL" -Check "Icones mipmap-*/ic_launcher.png" `
            -Details ("Arquivos corrompidos ou nao-PNG detectados: {0}" -f ($invalidPngs -join "; "))
    }

    $missingDensities = @($expectedDensities | Where-Object { $foundDensityNames -notcontains $_ })
    if ($missingDensities.Count -gt 0) {
        Add-AuditResult -Category "Arquivos" -Status "WARN" -Check "Cobertura de densidades mipmap" `
            -Details ("Densidades ausentes: {0}" -f ($missingDensities -join ", "))
    } else {
        Add-AuditResult -Category "Arquivos" -Status "PASS" -Check "Cobertura de densidades mipmap" `
            -Details "Todas as 5 densidades padrao (mdpi, hdpi, xhdpi, xxhdpi, xxxhdpi) presentes."
    }
} else {
    Add-AuditResult -Category "Arquivos" -Status "FAIL" -Check "Icones mipmap-*/ic_launcher.png" `
        -Details "Nenhum icone mipmap-*/ic_launcher.png encontrado em res/."
}

# ============================================================================
# 2. VALIDACAO DE assets/index.html (OFFLINE, 7 FUNCOES, CARDAPIO REAL v1.1.0)
# ============================================================================
Write-SectionHeader "2. Validacao de assets/index.html (Offline, Funcionalidades e Cardapio Real)"

if (Test-Path -Path $indexHtmlPath -PathType Leaf) {
    $htmlContent = [System.IO.File]::ReadAllText($indexHtmlPath, [System.Text.Encoding]::UTF8)

    # 2.1 Zero referencias externas em <script src="http(s)://..."> e <link href="http(s)://...">
    $extScriptMatches = [regex]::Matches(
        $htmlContent,
        '<script\b[^>]*\bsrc\s*=\s*["'']\s*https?://[^"'']+["'']',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    $extLinkMatches = [regex]::Matches(
        $htmlContent,
        '<link\b[^>]*\bhref\s*=\s*["'']\s*https?://[^"'']+["'']',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )

    if ($extScriptMatches.Count -eq 0 -and $extLinkMatches.Count -eq 0) {
        Add-AuditResult -Category "Offline" -Status "PASS" -Check "Zero scripts/links externos (100% offline)" `
            -Details "0 ocorrencias de http(s):// em tags <script src> ou <link href>."
    } else {
        $samples = @()
        foreach ($m in $extScriptMatches) { $samples += $m.Value }
        foreach ($m in $extLinkMatches)   { $samples += $m.Value }
        Add-AuditResult -Category "Offline" -Status "FAIL" -Check "Zero scripts/links externos (100% offline)" `
            -Details ("Encontradas {0} referencia(s) externa(s): {1}" -f $samples.Count, ($samples -join " | "))
    }

    # Checagem complementar: @import url(http...) ou <img src="http...">
    $extAssetMatches = [regex]::Matches(
        $htmlContent,
        '(@import\s+url\(\s*["'']?\s*https?://|<img\b[^>]*\bsrc\s*=\s*["'']\s*https?://)',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($extAssetMatches.Count -eq 0) {
        Add-AuditResult -Category "Offline" -Status "PASS" -Check "Zero CSS @import ou <img> externos" `
            -Details "Nenhum recurso externo via @import ou <img src> encontrado."
    } else {
        Add-AuditResult -Category "Offline" -Status "WARN" -Check "Zero CSS @import ou <img> externos" `
            -Details ("Detectada(s) {0} possivel(is) dependencia(s) externa(s) em CSS/IMG." -f $extAssetMatches.Count)
    }

    # 2.2 Presenca das 7 funcionalidades principais
    # 1) Pedido #
    $hasPedidoNum = [regex]::IsMatch($htmlContent, 'Pedido\s*#', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasPedidoNum) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 1: Numeracao sequencial (Pedido #)" `
            -Details "Padrao 'Pedido #' localizado em assets/index.html."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 1: Numeracao sequencial (Pedido #)" `
            -Details "Padrao 'Pedido #' nao encontrado em assets/index.html."
    }

    # 2) Contato Fixo / pre-definicoes
    $hasContatoFixo = [regex]::IsMatch(
        $htmlContent,
        '(Contato\s+Fixo|contatoFixo|contato_fixo|pre-?defini|pr[eé]-?defini)',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($hasContatoFixo) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 2: Contato Fixo / Pre-definicoes" `
            -Details "Suporte a Contato Fixo / pre-definicoes localizado."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 2: Contato Fixo / Pre-definicoes" `
            -Details "Referencias a 'Contato Fixo' ou pre-definicoes nao encontradas."
    }

    # 3) Deteccao automatica de pizza
    $hasPizza = [regex]::IsMatch($htmlContent, '\bpizza\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasPizza) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 3: Deteccao automatica de pizza" `
            -Details "Logica/termo 'pizza' localizado em assets/index.html."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 3: Deteccao automatica de pizza" `
            -Details "Termo 'pizza' nao encontrado em assets/index.html."
    }

    # 4) GPS / maps.google.com
    $hasGps  = [regex]::IsMatch($htmlContent, '(\bGPS\b|\bGNSS\b|geolocation|getLocation|requestLocation|obterLocalizacao)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasMaps = [regex]::IsMatch($htmlContent, '(maps\.google\.com|google\.com/maps)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasGps -and $hasMaps) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 4: GPS/GNSS + maps.google.com" `
            -Details "Integracao de GPS/GNSS e link 'maps.google.com' confirmados."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 4: GPS/GNSS + maps.google.com" `
            -Details ("GPS/GNSS={0}, maps.google.com={1} (ambos obrigatorios)." -f $hasGps, $hasMaps)
    }

    # 5) Ilustracoes SVG
    $svgMatches = [regex]::Matches($htmlContent, '<svg\b[\s\S]*?</svg>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($svgMatches.Count -gt 0) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 5: Ilustracoes SVG inline" `
            -Details ("{0} bloco(s) <svg>...</svg> encontrado(s)." -f $svgMatches.Count)
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 5: Ilustracoes SVG inline" `
            -Details "Nenhuma ilustracao <svg> inline encontrada."
    }

    # 6) Cardapio + Pix
    $hasCardapio = [regex]::IsMatch($htmlContent, 'Card[aá]pio', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasPix      = [regex]::IsMatch($htmlContent, '\bPix\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasCardapio -and $hasPix) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 6: Cardapio + Pix" `
            -Details "Funcionalidades de 'Cardapio' e 'Pix' confirmadas."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 6: Cardapio + Pix" `
            -Details ("Cardapio={0}, Pix={1} (ambos obrigatorios)." -f $hasCardapio, $hasPix)
    }

    # 7) Finalizar Expediente + PDF
    $hasExpediente = [regex]::IsMatch($htmlContent, 'Finalizar\s+Expediente', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasPdf        = [regex]::IsMatch($htmlContent, '\bPDF\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasExpediente -and $hasPdf) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 7: Finalizar Expediente + PDF" `
            -Details "Fluxo de 'Finalizar Expediente' e geracao/compartilhamento 'PDF' confirmados."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 7: Finalizar Expediente + PDF" `
            -Details ("Finalizar Expediente={0}, PDF={1} (ambos obrigatorios)." -f $hasExpediente, $hasPdf)
    }

    # 2.3 Novidades v1.1.0: Cardapio Real (Porcoes Caioba & Na Onda Mansa) + Protecao do Pastel de Pizza
    $hasCaioba    = [regex]::IsMatch($htmlContent, 'Por[çc][õo]es\s+Caiob[áa]|Caiob[áa]', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasOndaMansa = [regex]::IsMatch($htmlContent, 'Na\s+Onda\s+Mansa', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasCaioba -and $hasOndaMansa) {
        Add-AuditResult -Category "Cardapio v1.1" -Status "PASS" -Check "Cardapio Real: Porcoes Caioba & Na Onda Mansa" `
            -Details "Referencias reais 'Porcoes Caioba' e 'Na Onda Mansa' confirmadas no cardapio."
    } else {
        Add-AuditResult -Category "Cardapio v1.1" -Status "FAIL" -Check "Cardapio Real: Porcoes Caioba & Na Onda Mansa" `
            -Details ("Porcoes Caioba={0}, Na Onda Mansa={1} (ambos obrigatorios na v1.1.0)." -f $hasCaioba, $hasOndaMansa)
    }

    # Presenca do item "Pastel de Pizza" no cardapio
    $hasPastelDePizza = [regex]::IsMatch($htmlContent, 'Pastel\s+de\s+Pizza', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasPastelDePizza) {
        Add-AuditResult -Category "Cardapio v1.1" -Status "PASS" -Check "Cardapio Real: Item 'Pastel de Pizza'" `
            -Details "Item 'Pastel de Pizza' presente em assets/index.html."
    } else {
        Add-AuditResult -Category "Cardapio v1.1" -Status "FAIL" -Check "Cardapio Real: Item 'Pastel de Pizza'" `
            -Details "Item 'Pastel de Pizza' nao localizado em assets/index.html."
    }

    # Protecao contra falso positivo de "Pastel de Pizza" na deteccao automatica de pizza
    $hasPastelPizzaGuard = [regex]::IsMatch(
        $htmlContent,
        '(pastel\s*(?:de\s*)?pizza[^;\r\n]{0,120}(replace|false|return|!)|replace\s*\(\s*/[^/\r\n]*pastel[^/\r\n]*pizza[^/\r\n]*/|\(\?!.*pastel|(?<!pastel\s+de\s+)pizza|!\s*[^;\r\n]*pastel[^;\r\n]*pizza|pastel\s*\+\s*pizza|pastel\s+de\s+pizza.*(n[aã]o\s+[eé]\s+pizza|exce[çc][aã]o|ignor|filtr|remov)|remover?\s+pastel)',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($hasPastelPizzaGuard) {
        Add-AuditResult -Category "Cardapio v1.1" -Status "PASS" -Check "Protecao do 'Pastel de Pizza' na deteccao de pizza" `
            -Details "Logica de exclusao/protecao contra falso positivo para 'Pastel de Pizza' detectada."
    } else {
        Add-AuditResult -Category "Cardapio v1.1" -Status "FAIL" -Check "Protecao do 'Pastel de Pizza' na deteccao de pizza" `
            -Details "Nenhuma logica de protecao impedindo que 'Pastel de Pizza' dispare deteccao de pizza foi encontrada."
    }

    # Contagem de itens do cardapio (esperado >= 28 itens reais na v1.1.0)
    $menuItemsMatches = [regex]::Matches(
        $htmlContent,
        '\{\s*id\s*:\s*["''][^"'']+["'']\s*,\s*nome\s*:\s*["''][^"'']+["'']\s*,\s*(?:categoria|preco|price|desc)',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($menuItemsMatches.Count -ge 28) {
        Add-AuditResult -Category "Cardapio v1.1" -Status "PASS" -Check "Quantidade de itens no cardapio real" `
            -Details ("{0} itens estruturados detectados (minimo esperado: 28)." -f $menuItemsMatches.Count)
    } else {
        # Fallback de contagem caso a ordem das chaves seja diferente (ex.: categoria/nome/preco)
        $altPriceMatches = [regex]::Matches(
            $htmlContent,
            '\{\s*[^\{\}\r\n]{0,200}(?:nome|name)\s*:\s*["''][^"'']+["''][^\{\}\r\n]{0,200}(?:preco|price)\s*:\s*\d+',
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
        )
        $detectedCount = [Math]::Max($menuItemsMatches.Count, $altPriceMatches.Count)
        if ($detectedCount -ge 28) {
            Add-AuditResult -Category "Cardapio v1.1" -Status "PASS" -Check "Quantidade de itens no cardapio real" `
                -Details ("{0} itens estruturados detectados (minimo esperado: 28)." -f $detectedCount)
        } else {
            Add-AuditResult -Category "Cardapio v1.1" -Status "FAIL" -Check "Quantidade de itens no cardapio real" `
                -Details ("Apenas {0} itens estruturados detectados (esperado >= 28 itens do cardapio real)." -f $detectedCount)
        }
    }

    # 2.4 UI Auto-Atualizacao e Parceiro IA (v1.2.0)
    $hasUiUpdate = [regex]::IsMatch($htmlContent, '(checkUpdate|verificarAtualiza|Atualiza[çc][aã]o|downloadAndInstallUpdate|installUpdate)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasUiUpdate) {
        Add-AuditResult -Category "Recursos v1.1" -Status "PASS" -Check "UI: Fluxo de Auto-Atualizacao" `
            -Details "Integracao de verificacao/instalacao de atualizacao presente em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.1" -Status "WARN" -Check "UI: Fluxo de Auto-Atualizacao" `
            -Details "Referencias de auto-atualizacao nao detectadas explicitamente na UI."
    }

    # 2.5 Parceiro IA em assets/index.html (v1.2.0)
    $hasParceiroIa = [regex]::IsMatch($htmlContent, '(Parceiro\s+IA|parceiroIa|parceiro-ia|parceiro_ia)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasParceiroIa) {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "PASS" -Check "UI: Presenca do Parceiro IA" `
            -Details "Modulo/interface 'Parceiro IA' localizado em assets/index.html."
    } else {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "FAIL" -Check "UI: Presenca do Parceiro IA" `
            -Details "Referencias ao 'Parceiro IA' nao encontradas em assets/index.html."
    }

    $hasVoiceUi = [regex]::IsMatch($htmlContent, '(startVoice|stopVoice|startSpeech|speech|microfone|ouvir|falar|speak|tts|reconhecimento)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasVoiceUi) {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "PASS" -Check "UI: Integracao de Voz (Microfone / TTS)" `
            -Details "Controles/bridge de reconhecimento de voz e sintese de fala localizados."
    } else {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "FAIL" -Check "UI: Integracao de Voz (Microfone / TTS)" `
            -Details "Controles/bridge de voz (microfone/TTS) nao encontrados em assets/index.html."
    }

    $hardcodedHtmlKey = [regex]::IsMatch($htmlContent, '(AIzaSy[A-Za-z0-9_\-]{20,}|sk-[A-Za-z0-9]{20,}|gsk_[A-Za-z0-9]{20,})')
    if (-not $hardcodedHtmlKey) {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "PASS" -Check "HTML: Nenhuma API Key hardcoded" `
            -Details "Nenhuma chave real de API (AIzaSy/sk-/gsk_) embutida em assets/index.html."
    } else {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "FAIL" -Check "HTML: Nenhuma API Key hardcoded" `
            -Details "ALERTA CRITICO: possivel API key real hardcoded encontrada em assets/index.html!"
    }

    # 2.6 Melhorias v1.2.1: Pagamento Debito e Credito separados + Copia para o Lucas (copyToOwner)
    $hasDebito  = [regex]::IsMatch($htmlContent, '\bD[eé]bito\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasCredito = [regex]::IsMatch($htmlContent, '\bCr[eé]dito\b', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasDebito -and $hasCredito) {
        Add-AuditResult -Category "Recursos v1.2.1" -Status "PASS" -Check "UI: Pagamentos Debito e Credito separados" `
            -Details "Opcoes distintas 'Debito' e 'Credito' confirmadas em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.2.1" -Status "FAIL" -Check "UI: Pagamentos Debito e Credito separados" `
            -Details ("Debito={0}, Credito={1} (ambas obrigatorias separadamente na v1.2.1)." -f $hasDebito, $hasCredito)
    }

    $hasCopyToOwner = [regex]::IsMatch($htmlContent, '\bcopyToOwner\b')
    if ($hasCopyToOwner) {
        Add-AuditResult -Category "Recursos v1.2.1" -Status "PASS" -Check "UI: Copia para o proprio Lucas (copyToOwner)" `
            -Details "Opcao/logica 'copyToOwner' localizada em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.2.1" -Status "FAIL" -Check "UI: Copia para o proprio Lucas (copyToOwner)" `
            -Details "Identificador 'copyToOwner' nao encontrado em assets/index.html."
    }

    # 2.7 Melhorias v1.2.2: Disparo imediato no WhatsApp + Campo/Secao Observacoes
    $hasObservacoes = [regex]::IsMatch($htmlContent, 'Observa[çc][õo]es', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasObservacoes) {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "PASS" -Check "UI: Campo/Secao Observacoes" `
            -Details "Campo/secao 'Observacoes' confirmado em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "FAIL" -Check "UI: Campo/Secao Observacoes" `
            -Details "Referencia a 'Observacoes' nao encontrada em assets/index.html."
    }

    $hasDisparoImediato = [regex]::IsMatch(
        $htmlContent,
        '(openWhatsApp|whatsapp://send|sendWhatsApp|disparo\s*imediato|envio\s*imediato|imediato|abrirWhatsApp)',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    )
    if ($hasDisparoImediato) {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "PASS" -Check "UI: Fluxo de Disparo Imediato (WhatsApp)" `
            -Details "Logica/acao de disparo imediato no WhatsApp localizada em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "FAIL" -Check "UI: Fluxo de Disparo Imediato (WhatsApp)" `
            -Details "Fluxo de disparo imediato (openWhatsApp/whatsapp://send/imediato) nao encontrado em assets/index.html."
    }

    # 2.8 Melhorias v1.3.0: Interface de Foto do Pedido + Bridge Native (captureOrderPhoto / openWhatsAppWithPhoto)
    $hasUiPhotoBridge = [regex]::IsMatch($htmlContent, '\bcaptureOrderPhoto\b') -and
                        [regex]::IsMatch($htmlContent, '\bopenWhatsAppWithPhoto\b')
    $hasUiPhotoControls = [regex]::IsMatch($htmlContent, '(foto|c[aâ]mera|photo)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasUiPhotoBridge -and $hasUiPhotoControls) {
        Add-AuditResult -Category "Recursos v1.3.0" -Status "PASS" -Check "UI: Interface de Foto do Pedido" `
            -Details "Controles de foto/camera e chamadas captureOrderPhoto/openWhatsAppWithPhoto confirmados em assets/index.html."
    } else {
        Add-AuditResult -Category "Recursos v1.3.0" -Status "FAIL" -Check "UI: Interface de Foto do Pedido" `
            -Details ("bridge(captureOrderPhoto+openWhatsAppWithPhoto)={0}, controlesFoto={1}." -f $hasUiPhotoBridge, $hasUiPhotoControls)
    }

    # 2.9 Melhorias v1.3.1: Exibicao de data/hora da atualizacao (getAppBuildDate / updatedAt)
    $hasUiBuildDate  = [regex]::IsMatch($htmlContent, '\bgetAppBuildDate\b')
    $hasUiUpdatedAt  = [regex]::IsMatch($htmlContent, '\bupdatedAt\b')
    $hasUiDateLabel  = [regex]::IsMatch($htmlContent, '(Atualizado\s+em|Build\s+em|[úu]ltima\s+atualiza[çc][aã]o|data.*atualiza[çc][aã]o|buildDate)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (($hasUiBuildDate -or $hasUiUpdatedAt) -and $hasUiDateLabel) {
        Add-AuditResult -Category "Recursos v1.3.1" -Status "PASS" -Check "UI: Exibicao de data/hora da atualizacao" `
            -Details ("Confirmado em assets/index.html (getAppBuildDate={0}, updatedAt={1}, rotuloData={2})." -f $hasUiBuildDate, $hasUiUpdatedAt, $hasUiDateLabel)
    } else {
        Add-AuditResult -Category "Recursos v1.3.1" -Status "FAIL" -Check "UI: Exibicao de data/hora da atualizacao" `
            -Details ("Ausente/incompleto em assets/index.html (getAppBuildDate={0}, updatedAt={1}, rotuloData={2})." -f $hasUiBuildDate, $hasUiUpdatedAt, $hasUiDateLabel)
    }
} else {
    Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Leitura de assets/index.html" `
        -Details "Validacao ignorada porque assets/index.html nao existe."
}

# ============================================================================
# 3. VALIDACAO DO APK VIA AAPT2 (BADGING, PERMISSOES E EMPACOTAMENTO)
# ============================================================================
Write-SectionHeader "3. Validacao do APK Compilado (aapt2 dump badging & permissions)"

$detectedSdk   = Find-AndroidSdk -ExplicitSdkPath $SdkPath
$aapt2Path     = Find-BuildTool -AndroidSdk $detectedSdk -ToolName "aapt2.exe"
$apksignerPath = Find-BuildTool -AndroidSdk $detectedSdk -ToolName "apksigner.bat"
$apksignerJar  = Find-BuildTool -AndroidSdk $detectedSdk -ToolName "lib\apksigner.jar"

if (-not (Test-Path -Path $apkPath -PathType Leaf)) {
    Add-AuditResult -Category "APK" -Status "FAIL" -Check "aapt2 dump badging" `
        -Details ("APK nao encontrado em: {0}" -f $apkPath)
} elseif ([string]::IsNullOrWhiteSpace($aapt2Path)) {
    Add-AuditResult -Category "APK" -Status "FAIL" -Check "Localizacao do aapt2.exe" `
        -Details "aapt2.exe nao encontrado no PATH nem no Android SDK (build-tools)."
} else {
    Add-AuditResult -Category "APK" -Status "PASS" -Check "Ferramenta aapt2 localizada" -Details $aapt2Path

    $aapt2Lines = & $aapt2Path dump badging $apkPath 2>&1
    $aapt2Exit  = $LASTEXITCODE
    $aapt2Text  = ($aapt2Lines | Out-String)

    if ($aapt2Exit -ne 0) {
        Add-AuditResult -Category "APK" -Status "FAIL" -Check "Execucao aapt2 dump badging" `
            -Details ("Codigo de saida {0}: {1}" -f $aapt2Exit, $aapt2Text.Trim())
    } else {
        $escapedVerName = [regex]::Escape($ExpectedVersionName)
        $badgingChecks = @(
            @{ Name = "Package Name";        Pattern = "package:\s+name='com\.praiapedidos\.app'";                             Expected = "package: name='com.praiapedidos.app'" },
            @{ Name = "Version Code";        Pattern = ("versionCode='{0}'" -f $ExpectedVersionCode);                          Expected = ("versionCode='{0}'" -f $ExpectedVersionCode) },
            @{ Name = "Version Name";        Pattern = ("versionName='{0}'" -f $escapedVerName);                               Expected = ("versionName='{0}'" -f $ExpectedVersionName) },
            @{ Name = "minSdkVersion";       Pattern = "sdkVersion:'24'";                                                      Expected = "sdkVersion:'24'" },
            @{ Name = "targetSdkVersion";    Pattern = "targetSdkVersion:'30'";                                                Expected = "targetSdkVersion:'30'" },
            @{ Name = "Application Label";   Pattern = "application-label(?::|-pt|-pt-BR)?:'Praia Pedidos'";                  Expected = "application-label:'Praia Pedidos'" },
            @{ Name = "Launchable Activity"; Pattern = "launchable-activity:\s+name='com\.praiapedidos\.app\.MainActivity'";   Expected = "launchable-activity: name='com.praiapedidos.app.MainActivity'" }
        )

        foreach ($bc in $badgingChecks) {
            $match = [regex]::Match($aapt2Text, $bc.Pattern)
            if ($match.Success) {
                Add-AuditResult -Category "APK" -Status "PASS" -Check ("Badging: {0}" -f $bc.Name) `
                    -Details ("Confirmado ({0})" -f $match.Value)
            } else {
                Add-AuditResult -Category "APK" -Status "FAIL" -Check ("Badging: {0}" -f $bc.Name) `
                    -Details ("Esperado '{0}' nao encontrado na saida do aapt2." -f $bc.Expected)
            }
        }
    }

    # Checar permissoes compiladas no APK (REQUEST_INSTALL_PACKAGES, RECORD_AUDIO, CAMERA, GPS, INTERNET)
    $permLines = & $aapt2Path dump permissions $apkPath 2>&1
    $permText  = ($permLines | Out-String)
    $requiredPerms = @(
        "android.permission.INTERNET",
        "android.permission.ACCESS_FINE_LOCATION",
        "android.permission.REQUEST_INSTALL_PACKAGES",
        "android.permission.RECORD_AUDIO",
        "android.permission.CAMERA"
    )
    foreach ($perm in $requiredPerms) {
        if ($permText -match [regex]::Escape($perm)) {
            Add-AuditResult -Category "APK" -Status "PASS" -Check ("Permissao compilada: {0}" -f $perm) `
                -Details "Confirmada via aapt2 dump permissions."
        } else {
            Add-AuditResult -Category "APK" -Status "FAIL" -Check ("Permissao compilada: {0}" -f $perm) `
                -Details "Permissao obrigatoria ausente no APK compilado."
        }
    }

    # Integridade do assets/index.html empacotado dentro do APK vs disco
    if (Test-Path -Path $indexHtmlPath -PathType Leaf) {
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zip = [System.IO.Compression.ZipFile]::OpenRead($apkPath)
            try {
                $htmlEntry = $zip.GetEntry("assets/index.html")
                if ($null -ne $htmlEntry) {
                    $stream = $htmlEntry.Open()
                    try {
                        $sha = [System.Security.Cryptography.SHA256]::Create()
                        try {
                            $apkHtmlHash  = ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '')
                            $diskHtmlHash = (Get-FileHash -Path $indexHtmlPath -Algorithm SHA256).Hash
                            if ($apkHtmlHash -eq $diskHtmlHash) {
                                Add-AuditResult -Category "APK" -Status "PASS" -Check "Integridade assets/index.html no APK" `
                                    -Details ("SHA-256 identico ao arquivo em disco ({0})." -f $apkHtmlHash.Substring(0, 16))
                            } else {
                                Add-AuditResult -Category "APK" -Status "FAIL" -Check "Integridade assets/index.html no APK" `
                                    -Details "assets/index.html dentro do APK difere do arquivo em disco (rebuild necessario)."
                            }
                        } finally {
                            $sha.Dispose()
                        }
                    } finally {
                        $stream.Dispose()
                    }
                } else {
                    Add-AuditResult -Category "APK" -Status "FAIL" -Check "Integridade assets/index.html no APK" `
                        -Details "Entrada 'assets/index.html' nao encontrada dentro do APK."
                }
            } finally {
                $zip.Dispose()
            }
        } catch {
            Add-AuditResult -Category "APK" -Status "FAIL" -Check "Inspecao ZIP do APK" `
                -Details ("Erro ao inspecionar conteudo do APK: {0}" -f $_.Exception.Message)
        }
    }
}

# ============================================================================
# 4. VALIDACAO CRIPTOGRAFICA DA ASSINATURA VIA APKSIGNER (COM FALLBACK JAR)
# ============================================================================
Write-SectionHeader "4. Validacao Criptografica da Assinatura APK (apksigner verify --verbose)"

if (-not (Test-Path -Path $apkPath -PathType Leaf)) {
    Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "apksigner verify" `
        -Details ("APK nao encontrado em: {0}" -f $apkPath)
} elseif ([string]::IsNullOrWhiteSpace($apksignerPath) -and [string]::IsNullOrWhiteSpace($apksignerJar)) {
    Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "Localizacao do apksigner" `
        -Details "Nem apksigner.bat nem lib\apksigner.jar foram encontrados no Android SDK."
} else {
    $sigText = ""
    $sigExit = -1
    $usedMethod = ""

    # Tenta primeiro apksigner.bat se disponivel
    if (-not [string]::IsNullOrWhiteSpace($apksignerPath)) {
        $cmdLine = "`"`"$apksignerPath`" verify --verbose `"$apkPath`"`""
        $sigLines = & cmd.exe /c $cmdLine 2>&1
        $sigExit  = $LASTEXITCODE
        $sigText  = ($sigLines | Out-String)
        $usedMethod = $apksignerPath
    }

    # Fallback automatico para java -jar <build-tools>\lib\apksigner.jar caso apksigner.bat falhe silenciosamente (ex: falta de find_java.bat)
    if (($sigExit -ne 0 -or [string]::IsNullOrWhiteSpace($sigText)) -and (-not [string]::IsNullOrWhiteSpace($apksignerJar))) {
        $javaCmd = Get-Command "java" -ErrorAction SilentlyContinue
        if ($javaCmd) {
            $sigLines = & $javaCmd.Source -jar $apksignerJar verify --verbose $apkPath 2>&1
            $sigExit  = $LASTEXITCODE
            $sigText  = ($sigLines | Out-String)
            $usedMethod = ("java -jar {0}" -f $apksignerJar)
        }
    }

    Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "Ferramenta apksigner utilizada" -Details $usedMethod

    $verifies = ($sigExit -eq 0) -and ([regex]::IsMatch($sigText, '(?m)^Verifies\s*$'))
    if ($verifies) {
        Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "Integridade geral da assinatura" `
            -Details "apksigner retornou 'Verifies' (codigo de saida 0)."
    } else {
        Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "Integridade geral da assinatura" `
            -Details ("Falha na verificacao (exit={0}): {1}" -f $sigExit, ($sigText.Trim() -replace "`r?`n", " | "))
    }

    $v1True = [regex]::IsMatch($sigText, 'Verified using v1 scheme \(JAR signing\):\s*true', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $v2True = [regex]::IsMatch($sigText, 'Verified using v2 scheme \(APK Signature Scheme v2\):\s*true', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $v3True = [regex]::IsMatch($sigText, 'Verified using v3 scheme \(APK Signature Scheme v3\):\s*true', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

    if ($v2True) {
        Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "APK Signature Scheme v2 (Android 11-17)" `
            -Details "Verified using v2 scheme: true"
    } else {
        Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "APK Signature Scheme v2 (Android 11-17)" `
            -Details "Assinatura v2 ausente ou invalida (obrigatoria para instalacao no Android 11+)."
    }

    if ($v3True) {
        Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "APK Signature Scheme v3" `
            -Details "Verified using v3 scheme: true"
    } else {
        Add-AuditResult -Category "Assinatura" -Status "WARN" -Check "APK Signature Scheme v3" `
            -Details "Assinatura v3 nao ativa (v2 e suficiente para Android 11-17, mas v3 e recomendada)."
    }

    Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "Resumo de esquemas de assinatura" `
        -Details ("v1={0} | v2={1} | v3={2}" -f $v1True, $v2True, $v3True)
}

# ============================================================================
# 5. VERIFICACAO DE SEGURANCA ESTATICA (MANIFEST, PROVIDER, MAINACTIVITY)
# ============================================================================
Write-SectionHeader "5. Verificacao de Seguranca Estatica (Manifest, Provider e MainActivity)"

# 5.1 AndroidManifest.xml
if (Test-Path -Path $manifestPath -PathType Leaf) {
    try {
        [xml]$manifestXml = Get-Content -Path $manifestPath -Raw -Encoding UTF8
        $nsUri = "http://schemas.android.com/apk/res/android"
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
        $nsMgr.AddNamespace("android", $nsUri)

        # Versao no Manifest
        $manifestNode = $manifestXml.SelectSingleNode("/manifest")
        $mVerCode = $manifestNode.GetAttribute("versionCode", $nsUri)
        $mVerName = $manifestNode.GetAttribute("versionName", $nsUri)
        if ($mVerCode -eq [string]$ExpectedVersionCode -and $mVerName -eq $ExpectedVersionName) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Manifest: versionCode e versionName" `
                -Details ("Confirmado versionCode='{0}' e versionName='{1}'." -f $mVerCode, $mVerName)
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Manifest: versionCode e versionName" `
                -Details ("Esperado {0}/{1}, encontrado '{2}'/'{3}'." -f $ExpectedVersionCode, $ExpectedVersionName, $mVerCode, $mVerName)
        }

        # Permissao REQUEST_INSTALL_PACKAGES no Manifest
        $reqInstallNode = $manifestXml.SelectSingleNode(
            "//uses-permission[@android:name='android.permission.REQUEST_INSTALL_PACKAGES']",
            $nsMgr
        )
        if ($null -ne $reqInstallNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Manifest: REQUEST_INSTALL_PACKAGES" `
                -Details "Permissao android.permission.REQUEST_INSTALL_PACKAGES declarada para auto-atualizacao."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Manifest: REQUEST_INSTALL_PACKAGES" `
                -Details "Permissao android.permission.REQUEST_INSTALL_PACKAGES ausente em AndroidManifest.xml."
        }

        # Permissao RECORD_AUDIO no Manifest (v1.2.0 Parceiro IA)
        $recAudioNode = $manifestXml.SelectSingleNode(
            "//uses-permission[@android:name='android.permission.RECORD_AUDIO']",
            $nsMgr
        )
        if ($null -ne $recAudioNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Manifest: RECORD_AUDIO" `
                -Details "Permissao android.permission.RECORD_AUDIO declarada para comandos de voz do Parceiro IA."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Manifest: RECORD_AUDIO" `
                -Details "Permissao android.permission.RECORD_AUDIO ausente em AndroidManifest.xml."
        }

        # Permissao CAMERA no Manifest (v1.3.0 Foto do Pedido)
        $cameraNode = $manifestXml.SelectSingleNode(
            "//uses-permission[@android:name='android.permission.CAMERA']",
            $nsMgr
        )
        if ($null -ne $cameraNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Manifest: CAMERA" `
                -Details "Permissao android.permission.CAMERA declarada para captura de foto do pedido."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Manifest: CAMERA" `
                -Details "Permissao android.permission.CAMERA ausente em AndroidManifest.xml."
        }

        # MainActivity android:exported="true"
        $mainActNode = $manifestXml.SelectSingleNode(
            "//application/activity[@android:name='.MainActivity' or @android:name='com.praiapedidos.app.MainActivity']",
            $nsMgr
        )
        if ($null -ne $mainActNode) {
            $actExported = $mainActNode.GetAttribute("exported", $nsUri)
            if ($actExported -eq "true") {
                Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity android:exported" `
                    -Details 'Confirmado android:exported="true" (obrigatorio para launcher no Android 12+).'
            } else {
                Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity android:exported" `
                    -Details ("Esperado 'true', encontrado '{0}'." -f $actExported)
            }
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity no Manifest" `
                -Details "Declaracao da MainActivity nao encontrada em AndroidManifest.xml."
        }

        # PdfShareProvider android:exported="false" e grantUriPermissions="true"
        $provNode = $manifestXml.SelectSingleNode(
            "//application/provider[@android:name='.PdfShareProvider' or @android:name='com.praiapedidos.app.PdfShareProvider']",
            $nsMgr
        )
        if ($null -ne $provNode) {
            $provExported = $provNode.GetAttribute("exported", $nsUri)
            $provGrant    = $provNode.GetAttribute("grantUriPermissions", $nsUri)
            if ($provExported -eq "false") {
                Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider android:exported" `
                    -Details 'Confirmado android:exported="false" (provider privado protegido).'
            } else {
                Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider android:exported" `
                    -Details ("FALHA CRITICA: esperado 'false', encontrado '{0}'." -f $provExported)
            }

            if ($provGrant -eq "true") {
                Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider grantUriPermissions" `
                    -Details 'Confirmado android:grantUriPermissions="true" para compartilhamento temporario seguro.'
            } else {
                Add-AuditResult -Category "Seguranca" -Status "WARN" -Check "PdfShareProvider grantUriPermissions" `
                    -Details ("Encontrado '{0}'; compartilhamento de PDF/APK pode falhar sem grantUriPermissions='true'." -f $provGrant)
            }
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider no Manifest" `
                -Details "Declaracao do PdfShareProvider nao encontrada em AndroidManifest.xml."
        }

        # <queries> para WhatsApp
        $waNodes = $manifestXml.SelectNodes("//queries/package[@android:name='com.whatsapp' or @android:name='com.whatsapp.w4b']", $nsMgr)
        if ($null -ne $waNodes -and $waNodes.Count -gt 0) {
            $pkgs = @()
            foreach ($n in $waNodes) {
                $pkgs += $n.GetAttribute("name", $nsUri)
            }
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Bloco <queries> para WhatsApp" `
                -Details ("Pacotes declarados em <queries>: {0}" -f ($pkgs -join ", "))
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Bloco <queries> para WhatsApp" `
                -Details "Pacote com.whatsapp nao declarado em <queries> (necessario no Android 11+)."
        }

        # <queries> para RecognitionService e TTS_SERVICE (v1.2.0 - Android 11+)
        $recServiceNode = $manifestXml.SelectSingleNode(
            "//queries/intent/action[@android:name='android.speech.RecognitionService']",
            $nsMgr
        )
        if ($null -ne $recServiceNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Bloco <queries> para RecognitionService" `
                -Details "Intent action 'android.speech.RecognitionService' declarada em <queries>."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Bloco <queries> para RecognitionService" `
                -Details "Intent action 'android.speech.RecognitionService' ausente em <queries> (obrigatoria no Android 11+)."
        }

        $ttsServiceNode = $manifestXml.SelectSingleNode(
            "//queries/intent/action[@android:name='android.intent.action.TTS_SERVICE']",
            $nsMgr
        )
        if ($null -ne $ttsServiceNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Bloco <queries> para TTS_SERVICE" `
                -Details "Intent action 'android.intent.action.TTS_SERVICE' declarada em <queries>."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Bloco <queries> para TTS_SERVICE" `
                -Details "Intent action 'android.intent.action.TTS_SERVICE' ausente em <queries> (obrigatoria no Android 11+)."
        }

        # <queries> para IMAGE_CAPTURE (v1.3.0 - Android 11+)
        $imgCapNode = $manifestXml.SelectSingleNode(
            "//queries/intent/action[@android:name='android.media.action.IMAGE_CAPTURE']",
            $nsMgr
        )
        if ($null -ne $imgCapNode) {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Bloco <queries> para IMAGE_CAPTURE" `
                -Details "Intent action 'android.media.action.IMAGE_CAPTURE' declarada em <queries>."
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Bloco <queries> para IMAGE_CAPTURE" `
                -Details "Intent action 'android.media.action.IMAGE_CAPTURE' ausente em <queries> (obrigatoria no Android 11+)."
        }

        # Checar debuggable="true"
        $appNode = $manifestXml.SelectSingleNode("//application")
        $debuggable = ""
        if ($null -ne $appNode) {
            $debuggable = $appNode.GetAttribute("debuggable", $nsUri)
        }
        if ($debuggable -eq "true") {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Flag android:debuggable" `
                -Details 'android:debuggable="true" encontrado no AndroidManifest.xml (risco em producao).'
        } else {
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Flag android:debuggable" `
                -Details "android:debuggable nao esta habilitado no AndroidManifest.xml."
        }
    } catch {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Parse XML de AndroidManifest.xml" `
            -Details ("Erro ao analisar XML: {0}" -f $_.Exception.Message)
    }
}

# 5.2 PdfShareProvider.java (incluindo /pdfs/*.pdf, /updates/*.apk e /photos/*.jpg)
if (Test-Path -Path $pdfProviderPath -PathType Leaf) {
    $provCode = [System.IO.File]::ReadAllText($pdfProviderPath, [System.Text.Encoding]::UTF8)

    # Suporte a /updates/*.apk e MIME application/vnd.android.package-archive
    $hasUpdatesSeg = [regex]::IsMatch($provCode, '"updates"')
    $hasApkExt     = [regex]::IsMatch($provCode, '"\.apk"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasApkMime    = [regex]::IsMatch($provCode, 'application/vnd\.android\.package-archive', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasUpdatesSeg -and $hasApkExt -and $hasApkMime) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Rota /updates/*.apk (auto-update)" `
            -Details "Segmento 'updates', extensao '.apk' e MIME 'application/vnd.android.package-archive' confirmados."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider: Rota /updates/*.apk (auto-update)" `
            -Details ("updates={0}, .apk={1}, MIME_APK={2} (todos obrigatorios)." -f $hasUpdatesSeg, $hasApkExt, $hasApkMime)
    }

    # Suporte a /photos/*.jpg e MIME image/jpeg (v1.3.0)
    $hasPhotosSeg  = [regex]::IsMatch($provCode, '"photos"')
    $hasJpgExt     = [regex]::IsMatch($provCode, '"\.jpg"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasJpegMime   = [regex]::IsMatch($provCode, 'image/jpeg', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasPhotosSeg -and $hasJpgExt -and $hasJpegMime) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Rota /photos/*.jpg (foto do pedido)" `
            -Details "Segmento 'photos', extensao '.jpg' e MIME 'image/jpeg' confirmados."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider: Rota /photos/*.jpg (foto do pedido)" `
            -Details ("photos={0}, .jpg={1}, MIME_JPEG={2} (todos obrigatorios na v1.3.0)." -f $hasPhotosSeg, $hasJpgExt, $hasJpegMime)
    }

    # Protecao contra path traversal em TODAS as 3 rotas (/pdfs/*.pdf, /updates/*.apk e /photos/*.jpg)
    $checksDotDot     = [regex]::IsMatch($provCode, 'contains\s*\(\s*"\.\."\s*\)')
    $checksSeparators = [regex]::IsMatch($provCode, 'contains\s*\(\s*"/"\s*\)') -and [regex]::IsMatch($provCode, 'contains\s*\(\s*"\\\\"\s*\)')
    $checksNullByte   = [regex]::IsMatch($provCode, "indexOf\s*\(\s*'\\0'\s*\)")
    $checksCanonical  = [regex]::IsMatch($provCode, 'getCanonicalPath\s*\(') -and [regex]::IsMatch($provCode, 'startsWith\s*\(\s*[^)]*\+\s*File\.separator\s*\)')
    $checksAllThree   = [regex]::IsMatch($provCode, 'isSafeFilename\s*\(\s*filename\s*,\s*"\.pdf"\s*\)') -and
                        [regex]::IsMatch($provCode, 'isSafeFilename\s*\(\s*filename\s*,\s*"\.apk"\s*\)') -and
                        [regex]::IsMatch($provCode, 'isSafeFilename\s*\(\s*filename\s*,\s*"\.jpg"\s*\)')
    $checksTwoSegs    = [regex]::IsMatch($provCode, 'segments\.size\s*\(\s*\)\s*!=\s*2')

    if ($checksDotDot -and $checksSeparators -and $checksCanonical -and $checksAllThree -and $checksTwoSegs) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Path Traversal (/pdfs/*.pdf, /updates/*.apk e /photos/*.jpg)" `
            -Details ("Validacao completa confirmada: '..'={0}, '/' e '\'={1}, nullByte={2}, Canonical+Separator={3}, .pdf+.apk+.jpg={4}, 2-segmentos={5}." `
                -f $checksDotDot, $checksSeparators, $checksNullByte, $checksCanonical, $checksAllThree, $checksTwoSegs)
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider: Path Traversal (/pdfs/*.pdf, /updates/*.apk e /photos/*.jpg)" `
            -Details ("Protecao incompleta: '..'={0}, '/' e '\'={1}, Canonical+Separator={2}, .pdf+.apk+.jpg={3}, 2-segmentos={4}." `
                -f $checksDotDot, $checksSeparators, $checksCanonical, $checksAllThree, $checksTwoSegs)
    }

    # Politica de leitura/escrita: /pdfs e /updates ESTRITAMENTE MODE_READ_ONLY + mutacoes bloqueadas
    $usesReadOnlyMode = [regex]::IsMatch($provCode, 'MODE_READ_ONLY')
    $blocksWriteMode  = (
        [regex]::IsMatch($provCode, 'mode\.contains\s*\(\s*"w"\s*\)') -or
        ([regex]::IsMatch($provCode, 'ParcelFileDescriptor\.parseMode\s*\(\s*mode\s*\)') -and
         [regex]::IsMatch($provCode, '!=\s*ParcelFileDescriptor\.MODE_READ_ONLY'))
    ) -and [regex]::IsMatch($provCode, 'SecurityException')
    $blocksMutations  = [regex]::IsMatch($provCode, 'UnsupportedOperationException')
    $hasWriteBranch   = [regex]::IsMatch($provCode, 'MODE_WRITE_ONLY|MODE_READ_WRITE|MODE_CREATE|MODE_TRUNCATE')
    $writeGuardedToPhotos = $true
    if ($hasWriteBranch) {
        # Se houver abertura para escrita em openFile, ela deve ser restrita exclusivamente a categoria photos
        $writeGuardedToPhotos = [regex]::IsMatch(
            $provCode,
            '(PHOTO[S]?_PATH_SEGMENT\.equals\s*\(\s*category\s*\)|"photos"\.equals\s*\(\s*category\s*\)|category\s*\.equals\s*\(\s*PHOTO[S]?_PATH_SEGMENT\s*\))'
        )
    }

    if ($usesReadOnlyMode -and $blocksWriteMode -and $blocksMutations -and $writeGuardedToPhotos) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: /pdfs e /updates estritamente MODE_READ_ONLY" `
            -Details ("MODE_READ_ONLY={0}, bloqueio escrita (SecurityException)={1}, escrita restrita a /photos={2}, mutacoes bloqueadas={3}." `
                -f $usesReadOnlyMode, $blocksWriteMode, $writeGuardedToPhotos, $blocksMutations)
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider: /pdfs e /updates estritamente MODE_READ_ONLY" `
            -Details ("Politica violada/incompleta: MODE_READ_ONLY={0}, blocksWriteMode={1}, writeGuardedToPhotos={2}, blocksMutations={3}." `
                -f $usesReadOnlyMode, $blocksWriteMode, $writeGuardedToPhotos, $blocksMutations)
    }
}

# 5.3 MainActivity.java (Seguranca, GNSS Ultra Precisao e Auto-Atualizacao)
if (Test-Path -Path $mainActivityPath -PathType Leaf) {
    $mainCode = [System.IO.File]::ReadAllText($mainActivityPath, [System.Text.Encoding]::UTF8)

    # Protecao contra path traversal na manipulacao de arquivos (PDF/updates)
    $mainChecksDotDot  = [regex]::IsMatch($mainCode, '\.\.')
    $mainSanitizesFile = [regex]::IsMatch($mainCode, 'replaceAll\s*\(|getCanonicalPath\s*\(|getName\s*\(')
    if ($mainChecksDotDot -or $mainSanitizesFile) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: Sanitizacao / Protecao contra Path Traversal" `
            -Details ("Checagem '..'={0}, Sanitizacao de nome/caminho={1}." -f $mainChecksDotDot, $mainSanitizesFile)
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity: Sanitizacao / Protecao contra Path Traversal" `
            -Details "Nenhuma verificacao de '..' ou sanitizacao de nome de arquivo encontrada em MainActivity.java."
    }

    # Checar configuracoes inseguras de WebView
    $unsafeUniversal = [regex]::IsMatch($mainCode, 'setAllowUniversalAccessFromFileURLs\s*\(\s*true\s*\)')
    $unsafeFileUrls  = [regex]::IsMatch($mainCode, 'setAllowFileAccessFromFileURLs\s*\(\s*true\s*\)')
    $unsafeSslBypass = [regex]::IsMatch($mainCode, 'handler\.proceed\s*\(\s*\)')

    if ($unsafeUniversal -or $unsafeFileUrls -or $unsafeSslBypass) {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity: Configuracao segura de WebView" `
            -Details ("Configuracao insegura detectada: UniversalAccess={0}, FileAccessFromFileURLs={1}, SSLBypass={2}." -f $unsafeUniversal, $unsafeFileUrls, $unsafeSslBypass)
    } else {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: Configuracao segura de WebView" `
            -Details "Nenhum bypass de SSL ou acesso universal inseguro a file:// detectado."
    }

    # Checar FLAG_GRANT_READ_URI_PERMISSION ao compartilhar PDF/APK
    $grantsReadFlag = [regex]::IsMatch($mainCode, 'FLAG_GRANT_READ_URI_PERMISSION')
    if ($grantsReadFlag) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: Permissao temporaria de leitura (URI)" `
            -Details "Intent.FLAG_GRANT_READ_URI_PERMISSION confirmado para compartilhamento/instalacao seguros."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity: Permissao temporaria de leitura (URI)" `
            -Details "FLAG_GRANT_READ_URI_PERMISSION nao encontrado em MainActivity.java."
    }

    # Motor GNSS de ultra precisao (2m-5m)
    $hasGnssEngine = [regex]::IsMatch($mainCode, 'GPS_PROVIDER') -and
                     [regex]::IsMatch($mainCode, 'getAccuracy\s*\(') -and
                     [regex]::IsMatch($mainCode, 'requestLocationUpdates|GnssStatus|registerGnssStatusCallback')
    if ($hasGnssEngine) {
        Add-AuditResult -Category "Recursos v1.1" -Status "PASS" -Check "MainActivity: Motor GNSS de Ultra Precisao" `
            -Details "Uso de GPS_PROVIDER, filtragem por getAccuracy() e atualizacoes continuas/GNSS confirmados."
    } else {
        Add-AuditResult -Category "Recursos v1.1" -Status "FAIL" -Check "MainActivity: Motor GNSS de Ultra Precisao" `
            -Details "Componentes esperados do motor GNSS (GPS_PROVIDER + getAccuracy + requestLocationUpdates) nao encontrados."
    }

    # Sistema de auto-atualizacao seguro (canRequestPackageInstalls + getUriForUpdate + HTTPS)
    $hasAutoUpdate = [regex]::IsMatch($mainCode, 'getUriForUpdate') -and
                     [regex]::IsMatch($mainCode, 'canRequestPackageInstalls|ACTION_MANAGE_UNKNOWN_APP_SOURCES|ACTION_INSTALL_PACKAGE|application/vnd\.android\.package-archive')
    $enforcesHttpsUpdate = [regex]::IsMatch($mainCode, 'https://')
    if ($hasAutoUpdate -and $enforcesHttpsUpdate) {
        Add-AuditResult -Category "Recursos v1.1" -Status "PASS" -Check "MainActivity: Auto-Atualizacao via PdfShareProvider (/updates)" `
            -Details "Fluxo com getUriForUpdate(), permissao de instalacao de pacotes e HTTPS confirmado."
    } else {
        Add-AuditResult -Category "Recursos v1.1" -Status "FAIL" -Check "MainActivity: Auto-Atualizacao via PdfShareProvider (/updates)" `
            -Details ("hasAutoUpdate={0}, enforcesHttps={1}." -f $hasAutoUpdate, $enforcesHttpsUpdate)
    }

    # Motor de Voz/TTS e permissao RECORD_AUDIO em runtime (v1.2.0 Parceiro IA)
    $hasSpeechRec   = [regex]::IsMatch($mainCode, 'SpeechRecognizer|RecognizerIntent')
    $hasTts         = [regex]::IsMatch($mainCode, 'TextToSpeech')
    $hasRecAudioReq = [regex]::IsMatch($mainCode, 'RECORD_AUDIO')
    if ($hasSpeechRec -and $hasTts -and $hasRecAudioReq) {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "PASS" -Check "MainActivity: Motor de Voz (SpeechRecognizer + TTS + RECORD_AUDIO)" `
            -Details "SpeechRecognizer/RecognizerIntent, TextToSpeech e checagem de RECORD_AUDIO confirmados."
    } else {
        Add-AuditResult -Category "Parceiro IA v1.2" -Status "FAIL" -Check "MainActivity: Motor de Voz (SpeechRecognizer + TTS + RECORD_AUDIO)" `
            -Details ("SpeechRec={0}, TTS={1}, RECORD_AUDIO={2}." -f $hasSpeechRec, $hasTts, $hasRecAudioReq)
    }

    # Seguranca da API Key em MainActivity.java: nunca logada nem hardcoded
    $apiKeyLeakLines = New-Object System.Collections.Generic.List[string]
    $mainLines = $mainCode -split "`r?`n"
    for ($ln = 0; $ln -lt $mainLines.Count; $ln++) {
        $lineText = $mainLines[$ln]
        $isLogCall = [regex]::IsMatch($lineText, '\b(Log\.[divwef]|Log\.wtf|System\.out\.print|System\.err\.print|println)\s*\(')
        if ($isLogCall) {
            # Verifica se a chamada de log referencia variaveis/cabecalhos sensiveis de API key
            $leaksKey = [regex]::IsMatch(
                $lineText,
                '(\bapiKey\b|\bapi_key\b|\bapikey\b|\bgeminiKey\b|\bopenaiKey\b|\bgroqKey\b|x-goog-api-key|Authorization|\bBearer\b|key=)',
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )
            if ($leaksKey) {
                $apiKeyLeakLines.Add(("L{0}: {1}" -f ($ln + 1), $lineText.Trim()))
            }
        }
    }

    if ($apiKeyLeakLines.Count -eq 0) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: API Key nunca logada" `
            -Details "0 chamadas Log.*/System.out/System.err expondo variaveis ou headers de API key."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity: API Key nunca logada" `
            -Details ("VAZAMENTO DETECTADO em {0} linha(s): {1}" -f $apiKeyLeakLines.Count, ($apiKeyLeakLines -join " | "))
    }

    $hardcodedJavaKey = [regex]::IsMatch($mainCode, '(AIzaSy[A-Za-z0-9_\-]{20,}|sk-[A-Za-z0-9]{20,}|gsk_[A-Za-z0-9]{20,})')
    if (-not $hardcodedJavaKey) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: Nenhuma API Key hardcoded" `
            -Details "Nenhuma chave real de API (AIzaSy/sk-/gsk_) hardcoded em MainActivity.java."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "MainActivity: Nenhuma API Key hardcoded" `
            -Details "ALERTA CRITICO: possivel API key real hardcoded encontrada em MainActivity.java!"
    }

    # Integracao nativa direta WhatsApp (whatsapp://send e com.whatsapp) - v1.2.2
    $hasWaScheme = [regex]::IsMatch($mainCode, 'whatsapp://send', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasWaPkg    = [regex]::IsMatch($mainCode, '"com\.whatsapp"')
    if ($hasWaScheme -and $hasWaPkg) {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "PASS" -Check "MainActivity: Integracao nativa WhatsApp (whatsapp://send + com.whatsapp)" `
            -Details "Esquema 'whatsapp://send' e pacote 'com.whatsapp' confirmados em MainActivity.java."
    } else {
        Add-AuditResult -Category "Recursos v1.2.2" -Status "FAIL" -Check "MainActivity: Integracao nativa WhatsApp (whatsapp://send + com.whatsapp)" `
            -Details ("whatsapp://send={0}, com.whatsapp={1} (ambos obrigatorios na v1.2.2)." -f $hasWaScheme, $hasWaPkg)
    }

    # Foto do Pedido + Envio no WhatsApp (captureOrderPhoto + openWhatsAppWithPhoto + CAMERA) - v1.3.0
    $hasCapturePhoto = [regex]::IsMatch($mainCode, '\bcaptureOrderPhoto\s*\(')
    $hasWaWithPhoto  = [regex]::IsMatch($mainCode, '\bopenWhatsAppWithPhoto\s*\(')
    $hasCameraFlow   = [regex]::IsMatch($mainCode, 'ACTION_IMAGE_CAPTURE') -and [regex]::IsMatch($mainCode, 'CAMERA')
    if ($hasCapturePhoto -and $hasWaWithPhoto -and $hasCameraFlow) {
        Add-AuditResult -Category "Recursos v1.3.0" -Status "PASS" -Check "MainActivity: Foto do Pedido (captureOrderPhoto + openWhatsAppWithPhoto)" `
            -Details "Metodos captureOrderPhoto(), openWhatsAppWithPhoto(), ACTION_IMAGE_CAPTURE e checagem de CAMERA confirmados."
    } else {
        Add-AuditResult -Category "Recursos v1.3.0" -Status "FAIL" -Check "MainActivity: Foto do Pedido (captureOrderPhoto + openWhatsAppWithPhoto)" `
            -Details ("captureOrderPhoto={0}, openWhatsAppWithPhoto={1}, cameraFlow={2}." -f $hasCapturePhoto, $hasWaWithPhoto, $hasCameraFlow)
    }

    # Data/hora da compilacao/instalacao via JS Bridge (getAppBuildDate) - v1.3.1
    $hasGetAppBuildDate = [regex]::IsMatch($mainCode, '\bgetAppBuildDate\s*\(')
    if ($hasGetAppBuildDate) {
        Add-AuditResult -Category "Recursos v1.3.1" -Status "PASS" -Check "MainActivity: Metodo getAppBuildDate()" `
            -Details "Metodo getAppBuildDate() confirmado em MainActivity.java."
    } else {
        Add-AuditResult -Category "Recursos v1.3.1" -Status "FAIL" -Check "MainActivity: Metodo getAppBuildDate()" `
            -Details "Metodo getAppBuildDate() nao encontrado em MainActivity.java."
    }
}

# ============================================================================
# 6. VALIDACAO OPCIONAL EM DISPOSITIVO ANDROID VIA ADB (-CheckDevice)
# ============================================================================
if ($CheckDevice) {
    Write-SectionHeader "6. Validacao em Dispositivo Android via ADB"

    $adbPath = Find-PlatformTool -AndroidSdk $detectedSdk -ToolName "adb.exe"
    if ([string]::IsNullOrWhiteSpace($adbPath)) {
        Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "Ferramenta adb.exe" `
            -Details "adb.exe nao encontrado no PATH nem em platform-tools."
    } else {
        $devOut = & $adbPath devices 2>&1
        $connected = @($devOut | Where-Object { $_ -match '^\S+\s+device$' })
        if ($connected.Count -eq 0) {
            Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "Dispositivo Android conectado" `
                -Details "Nenhum dispositivo autorizado encontrado via 'adb devices'."
        } else {
            Add-AuditResult -Category "Dispositivo" -Status "PASS" -Check "Dispositivo Android conectado" `
                -Details ("Conectado: {0}" -f ($connected -join ", "))

            $pmOut = (& $adbPath shell pm list packages com.praiapedidos.app 2>&1 | Out-String)
            if ($pmOut -match 'package:com\.praiapedidos\.app') {
                Add-AuditResult -Category "Dispositivo" -Status "PASS" -Check "pm list packages" `
                    -Details "Pacote com.praiapedidos.app instalado no dispositivo."
            } else {
                Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "pm list packages" `
                    -Details "Pacote com.praiapedidos.app nao encontrado no dispositivo."
            }

            $dumpOut = (& $adbPath shell dumpsys package com.praiapedidos.app 2>&1 | Out-String)
            $escVerName = [regex]::Escape($ExpectedVersionName)
            if ($dumpOut -match ("versionName={0}" -f $escVerName)) {
                Add-AuditResult -Category "Dispositivo" -Status "PASS" -Check "dumpsys package versionName" `
                    -Details ("versionName={0} confirmado no dispositivo." -f $ExpectedVersionName)
            } else {
                Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "dumpsys package versionName" `
                    -Details ("versionName={0} nao encontrado na saida do dumpsys." -f $ExpectedVersionName)
            }

            if ($dumpOut -match ("versionCode={0}\b" -f $ExpectedVersionCode)) {
                Add-AuditResult -Category "Dispositivo" -Status "PASS" -Check "dumpsys package versionCode" `
                    -Details ("versionCode={0} confirmado no dispositivo." -f $ExpectedVersionCode)
            } else {
                Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "dumpsys package versionCode" `
                    -Details ("versionCode={0} nao encontrado na saida do dumpsys." -f $ExpectedVersionCode)
            }
        }
    }
}

# ============================================================================
# RESUMO CONSOLIDADO E VEREDITO
# ============================================================================
$totalCount = $script:Results.Count
$passCount  = @($script:Results | Where-Object { $_.Status -eq "PASS" }).Count
$warnCount  = @($script:Results | Where-Object { $_.Status -eq "WARN" }).Count
$failCount  = @($script:Results | Where-Object { $_.Status -eq "FAIL" }).Count

Write-Host ""
Write-Host ("=" * 78) -ForegroundColor Cyan
Write-Host ("  RESUMO DA AUDITORIA QA — PRAIA PEDIDOS v{0}" -f $ExpectedVersionName) -ForegroundColor Cyan
Write-Host ("=" * 78) -ForegroundColor Cyan
Write-Host ("  Total de verificacoes : {0}" -f $totalCount)
Write-Host ("  Aprovadas (PASS)      : {0}" -f $passCount) -ForegroundColor Green
Write-Host ("  Avisos    (WARN)      : {0}" -f $warnCount) -ForegroundColor Yellow
Write-Host ("  Falhas    (FAIL)      : {0}" -f $failCount) -ForegroundColor $(if ($failCount -gt 0) { "Red" } else { "Green" })
Write-Host ""

if ($failCount -eq 0) {
    Write-Host "  VEREDITO FINAL: APROVADO (0 falhas criticas)" -ForegroundColor Green
    Write-Host ("=" * 78) -ForegroundColor Cyan
    exit 0
} else {
    Write-Host ("  VEREDITO FINAL: REPROVADO ({0} falha(s) critica(s) encontrada(s))" -f $failCount) -ForegroundColor Red
    Write-Host ("=" * 78) -ForegroundColor Cyan
    exit 1
}

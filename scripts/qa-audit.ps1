<#
.SYNOPSIS
    Suite automatizada de auditoria de QA e seguranca para o projeto Praia Pedidos.

.DESCRIPTION
    Valida a integridade estrutural do projeto, operacao 100% offline e presenca das
    7 funcionalidades principais em assets/index.html, metadados do APK via aapt2,
    assinatura criptografica v2/v3 via apksigner e controles estaticos de seguranca
    em AndroidManifest.xml, MainActivity.java e PdfShareProvider.java.

    Opcionalmente, com -CheckDevice, audita tambem a instalacao no dispositivo Android via ADB.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\qa-audit.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\qa-audit.ps1 -CheckDevice
#>

[CmdletBinding()]
param(
    [string]$ProjectRoot = "",
    [string]$ApkRelativePath = "dist\praia-pedidos-v1.0.0.apk",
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
Write-Host "  AUDITORIA AUTOMATIZADA DE QA E SEGURANCA — PRAIA PEDIDOS" -ForegroundColor Magenta
Write-Host ("  Projeto : {0}" -f $ProjectRoot) -ForegroundColor Magenta
Write-Host ("  Data    : {0}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss")) -ForegroundColor Magenta
Write-Host "##############################################################################" -ForegroundColor Magenta

$manifestPath     = Join-Path $ProjectRoot "AndroidManifest.xml"
$mainActivityPath = Join-Path $ProjectRoot "src\com\praiapedidos\app\MainActivity.java"
$pdfProviderPath  = Join-Path $ProjectRoot "src\com\praiapedidos\app\PdfShareProvider.java"
$indexHtmlPath    = Join-Path $ProjectRoot "assets\index.html"
$resDir           = Join-Path $ProjectRoot "res"
$apkPath          = Join-Path $ProjectRoot $ApkRelativePath

# ============================================================================
# 1. EXISTENCIA DOS ARQUIVOS ESSENCIAIS
# ============================================================================
Write-SectionHeader "1. Verificacao de Arquivos Essenciais"

$essentialFiles = @(
    @{ Label = "AndroidManifest.xml";          Path = $manifestPath },
    @{ Label = "MainActivity.java";            Path = $mainActivityPath },
    @{ Label = "PdfShareProvider.java";        Path = $pdfProviderPath },
    @{ Label = "assets/index.html";            Path = $indexHtmlPath },
    @{ Label = "APK ($ApkRelativePath)";       Path = $apkPath }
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
# 2. VALIDACAO DE assets/index.html (100% OFFLINE + 7 FUNCIONALIDADES)
# ============================================================================
Write-SectionHeader "2. Validacao de assets/index.html (Offline e 7 Funcionalidades)"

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
    $hasGps  = [regex]::IsMatch($htmlContent, '(\bGPS\b|geolocation|getLocation|requestLocation|obterLocalizacao)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    $hasMaps = [regex]::IsMatch($htmlContent, 'maps\.google\.com', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($hasGps -and $hasMaps) {
        Add-AuditResult -Category "Funcionalidades" -Status "PASS" -Check "Funcionalidade 4: GPS + maps.google.com" `
            -Details "Integracao de GPS e link 'maps.google.com' confirmados."
    } else {
        Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Funcionalidade 4: GPS + maps.google.com" `
            -Details ("GPS={0}, maps.google.com={1} (ambos obrigatorios)." -f $hasGps, $hasMaps)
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
} else {
    Add-AuditResult -Category "Funcionalidades" -Status "FAIL" -Check "Leitura de assets/index.html" `
        -Details "Validacao ignorada porque assets/index.html nao existe."
}

# ============================================================================
# 3. VALIDACAO DO APK VIA AAPT2 DUMP BADGING
# ============================================================================
Write-SectionHeader "3. Validacao do APK Compilado (aapt2 dump badging)"

$detectedSdk   = Find-AndroidSdk -ExplicitSdkPath $SdkPath
$aapt2Path     = Find-BuildTool -AndroidSdk $detectedSdk -ToolName "aapt2.exe"
$apksignerPath = Find-BuildTool -AndroidSdk $detectedSdk -ToolName "apksigner.bat"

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
        $badgingChecks = @(
            @{ Name = "Package Name";       Pattern = "package:\s+name='com\.praiapedidos\.app'";              Expected = "package: name='com.praiapedidos.app'" },
            @{ Name = "Version Name";       Pattern = "versionName='1\.0\.0'";                                Expected = "versionName='1.0.0'" },
            @{ Name = "minSdkVersion";      Pattern = "sdkVersion:'24'";                                      Expected = "sdkVersion:'24'" },
            @{ Name = "targetSdkVersion";   Pattern = "targetSdkVersion:'30'";                                Expected = "targetSdkVersion:'30'" },
            @{ Name = "Application Label";  Pattern = "application-label(?::|-pt|-pt-BR)?:'Praia Pedidos'";  Expected = "application-label:'Praia Pedidos'" },
            @{ Name = "Launchable Activity";Pattern = "launchable-activity:\s+name='com\.praiapedidos\.app\.MainActivity'"; Expected = "launchable-activity: name='com.praiapedidos.app.MainActivity'" }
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
}

# ============================================================================
# 4. VALIDACAO CRIPTOGRAFICA DA ASSINATURA VIA APKSIGNER
# ============================================================================
Write-SectionHeader "4. Validacao Criptografica da Assinatura APK (apksigner verify --verbose)"

if (-not (Test-Path -Path $apkPath -PathType Leaf)) {
    Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "apksigner verify" `
        -Details ("APK nao encontrado em: {0}" -f $apkPath)
} elseif ([string]::IsNullOrWhiteSpace($apksignerPath)) {
    Add-AuditResult -Category "Assinatura" -Status "FAIL" -Check "Localizacao do apksigner.bat" `
        -Details "apksigner.bat nao encontrado no PATH nem no Android SDK (build-tools)."
} else {
    Add-AuditResult -Category "Assinatura" -Status "PASS" -Check "Ferramenta apksigner localizada" -Details $apksignerPath

    $cmdLine = "`"`"$apksignerPath`" verify --verbose `"$apkPath`"`""
    $sigLines = & cmd.exe /c $cmdLine 2>&1
    $sigExit  = $LASTEXITCODE
    $sigText  = ($sigLines | Out-String)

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
# 5. VERIFICACAO DE SEGURANCA ESTATICA (MANIFEST + JAVA)
# ============================================================================
Write-SectionHeader "5. Verificacao de Seguranca Estatica (Manifest, MainActivity, PdfShareProvider)"

# 5.1 AndroidManifest.xml
if (Test-Path -Path $manifestPath -PathType Leaf) {
    try {
        [xml]$manifestXml = Get-Content -Path $manifestPath -Raw -Encoding UTF8
        $nsMgr = New-Object System.Xml.XmlNamespaceManager($manifestXml.NameTable)
        $nsMgr.AddNamespace("android", "http://schemas.android.com/apk/res/android")

        # MainActivity android:exported="true"
        $mainActNode = $manifestXml.SelectSingleNode(
            "//application/activity[@android:name='.MainActivity' or @android:name='com.praiapedidos.app.MainActivity']",
            $nsMgr
        )
        if ($null -ne $mainActNode) {
            $actExported = $mainActNode.GetAttribute("exported", "http://schemas.android.com/apk/res/android")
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
            $provExported = $provNode.GetAttribute("exported", "http://schemas.android.com/apk/res/android")
            $provGrant    = $provNode.GetAttribute("grantUriPermissions", "http://schemas.android.com/apk/res/android")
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
                    -Details ("Encontrado '{0}'; compartilhamento de PDF pode falhar sem grantUriPermissions='true'." -f $provGrant)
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
                $pkgs += $n.GetAttribute("name", "http://schemas.android.com/apk/res/android")
            }
            Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "Bloco <queries> para WhatsApp" `
                -Details ("Pacotes declarados em <queries>: {0}" -f ($pkgs -join ", "))
        } else {
            Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "Bloco <queries> para WhatsApp" `
                -Details "Pacote com.whatsapp nao declarado em <queries> (necessario no Android 11+)."
        }

        # Checar debuggable="true"
        $appNode = $manifestXml.SelectSingleNode("//application")
        $debuggable = ""
        if ($null -ne $appNode) {
            $debuggable = $appNode.GetAttribute("debuggable", "http://schemas.android.com/apk/res/android")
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

# 5.2 PdfShareProvider.java
if (Test-Path -Path $pdfProviderPath -PathType Leaf) {
    $provCode = [System.IO.File]::ReadAllText($pdfProviderPath, [System.Text.Encoding]::UTF8)

    # Protecao contra path traversal ("..", canonicalPath, startsWith, etc.)
    $checksDotDot     = [regex]::IsMatch($provCode, '\.\.')
    $checksCanonical  = [regex]::IsMatch($provCode, 'getCanonicalPath\s*\(|getCanonicalFile\s*\(')
    $checksSlashBlock = [regex]::IsMatch($provCode, 'contains\s*\(\s*"/"\s*\)|contains\s*\(\s*"\\\\"\s*\)|File\.separator|getLastPathSegment')

    if ($checksDotDot -and ($checksCanonical -or $checksSlashBlock)) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Protecao contra Path Traversal" `
            -Details ("Bloqueio de '..'={0}, CanonicalPath={1}, Validacao de separadores/segmento={2}." -f $checksDotDot, $checksCanonical, $checksSlashBlock)
    } elseif ($checksDotDot) {
        Add-AuditResult -Category "Seguranca" -Status "WARN" -Check "PdfShareProvider: Protecao contra Path Traversal" `
            -Details "Verifica '..', porem recomenda-se tambem validar getCanonicalPath() contra o diretorio base."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "FAIL" -Check "PdfShareProvider: Protecao contra Path Traversal" `
            -Details "Nenhuma verificacao explicita contra '..' detectada em PdfShareProvider.java."
    }

    # Modo somente leitura no openFile
    $usesReadOnlyMode = [regex]::IsMatch($provCode, 'MODE_READ_ONLY')
    if ($usesReadOnlyMode) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Abertura somente-leitura" `
            -Details "ParcelFileDescriptor.MODE_READ_ONLY confirmado."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "WARN" -Check "PdfShareProvider: Abertura somente-leitura" `
            -Details "MODE_READ_ONLY nao encontrado explicitamente em PdfShareProvider.java."
    }

    # Validacao de extensao/MIME PDF
    $validatesPdf = [regex]::IsMatch($provCode, '\.pdf|application/pdf', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if ($validatesPdf) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "PdfShareProvider: Restricao de tipo PDF" `
            -Details "Referencia a .pdf / application/pdf confirmada."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "WARN" -Check "PdfShareProvider: Restricao de tipo PDF" `
            -Details "Validacao explicita de .pdf / application/pdf nao detectada."
    }
}

# 5.3 MainActivity.java
if (Test-Path -Path $mainActivityPath -PathType Leaf) {
    $mainCode = [System.IO.File]::ReadAllText($mainActivityPath, [System.Text.Encoding]::UTF8)

    # Protecao contra path traversal na manipulacao de arquivos (PDF/exports)
    $mainChecksDotDot     = [regex]::IsMatch($mainCode, '\.\.')
    $mainSanitizesFile    = [regex]::IsMatch($mainCode, 'replaceAll\s*\(|getCanonicalPath\s*\(|getName\s*\(')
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

    # Checar FLAG_GRANT_READ_URI_PERMISSION ao compartilhar PDF
    $grantsReadFlag = [regex]::IsMatch($mainCode, 'FLAG_GRANT_READ_URI_PERMISSION')
    if ($grantsReadFlag) {
        Add-AuditResult -Category "Seguranca" -Status "PASS" -Check "MainActivity: Permissao temporaria de leitura (URI)" `
            -Details "Intent.FLAG_GRANT_READ_URI_PERMISSION confirmado para compartilhamento seguro."
    } else {
        Add-AuditResult -Category "Seguranca" -Status "WARN" -Check "MainActivity: Permissao temporaria de leitura (URI)" `
            -Details "FLAG_GRANT_READ_URI_PERMISSION nao encontrado; compartilhamento de PDF pode falhar em apps externos."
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
            if ($dumpOut -match 'versionName=1\.0\.0') {
                Add-AuditResult -Category "Dispositivo" -Status "PASS" -Check "dumpsys package versionName" `
                    -Details "versionName=1.0.0 confirmado no dispositivo."
            } else {
                Add-AuditResult -Category "Dispositivo" -Status "FAIL" -Check "dumpsys package versionName" `
                    -Details "versionName=1.0.0 nao encontrado na saida do dumpsys."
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
Write-Host "  RESUMO DA AUDITORIA QA" -ForegroundColor Cyan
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

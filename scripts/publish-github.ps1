<#
.SYNOPSIS
    Publica o projeto Praia Pedidos no GitHub (repositorio publico) e cria/atualiza a Release com links diretos dos APKs no repositorio.

.DESCRIPTION
    Usa o GitHub CLI (`gh`) autenticado na conta `licettilucas-alt`:
    1. Verifica se o repositorio `licettilucas-alt/praia-pedidos` existe; caso contrario, cria como publico (mantendo o existente publico).
    2. Se `git.exe` estiver disponivel (e -ForceApi nao for informado), faz commit e push na branch `main`.
       Caso `git.exe` nao esteja acessivel (ou o push falhe por restricao de ambiente), envia todos os arquivos-fonte
       (incluindo `res/values/build_info.xml` e `version.json`) e os artefatos de distribuicao
       (`dist/praia-pedidos-v1.3.1.apk`, `dist/praia-pedidos-latest.apk`) diretamente via GitHub Contents API
       (`gh api -X PUT repos/.../contents/...`) em Base64, com verificacao de `sha` para idempotencia.
    3. Cria ou atualiza a Release `v1.3.1` via `api.github.com` (sem upload binario para `uploads.github.com`),
       apontando nas notas os links diretos para `dist/praia-pedidos-v1.3.1.apk` e `dist/praia-pedidos-latest.apk`.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\scripts\publish-github.ps1
#>

[CmdletBinding()]
param(
    [string]$Repo = "licettilucas-alt/praia-pedidos",
    [string]$Branch = "main",
    [string]$ReleaseTag = "v1.3.2",
    [string]$ReleaseTitle = "Praia Pedidos v1.3.2",
    [string]$ApkRelativePath = "dist\praia-pedidos-v1.3.2.apk",
    [string]$LatestApkRelativePath = "dist\praia-pedidos-latest.apk",
    [string]$CommitMessage = "feat: publicar Praia Pedidos v1.3.2 (WhatsApp Business + envio automatico + resumo + numeracao + arrastar)",
    [switch]$ForceApi
)

$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Split-Path -Parent $scriptDir
Set-Location $projectRoot

Write-Host "=================================================" -ForegroundColor Cyan
Write-Host "  Praia Pedidos - Publicacao GitHub ($ReleaseTag)" -ForegroundColor Cyan
Write-Host "=================================================" -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# Funcoes auxiliares
# ---------------------------------------------------------------------------

function Resolve-GhExecutable {
    $cmd = Get-Command gh -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }

    $candidates = @(
        (Join-Path $env:USERPROFILE ".gemini\antigravity\bin\gh.cmd"),
        (Join-Path $env:USERPROFILE ".gemini\config\plugins\github\skills\github\scripts\gh.cmd"),
        "C:\Program Files\GitHub CLI\gh.exe"
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return $candidate
        }
    }

    throw "GitHub CLI (gh) nao encontrado no PATH nem nos caminhos padrao."
}

function Resolve-GitExecutable {
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }

    $staticCandidates = @(
        "C:\Program Files\Git\cmd\git.exe",
        "C:\Program Files\Git\bin\git.exe",
        "C:\Program Files (x86)\Git\cmd\git.exe",
        "C:\Program Files (x86)\Git\bin\git.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\Git\cmd\git.exe"),
        (Join-Path $env:USERPROFILE "scoop\shims\git.exe"),
        "C:\ProgramData\chocolatey\bin\git.exe"
    )
    foreach ($candidate in $staticCandidates) {
        if ($candidate -and (Test-Path $candidate)) {
            return $candidate
        }
    }

    $ghDesktopPattern = Join-Path $env:LOCALAPPDATA "GitHubDesktop\app-*\resources\app\git\cmd\git.exe"
    $ghDesktopGit = Get-Item -Path $ghDesktopPattern -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if ($ghDesktopGit) {
        return $ghDesktopGit.FullName
    }

    return $null
}

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$Executable,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$ThrowOnError
    )

    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $rawOutput = & $Executable @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
    }

    $textOutput = (($rawOutput | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine).Trim()

    if ($ThrowOnError -and $exitCode -ne 0) {
        throw "Falha ao executar '$Executable $($Arguments -join ' ')' (exit $exitCode):`n$textOutput"
    }

    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output   = $textOutput
    }
}

function Get-GitBlobSha1 {
    param([byte[]]$Bytes)

    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes(("blob {0}`0" -f $Bytes.Length))
    $combined = New-Object byte[] ($headerBytes.Length + $Bytes.Length)
    [System.Buffer]::BlockCopy($headerBytes, 0, $combined, 0, $headerBytes.Length)
    [System.Buffer]::BlockCopy($Bytes, 0, $combined, $headerBytes.Length, $Bytes.Length)

    $sha1 = [System.Security.Cryptography.SHA1]::Create()
    try {
        $hash = $sha1.ComputeHash($combined)
        return ([System.BitConverter]::ToString($hash) -replace "-", "").ToLowerInvariant()
    } finally {
        $sha1.Dispose()
    }
}

function ConvertTo-JsonStringLiteral {
    param([string]$Value)
    return (ConvertTo-Json -InputObject $Value -Compress)
}

function Get-SourceFilesToPublish {
    param(
        [string]$RootDir,
        [string[]]$ExtraRelativeFiles = @()
    )

    $rootFiles = @(
        "README.md",
        "AndroidManifest.xml",
        "build.ps1",
        "version.json",
        ".gitignore"
    )

    $sourceDirs = @(
        "src",
        "res",
        "assets",
        "scripts"
    )

    $excludedExtensions = @(".keystore", ".jks", ".idsig", ".tmp", ".log")
    $excludedNames = @(".DS_Store", "Thumbs.db", "desktop.ini", "unaligned.apk", "aligned.apk")

    $collected = New-Object System.Collections.Generic.List[System.IO.FileInfo]
    $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($rel in $rootFiles) {
        $full = Join-Path $RootDir $rel
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $fi = Get-Item -LiteralPath $full -Force
            if ($seenPaths.Add($fi.FullName)) {
                $collected.Add($fi)
            }
        }
    }

    foreach ($dirName in $sourceDirs) {
        $dirPath = Join-Path $RootDir $dirName
        if (-not (Test-Path -LiteralPath $dirPath -PathType Container)) {
            continue
        }

        $items = Get-ChildItem -LiteralPath $dirPath -Recurse -File -Force | Sort-Object FullName
        foreach ($item in $items) {
            $ext = $item.Extension.ToLowerInvariant()
            if ($excludedExtensions -contains $ext) { continue }
            if ($excludedNames -contains $item.Name) { continue }
            if ($item.Name.ToLowerInvariant().EndsWith(".unaligned.apk")) { continue }
            if ($seenPaths.Add($item.FullName)) {
                $collected.Add($item)
            }
        }
    }

    foreach ($extraRel in $ExtraRelativeFiles) {
        if ([string]::IsNullOrWhiteSpace($extraRel)) { continue }
        $extraFull = if ([System.IO.Path]::IsPathRooted($extraRel)) {
            $extraRel
        } else {
            Join-Path $RootDir $extraRel
        }
        if (Test-Path -LiteralPath $extraFull -PathType Leaf) {
            $fi = Get-Item -LiteralPath $extraFull -Force
            if ($seenPaths.Add($fi.FullName)) {
                $collected.Add($fi)
            }
        }
    }

    return $collected
}

function Publish-ViaContentsApi {
    param(
        [string]$GhExe,
        [string]$RepoName,
        [string]$TargetBranch,
        [string]$RootDir,
        [string]$Message,
        [string[]]$ExtraRelativeFiles = @()
    )

    $files = Get-SourceFilesToPublish -RootDir $RootDir -ExtraRelativeFiles $ExtraRelativeFiles
    if ($files.Count -eq 0) {
        throw "Nenhum arquivo-fonte encontrado para publicacao via GitHub Contents API."
    }

    Write-Host ("Publicando {0} arquivo(s) via GitHub Contents API (branch: {1})..." -f $files.Count, $TargetBranch) -ForegroundColor Yellow

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $rootPrefix = $RootDir.TrimEnd('\', '/') + '\'

    $index = 0
    $createdCount = 0
    $updatedCount = 0
    $skippedCount = 0

    foreach ($file in $files) {
        $index++
        $relWin = $file.FullName.Substring($rootPrefix.Length)
        $relPosix = $relWin.Replace('\', '/')
        $encodedPath = (($relPosix -split '/') | ForEach-Object { [System.Uri]::EscapeDataString($_) }) -join '/'

        $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
        $localBlobSha = Get-GitBlobSha1 -Bytes $bytes
        $base64Content = [Convert]::ToBase64String($bytes)

        # Verifica existencia e sha remoto para garantir idempotencia
        $existingSha = $null
        $getRes = Invoke-Native -Executable $GhExe -Arguments @(
            "api",
            "repos/$RepoName/contents/${encodedPath}?ref=$TargetBranch",
            "--jq", ".sha"
        )
        if ($getRes.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($getRes.Output)) {
            $candidateSha = ($getRes.Output -split "`r?`n" | Select-Object -First 1).Trim()
            if ($candidateSha -match '^[0-9a-fA-F]{40}$') {
                $existingSha = $candidateSha.ToLowerInvariant()
            }
        }

        if ($existingSha -and ($existingSha -eq $localBlobSha)) {
            $skippedCount++
            Write-Host ("  [{0}/{1}] Inalterado (ignorado): {2}" -f $index, $files.Count, $relPosix) -ForegroundColor DarkGray
            continue
        }

        $actionLabel = if ($existingSha) { "Atualizar" } else { "Adicionar" }
        $fileCommitMsg = "{0} ({1}: {2})" -f $Message, $actionLabel, $relPosix

        # Monta JSON manualmente para evitar limites do ConvertTo-Json em arquivos maiores
        $jsonParts = New-Object System.Collections.Generic.List[string]
        $jsonParts.Add('"message":' + (ConvertTo-JsonStringLiteral $fileCommitMsg))
        $jsonParts.Add('"content":"' + $base64Content + '"')
        $jsonParts.Add('"branch":' + (ConvertTo-JsonStringLiteral $TargetBranch))
        if ($existingSha) {
            $jsonParts.Add('"sha":' + (ConvertTo-JsonStringLiteral $existingSha))
        }
        $payloadJson = "{" + ($jsonParts -join ",") + "}"

        $tempPayload = [System.IO.Path]::GetTempFileName()
        try {
            [System.IO.File]::WriteAllText($tempPayload, $payloadJson, $utf8NoBom)

            $putRes = Invoke-Native -Executable $GhExe -Arguments @(
                "api",
                "-X", "PUT",
                "repos/$RepoName/contents/$encodedPath",
                "--input", $tempPayload,
                "--jq", ".content.path"
            ) -ThrowOnError

            if ($existingSha) {
                $updatedCount++
                Write-Host ("  [{0}/{1}] Atualizado: {2}" -f $index, $files.Count, $relPosix) -ForegroundColor Green
            } else {
                $createdCount++
                Write-Host ("  [{0}/{1}] Enviado:    {2}" -f $index, $files.Count, $relPosix) -ForegroundColor Green
            }
        } finally {
            if (Test-Path -LiteralPath $tempPayload) {
                Remove-Item -LiteralPath $tempPayload -Force -ErrorAction SilentlyContinue
            }
        }
    }

    Write-Host ("Resumo Contents API: {0} criado(s), {1} atualizado(s), {2} inalterado(s)." -f $createdCount, $updatedCount, $skippedCount) -ForegroundColor Cyan
}

function Publish-ViaGit {
    param(
        [string]$GitExe,
        [string]$RepoName,
        [string]$TargetBranch,
        [string]$AuthorLogin,
        [string]$Message
    )

    Write-Host ("Publicando via Git ({0}) na branch '{1}'..." -f $GitExe, $TargetBranch) -ForegroundColor Yellow

    if (-not (Test-Path (Join-Path $projectRoot ".git"))) {
        Invoke-Native -Executable $GitExe -Arguments @("init") -ThrowOnError | Out-Null
    }

    Invoke-Native -Executable $GitExe -Arguments @("checkout", "-B", $TargetBranch) -ThrowOnError | Out-Null

    $nameRes = Invoke-Native -Executable $GitExe -Arguments @("config", "user.name")
    if ($nameRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($nameRes.Output)) {
        Invoke-Native -Executable $GitExe -Arguments @("config", "user.name", $AuthorLogin) -ThrowOnError | Out-Null
    }

    $emailRes = Invoke-Native -Executable $GitExe -Arguments @("config", "user.email")
    if ($emailRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($emailRes.Output)) {
        $noreplyEmail = "{0}@users.noreply.github.com" -f $AuthorLogin
        Invoke-Native -Executable $GitExe -Arguments @("config", "user.email", $noreplyEmail) -ThrowOnError | Out-Null
    }

    $remoteUrl = "https://github.com/$RepoName.git"
    $originRes = Invoke-Native -Executable $GitExe -Arguments @("remote", "get-url", "origin")
    if ($originRes.ExitCode -ne 0) {
        Invoke-Native -Executable $GitExe -Arguments @("remote", "add", "origin", $remoteUrl) -ThrowOnError | Out-Null
    } elseif ($originRes.Output.Trim() -ne $remoteUrl) {
        Invoke-Native -Executable $GitExe -Arguments @("remote", "set-url", "origin", $remoteUrl) -ThrowOnError | Out-Null
    }

    Invoke-Native -Executable $GitExe -Arguments @("add", "-A") -ThrowOnError | Out-Null

    $statusRes = Invoke-Native -Executable $GitExe -Arguments @("status", "--porcelain") -ThrowOnError
    $hasHead = (Invoke-Native -Executable $GitExe -Arguments @("rev-parse", "--verify", "HEAD")).ExitCode -eq 0

    if (-not [string]::IsNullOrWhiteSpace($statusRes.Output) -or -not $hasHead) {
        Invoke-Native -Executable $GitExe -Arguments @("commit", "-m", $Message) -ThrowOnError | Out-Null
        Write-Host "Commit local criado com sucesso." -ForegroundColor Green
    } else {
        Write-Host "Nenhuma alteracao nova para commit local." -ForegroundColor DarkGray
    }

    $pushRes = Invoke-Native -Executable $GitExe -Arguments @("push", "-u", "origin", $TargetBranch)
    if ($pushRes.ExitCode -ne 0) {
        Write-Warning ("git push falhou (exit {0}): {1}" -f $pushRes.ExitCode, $pushRes.Output)
        return $false
    }

    Write-Host "Push via Git concluido com sucesso." -ForegroundColor Green
    return $true
}

# ---------------------------------------------------------------------------
# 1. Validar gh CLI e autenticacao
# ---------------------------------------------------------------------------

$ghExe = Resolve-GhExecutable
Write-Host "[1/4] Validando autenticacao do GitHub CLI ($ghExe)..." -ForegroundColor Yellow

$userRes = Invoke-Native -Executable $ghExe -Arguments @("api", "user", "--jq", ".login")
if ($userRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($userRes.Output)) {
    throw "GitHub CLI nao esta autenticado. Verifique 'gh auth status'. Detalhe: $($userRes.Output)"
}
$ghLogin = ($userRes.Output -split "`r?`n" | Select-Object -First 1).Trim()
Write-Host ("  Autenticado como: {0}" -f $ghLogin) -ForegroundColor Green

# ---------------------------------------------------------------------------
# 2. Verificar ou criar repositorio publico
# ---------------------------------------------------------------------------

Write-Host "[2/4] Verificando repositorio '$Repo'..." -ForegroundColor Yellow
$repoView = Invoke-Native -Executable $ghExe -Arguments @(
    "repo", "view", $Repo, "--json", "nameWithOwner,url,isPrivate"
)

if ($repoView.ExitCode -ne 0) {
    Write-Host "  Repositorio nao encontrado. Criando como publico..." -ForegroundColor Yellow
    $emDash = [char]0x2014
    $aAcute = [char]0x00E1
    $cCedil = [char]0x00E7
    $description = "Praia Pedidos $emDash App Android Nativo de Card${aAcute}pio, WhatsApp, GPS e Finan${cCedil}as"
    Invoke-Native -Executable $ghExe -Arguments @(
        "repo", "create", $Repo,
        "--public",
        "--description", $description
    ) -ThrowOnError | Out-Null
    Write-Host ("  Repositorio publico criado: https://github.com/{0}" -f $Repo) -ForegroundColor Green
} else {
    Write-Host ("  Repositorio ja existe (mantido publico): https://github.com/{0}" -f $Repo) -ForegroundColor Green
}

# ---------------------------------------------------------------------------
# 3. Enviar codigo-fonte (Git se disponivel; fallback para Contents API)
# ---------------------------------------------------------------------------

Write-Host "[3/4] Sincronizando codigo-fonte do projeto..." -ForegroundColor Yellow
$gitExe = if ($ForceApi) { $null } else { Resolve-GitExecutable }

$pushedWithGit = $false
if ($gitExe) {
    Write-Host ("  git.exe detectado em: {0}" -f $gitExe) -ForegroundColor Cyan
    $pushedWithGit = Publish-ViaGit -GitExe $gitExe -RepoName $Repo -TargetBranch $Branch -AuthorLogin $ghLogin -Message $CommitMessage
    if (-not $pushedWithGit) {
        Write-Warning "Alternando automaticamente para GitHub Contents API..."
    }
} else {
    Write-Host "  git.exe nao encontrado (ou modo API forcado). Usando GitHub Contents API." -ForegroundColor Cyan
}

if (-not $pushedWithGit) {
    $distFiles = @(
        "version.json",
        "res\values\build_info.xml",
        $ApkRelativePath,
        $LatestApkRelativePath
    )
    Publish-ViaContentsApi -GhExe $ghExe -RepoName $Repo -TargetBranch $Branch -RootDir $projectRoot -Message $CommitMessage -ExtraRelativeFiles $distFiles
}

# ---------------------------------------------------------------------------
# 4. Criar ou atualizar Release (sem upload para uploads.github.com)
# ---------------------------------------------------------------------------

Write-Host "[4/4] Publicando Release '$ReleaseTag' (links diretos dos APKs no repositorio)..." -ForegroundColor Yellow

$apkFullPath = if ([System.IO.Path]::IsPathRooted($ApkRelativePath)) {
    $ApkRelativePath
} else {
    Join-Path $projectRoot $ApkRelativePath
}

if (-not (Test-Path -LiteralPath $apkFullPath -PathType Leaf)) {
    throw "APK assinado nao encontrado em '$apkFullPath'. Execute .\build.ps1 antes de publicar a Release."
}

$latestApkFullPath = if ([System.IO.Path]::IsPathRooted($LatestApkRelativePath)) {
    $LatestApkRelativePath
} else {
    Join-Path $projectRoot $LatestApkRelativePath
}

$apkItem = Get-Item -LiteralPath $apkFullPath
$apkSizeKb = [Math]::Round($apkItem.Length / 1KB, 1)
$apkHash = (Get-FileHash -LiteralPath $apkFullPath -Algorithm SHA256).Hash

$apkPosixPath = $ApkRelativePath.Replace('\', '/').TrimStart('/')
$latestApkPosixPath = $LatestApkRelativePath.Replace('\', '/').TrimStart('/')

$apkBlobUrl = "https://github.com/$Repo/blob/$Branch/$apkPosixPath"
$apkRawUrl = "https://github.com/$Repo/raw/$Branch/$apkPosixPath"
$latestBlobUrl = "https://github.com/$Repo/blob/$Branch/$latestApkPosixPath"
$latestRawUrl = "https://github.com/$Repo/raw/$Branch/$latestApkPosixPath"
$versionJsonUrl = "https://github.com/$Repo/blob/$Branch/version.json"

$latestStatusNote = if (Test-Path -LiteralPath $latestApkFullPath -PathType Leaf) {
    "- **APK Latest (sempre atualizado):** [$latestApkPosixPath]($latestBlobUrl) ([Download direto]($latestRawUrl))"
} else {
    "- **APK Latest:** ``$latestApkPosixPath``"
}

$releaseNotes = @"
## Praia Pedidos $ReleaseTag

Aplicativo Android nativo (WebView + ponte Java pura, Android SDK 30, sem dependencias externas) para gestao de pedidos, cardapio, foto do guarda-sol, pagamentos (Debito/Credito, Pix e Dinheiro), WhatsApp (disparo imediato, observacoes e copia para Lucas), GPS, contatos, Parceiro IA por voz, atualizacao OTA com exibicao de data e hora da atualizacao e fechamento financeiro em PDF A4.

### Download do APK Assinado (no repositorio)
- **APK ${ReleaseTag}:** [$apkPosixPath]($apkBlobUrl) ([Download direto]($apkRawUrl))
$latestStatusNote
- **Manifesto de versao:** [version.json]($versionJsonUrl)

### Integridade do Artefato
- **Arquivo:** ``$($apkItem.Name)``
- **Tamanho:** $apkSizeKb KB
- **SHA-256:** ``$apkHash``

### Instalacao
Baixe o APK assinado pelos links acima e instale no dispositivo Android (ou via ADB com ``adb install -r $($apkItem.Name)``).
"@

$utf8NoBomNotes = New-Object System.Text.UTF8Encoding($false)
$tempNotesFile = [System.IO.Path]::GetTempFileName()
[System.IO.File]::WriteAllText($tempNotesFile, $releaseNotes, $utf8NoBomNotes)

try {
    $releaseView = Invoke-Native -Executable $ghExe -Arguments @(
        "release", "view", $ReleaseTag,
        "--repo", $Repo,
        "--json", "tagName,url"
    )

    if ($releaseView.ExitCode -eq 0) {
        Write-Host "  Release '$ReleaseTag' ja existe. Atualizando titulo e notas..." -ForegroundColor Yellow
        Invoke-Native -Executable $ghExe -Arguments @(
            "release", "edit", $ReleaseTag,
            "--repo", $Repo,
            "--title", $ReleaseTitle,
            "--notes-file", $tempNotesFile
        ) -ThrowOnError | Out-Null

        $releaseUrl = "https://github.com/$Repo/releases/tag/$ReleaseTag"
        Write-Host ("  Release atualizada com sucesso: {0}" -f $releaseUrl) -ForegroundColor Green
    } else {
        Write-Host "  Criando nova Release '$ReleaseTag'..." -ForegroundColor Yellow
        $createRes = Invoke-Native -Executable $ghExe -Arguments @(
            "release", "create", $ReleaseTag,
            "--repo", $Repo,
            "--target", $Branch,
            "--title", $ReleaseTitle,
            "--notes-file", $tempNotesFile
        ) -ThrowOnError

        $releaseUrl = if (-not [string]::IsNullOrWhiteSpace($createRes.Output)) {
            ($createRes.Output -split "`r?`n" | Select-Object -Last 1).Trim()
        } else {
            "https://github.com/$Repo/releases/tag/$ReleaseTag"
        }
        Write-Host ("  Release criada com sucesso: {0}" -f $releaseUrl) -ForegroundColor Green
    }
} finally {
    if (Test-Path -LiteralPath $tempNotesFile) {
        Remove-Item -LiteralPath $tempNotesFile -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "=================================================" -ForegroundColor Green
Write-Host "  PUBLICACAO NO GITHUB CONCLUIDA COM SUCESSO!" -ForegroundColor Green
Write-Host ("  Repositorio: https://github.com/{0}" -f $Repo) -ForegroundColor Green
Write-Host ("  Release:     {0}" -f $releaseUrl) -ForegroundColor Green
Write-Host ("  APK {0}:  {1}" -f $ReleaseTag, $apkBlobUrl) -ForegroundColor Green
Write-Host ("  APK Latest:  {0}" -f $latestBlobUrl) -ForegroundColor Green
Write-Host "=================================================" -ForegroundColor Green
exit 0

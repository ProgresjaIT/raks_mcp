#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$runtime = Join-Path $PSScriptRoot '.raks-runtime'
$portable = Join-Path $runtime 'node\node.exe'
$systemNode = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

function Test-Node([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $version = & $Path --version
    return $LASTEXITCODE -eq 0 -and $version -match '^v(\d+)\.' -and [int]$Matches[1] -ge 22
}

if (Test-Node $portable) { $node = $portable }
elseif (Test-Node $systemNode.Source) { $node = $systemNode.Source }
else {
    if (Test-Path -LiteralPath (Split-Path -Parent $portable)) {
        throw 'Niekompletna instalacja lokalnego Node w .raks-runtime\node. Przenies ten katalog i ponow setup.'
    }
    $processorArch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $arch = switch ($processorArch) {
        'AMD64' { 'x64' }
        'ARM64' { 'arm64' }
        default { throw 'Automatyczne pobranie Node obsluguje Windows x64 i ARM64.' }
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $release = (Invoke-RestMethod -Uri 'https://nodejs.org/dist/index.json' -TimeoutSec 30) |
        Where-Object { $_.version -match '^v24\.\d+\.\d+$' -and $_.lts -and $_.files -contains "win-$arch-zip" } |
        Select-Object -First 1
    if (-not $release) { throw 'Brak archiwum Node.js 24 LTS dla tej architektury.' }
    $archiveName = "node-$($release.version)-win-$arch.zip"
    $base = "https://nodejs.org/dist/$($release.version)"
    $stage = Join-Path $runtime ('download-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    $archive = Join-Path $stage $archiveName
    try {
        Write-Host "Pobieranie $archiveName"
        Invoke-WebRequest -UseBasicParsing -Uri "$base/$archiveName" -OutFile $archive -TimeoutSec 180
        $manifest = (Invoke-WebRequest -UseBasicParsing -Uri "$base/SHASUMS256.txt" -TimeoutSec 30).Content
        $line = [regex]::Match($manifest, "(?m)^([a-fA-F0-9]{64})[ \t]+\*?$([regex]::Escape($archiveName))\r?$")
        if (-not $line.Success -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $line.Groups[1].Value) {
            throw 'Suma SHA-256 pobranego archiwum nie zgadza sie z manifestem Node.js.'
        }
        Expand-Archive -LiteralPath $archive -DestinationPath $stage
        $source = (Resolve-Path -LiteralPath (Join-Path $stage ([IO.Path]::GetFileNameWithoutExtension($archiveName)))).Path
        $resolvedRuntime = (Resolve-Path -LiteralPath $runtime).Path
        $target = [IO.Path]::GetFullPath((Split-Path -Parent $portable))
        foreach ($path in @($source, $target)) {
            if (-not $path.StartsWith($resolvedRuntime + '\', [StringComparison]::OrdinalIgnoreCase)) {
                throw 'Katalog instalacyjny jest poza katalogiem .raks-runtime.'
            }
        }
        Move-Item -LiteralPath $source -Destination $target
        $node = $portable
    } finally {
        if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive }
        if (-not (Get-ChildItem -LiteralPath $stage -Force | Select-Object -First 1)) { Remove-Item -LiteralPath $stage }
    }
}
if (-not (Test-Node $node)) { throw 'Node.js 22 lub nowszy nie jest dostepny.' }

$npm = Join-Path (Split-Path -Parent $node) 'npm.cmd'
if (-not (Test-Path -LiteralPath $npm -PathType Leaf)) {
    throw 'Wybrana instalacja Node nie zawiera npm.cmd. Zainstaluj standardowa dystrybucje Node.js.'
}
Push-Location -LiteralPath $PSScriptRoot
try {
    & $npm ci --ignore-scripts --no-fund
    if ($LASTEXITCODE -ne 0) { throw "npm ci zakonczyl sie kodem $LASTEXITCODE." }
} finally { Pop-Location }

$ssh = Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue
if (-not $ssh) {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Node i MCP sa gotowe. Brakuje klienta OpenSSH. Zainstaluj funkcje OpenSSH Client w Windows jako administrator, a potem ponow setup.'
    }
    Add-WindowsCapability -Online -Name 'OpenSSH.Client~~~~0.0.1.0' | Out-Null
    if (-not (Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'Klient OpenSSH nie jest jeszcze dostepny. Otworz nowy PowerShell lub uruchom ponownie Windows, jesli instalator tego wymaga.'
    }
}
Write-Host 'RAKS MCP gotowy. Uruchom start-tunnel.ps1 z sesji Windows, w ktorej dziala RAKSSQL.'

#requires -Version 5.1
param([string]$PythonPath)

$ErrorActionPreference = 'Stop'
$venvPython = Join-Path $PSScriptRoot '.venv\Scripts\python.exe'

function Test-Python([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $null = & $Path -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>$null
        return $LASTEXITCODE -eq 0
    } catch { return $false }
}

function Find-Python {
    foreach ($version in @('3.14', '3.13', '3.12', '3.11')) {
        foreach ($root in @('HKCU:', 'HKLM:')) {
            $key = Get-Item -LiteralPath "$root\Software\Python\PythonCore\$version\InstallPath" -ErrorAction SilentlyContinue
            if ($key) {
                $executable = $key.GetValue('ExecutablePath')
                if (-not $executable -and $key.GetValue('')) { $executable = Join-Path ($key.GetValue('')) 'python.exe' }
                if (Test-Python $executable) { return $executable }
            }
        }
        $folder = 'Python' + $version.Replace('.', '')
        $executable = Join-Path $env:LOCALAPPDATA "Programs\Python\$folder\python.exe"
        if (Test-Python $executable) { return $executable }
    }
    foreach ($name in @('python.exe', 'python3.exe')) {
        foreach ($cmd in @(Get-Command $name -CommandType Application -All -ErrorAction SilentlyContinue)) {
            if ($cmd.Source -notlike '*\Microsoft\WindowsApps\*' -and (Test-Python $cmd.Source)) { return $cmd.Source }
        }
    }
}

if ($PythonPath) {
    $basePython = (Resolve-Path -LiteralPath $PythonPath).Path
    if (-not (Test-Python $basePython)) { throw 'PythonPath musi wskazywac na dzialajacy Python 3.11 lub nowszy.' }
} elseif (-not (Test-Python $venvPython)) {
    $basePython = Find-Python
    if (-not $basePython) {
        $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
        if (-not $winget) { throw 'Brakuje WinGet. Zainstaluj Python 3.14 z python.org i wskaz jego python.exe przez -PythonPath.' }
        Write-Host 'Instalacja Pythona 3.14 dla biezacego uzytkownika.'
        & $winget.Source install --id Python.Python.3.14 --exact --source winget --scope user --silent --accept-source-agreements --accept-package-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) { throw "WinGet zakonczyl instalacje kodem $LASTEXITCODE. Mozesz wskazac istniejacy python.exe przez -PythonPath." }
        $basePython = Find-Python
        if (-not $basePython) { throw 'Nie znaleziono nowego python.exe. Otworz ponownie PowerShell i ponow setup.' }
    }
}

if ($basePython) {
    & $basePython -m venv (Join-Path $PSScriptRoot '.venv')
    if ($LASTEXITCODE -ne 0) { throw 'Nie udalo sie utworzyc .venv.' }
}
& $venvPython -m pip --disable-pip-version-check install -r (Join-Path $PSScriptRoot 'requirements.txt')
if ($LASTEXITCODE -ne 0) { throw 'Nie udalo sie zainstalowac zaleznosci MCP.' }

$ssh = Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue
if (-not $ssh) {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Python i MCP sa gotowe. Zainstaluj funkcje OpenSSH Client jako administrator, a potem ponow setup.'
    }
    Add-WindowsCapability -Online -Name 'OpenSSH.Client~~~~0.0.1.0' | Out-Null
    if (-not (Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'Klient OpenSSH nie jest jeszcze dostepny. Otworz nowy PowerShell lub uruchom ponownie Windows, jesli instalator tego wymaga.'
    }
}
Write-Host 'RAKS MCP gotowy. Uruchom start-tunnel.ps1 z sesji Windows, w ktorej dziala RAKSSQL.'

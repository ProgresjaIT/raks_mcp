#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[a-zA-Z0-9](?:[a-zA-Z0-9.-]{0,251}[a-zA-Z0-9])?$')][string]$SshHost,
    [Parameter(Mandatory = $true)][ValidatePattern('^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,63}$')][string]$SshUser,
    [ValidateRange(1,65535)][int]$SshPort = 22,
    [ValidateRange(1024,65535)][int]$RemotePort = 18764,
    [string]$RemoteBind = '127.0.0.1',
    [string]$IdentityFile
)

$ErrorActionPreference = 'Stop'
# Accept loopback or a specific private IPv4 address (for example a Docker bridge).
$ip = $null
if (-not [Net.IPAddress]::TryParse($RemoteBind, [ref]$ip) -or
    $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
    $ip.ToString() -ne $RemoteBind) { throw 'RemoteBind musi byc adresem IPv4.' }
if ($RemoteBind -ne '127.0.0.1' -and $RemoteBind -notmatch '^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)') {
    throw 'RemoteBind musi byc 127.0.0.1 lub konkretnym prywatnym adresem IPv4.'
}

$node = Join-Path $PSScriptRoot '.raks-runtime\node\node.exe'
if (-not (Test-Path -LiteralPath $node -PathType Leaf)) {
    $node = (Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
$ssh = (Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (-not $node -or -not $ssh -or -not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'node_modules\@modelcontextprotocol\sdk\package.json'))) {
    throw 'Brakuje zaleznosci. Uruchom setup.ps1.'
}

$argsForNode = @( (Join-Path $PSScriptRoot 'tunnel.mjs'), $ssh, $SshHost, $SshUser, $SshPort, $RemoteBind, $RemotePort )
if ($IdentityFile) { $argsForNode += (Resolve-Path -LiteralPath $IdentityFile).Path }

$hadToken = Test-Path Env:RAKS_MCP_TOKEN
try {
    if (-not $hadToken) {
        $secret = Read-Host 'Token MCP skonfigurowany tez w OpenHands' -AsSecureString
        $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secret)
        try { $env:RAKS_MCP_TOKEN = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr); $secret.Dispose() }
    }
    & $node @argsForNode
    $result = $LASTEXITCODE
} finally {
    if (-not $hadToken) { Remove-Item Env:RAKS_MCP_TOKEN -ErrorAction SilentlyContinue }
}
exit $result

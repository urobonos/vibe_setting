# set_secret.ps1 - the user (not Claude) stores one server secret in ~/.claude/secrets without showing it.
# usage: powershell -ExecutionPolicy Bypass -File set_secret.ps1 <file-name>
#   file-name: server-develop.pw | server-root.pw | server-<develop|root>-<group>.pw | <develop|root>@<name>.pw
# The value is typed at a hidden prompt, written as UTF-8 one line (no BOM, no newline). Only the length is printed.
# ASCII only: Windows PowerShell 5.1 reads a BOM-less script as the ANSI code page.
param([Parameter(Mandatory = $true)][string]$Name)
if ($Name -notmatch '^(server-(develop|root)(-[A-Za-z0-9_]+)?|(develop|root)@[A-Za-z0-9_.-]+)\.pw$') {
  Write-Host "file-name must be server-develop.pw / server-root.pw / server-<kind>-<group>.pw / <kind>@<name>.pw"
  exit 2
}
$dir = Join-Path $HOME ".claude\secrets"
New-Item -ItemType Directory $dir -Force | Out-Null
$path = Join-Path $dir $Name
if (Test-Path $path) {
  $a = Read-Host "$Name already exists. overwrite? (y/N)"
  if ($a -ne "y") { exit 1 }
}
$s = Read-Host -AsSecureString "value for $Name"
$b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
try { $v = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
if ([string]::IsNullOrEmpty($v)) { Write-Host "empty - nothing written"; exit 1 }
[IO.File]::WriteAllText($path, $v, (New-Object System.Text.UTF8Encoding($false)))
$v = $null
"$Name written: $((Get-Item $path).Length) bytes"

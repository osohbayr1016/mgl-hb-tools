[CmdletBinding()]
param([switch]$CheckOnly, [switch]$Sandbox)

$ErrorActionPreference = 'Stop'
$pkg = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'plugin.json')) | ConvertFrom-Json
$name = [string]$pkg.name
if ($name -cnotmatch '^[A-Z][A-Za-z0-9]{2,39}$' -or $pkg.year -ne 2027 -or
    $pkg.version -notmatch '^\d+\.\d+\.\d+$' -or $pkg.sha256 -notmatch '^[0-9A-Fa-f]{64}$' -or
    $pkg.label -notmatch '^[\p{L}0-9 _.-]{1,60}$') { throw 'Invalid HB package metadata.' }
$id = ([Guid]::ParseExact($pkg.id, 'D')).ToString()
$source = Join-Path $PSScriptRoot "$name.dll"
if ((Get-FileHash -LiteralPath $source).Hash -ne $pkg.sha256) { throw 'Plugin checksum mismatch.' }
if ([Reflection.AssemblyName]::GetAssemblyName($source).Name -cne $name) { throw 'Wrong assembly.' }
if ($CheckOnly) { Write-Output "Verified $name $($pkg.version)"; return }

if ($Sandbox) {
    $root = Join-Path $PSScriptRoot 'sandbox'
    $manifests = Join-Path $root 'manifests'
} else {
    if (!(Test-Path -LiteralPath "$env:ProgramFiles\Autodesk\Revit 2027\Revit.exe")) {
        throw 'Local Revit 2027 is not installed. The ZIP is ready for a licensed PC.'
    }
    if (Get-Process -Name Revit -ErrorAction SilentlyContinue) {
        throw 'Revit is open. Finish your work and close Revit before installation.'
    }
    $root = Join-Path $env:LOCALAPPDATA 'HBTools\Plugins'
    $manifests = Join-Path $env:APPDATA 'Autodesk\Revit\Addins\2027'
}

$folder = Join-Path $root "$name\$($pkg.version)-$($pkg.sha256.Substring(0,12))"
$dll = Join-Path $folder "$name.dll"
$target = Join-Path $manifests "HBTools.$name.addin"
if (Test-Path -LiteralPath $target) {
    [xml]$old = [IO.File]::ReadAllText($target)
    $previous = $old.RevitAddIns.AddIn
    if ($previous.AddInId -ne $id -or $previous.FullClassName -cne "$name.Command" -or $previous.VendorId -ne 'HBTL') {
        throw 'A different add-in owns this manifest. Nothing was replaced.'
    }
}
[void][IO.Directory]::CreateDirectory($folder)
[void][IO.Directory]::CreateDirectory($manifests)
if (![IO.File]::Exists($dll)) { [IO.File]::Copy($source,$dll,$false) }
if ((Get-FileHash -LiteralPath $dll).Hash -ne $pkg.sha256) { throw 'Installed DLL checksum mismatch.' }
$escaped = [Security.SecurityElement]::Escape($dll)
$xml = @"
<?xml version="1.0" encoding="utf-8"?>
<RevitAddIns>
  <AddIn Type="Command">
    <Assembly>$escaped</Assembly>
    <AddInId>$id</AddInId>
    <FullClassName>$name.Command</FullClassName>
    <Text>$($pkg.label)</Text>
    <VendorId>HBTL</VendorId>
    <VendorDescription>HB Tools</VendorDescription>
  </AddIn>
</RevitAddIns>
"@
if ([IO.File]::Exists($target) -and [IO.File]::ReadAllText($target) -ceq $xml) {
    Write-Output "Already installed $name"
    return
}
$temp = "$target.$([guid]::NewGuid().ToString('N')).tmp"
[IO.File]::WriteAllText($temp, $xml, [Text.UTF8Encoding]::new($false))
if ([IO.File]::Exists($target)) { [IO.File]::Replace($temp, $target, [NullString]::Value) }
else { [IO.File]::Move($temp,$target) }
Write-Output "Installed $name at $target"

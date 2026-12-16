[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('setup','verify','new','package','install','watch','connect','doctor')][string]$Action='setup',
    [Parameter(Position=1)][string]$Target='HbSummary',
    [string]$ClientFile,
    [switch]$Sandbox,
    [switch]$SkipLocalPlugin
)
$ErrorActionPreference = 'Stop'
if ($Action -eq 'setup' -and $Target -ne 'HbSummary') { throw 'Use setup -ClientFile with an administrator-issued profile.' }
$env:DOTNET_CLI_TELEMETRY_OPTOUT='1'
$env:DOTNET_NOLOGO='1'
if (![Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Use x64 Windows PowerShell.' }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$local = Join-Path $repo '.local'
$dist = Join-Path $repo 'dist'
$state = Join-Path $env:LOCALAPPDATA 'HBTools'
if ($Sandbox) {
    $state = Join-Path $local 'simulated-user'
    $env:CODEX_HOME = Join-Path $local 'isolated-codex'
    [void][IO.Directory]::CreateDirectory($env:CODEX_HOME)
    if ($Action -in 'connect','doctor','install') { throw 'Sandbox mode supports offline builds and setup only.' }
}
if ($Action -eq 'connect') {
    if ($Target -eq 'HbSummary') { throw 'Pass the path to your private client.json.' }
    $ClientFile = $Target
}
if ($ClientFile) {
    if ($Sandbox -or $Action -notin 'setup','connect') { throw 'A private client profile is only used for setup or connect.' }
    $ClientFile = (Resolve-Path -LiteralPath $ClientFile).Path
    if ($ClientFile -eq "$repo\client.example.json") { throw 'Use an assigned profile, not the example.' }
}
Set-Location -LiteralPath $repo
. "$PSScriptRoot\sdk.ps1"
. "$PSScriptRoot\plugin.ps1"
. "$PSScriptRoot\bridge.ps1"

function New-HbScratch {
    $path = Join-Path $local ('runs\' + [guid]::NewGuid().ToString('N').Substring(0,12))
    [void][IO.Directory]::CreateDirectory($path)
    return $path
}

function Invoke-HbDotnet {
    & $dotnet @args | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "dotnet $($args[0]) failed ($LASTEXITCODE)" }
}

function Publish-HbZip([string]$Folder,[string]$Name,[string]$Group) {
    $output = Join-Path $dist $Group
    [void][IO.Directory]::CreateDirectory($output)
    $temp = Join-Path $scratch "$Name.zip"
    $archive = [IO.Compression.ZipFile]::Open($temp,[IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in (Get-ChildItem -LiteralPath $Folder -File -Recurse | Sort-Object FullName)) {
            $relative = $f.FullName.Substring($Folder.Length+1).Replace('\','/')
            if ($relative -match '(^|/)(client\.json|\.env.*|.*\.(pfx|key|rvt|pdb))$') { throw "Unexpected payload: $relative" }
            $entry = $archive.CreateEntry($relative)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $stream = $entry.Open()
            try {
                $source = $f.OpenRead()
                try { $source.CopyTo($stream) } finally { $source.Dispose() }
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    $hash = (Get-FileHash -LiteralPath $temp).Hash
    $out = Join-Path $output "$Name-$($hash.Substring(0,12)).zip"
    if (![IO.File]::Exists($out)) { [IO.File]::Move($temp,$out) }
    if ((Get-FileHash -LiteralPath $out).Hash -ne $hash) { throw "Existing ZIP does not match: $out" }
    [IO.File]::WriteAllText("$out.sha256","$hash  $([IO.Path]::GetFileName($out))")
    Write-Host "ZIP $out"
    Write-Host "SHA256 $hash"
    return $out
}

$scratch = New-HbScratch
$dotnet = Get-HbSdk -AllowInstall:($Action -eq 'setup')
$env:DOTNET_ROOT = [IO.Path]::GetDirectoryName($dotnet)
$env:PATH = "$env:DOTNET_ROOT;$env:PATH"
Write-Host "SDK $(& $dotnet --version)"
if ($LASTEXITCODE -ne 0) { throw 'SDK selection failed.' }

switch ($Action) {
    'setup' {
        $bridge = Build-HbBridge
        $plugin = Build-HbPlugin 'HbSummary'
        Install-HbBridge $bridge
        if ($Sandbox -or $SkipLocalPlugin) { Write-Host 'Local plugin: sandbox verified, live installation skipped.' }
        elseif (!(Test-Path -LiteralPath "$env:ProgramFiles\Autodesk\Revit 2027\Revit.exe")) {
            Write-Host 'Local plugin: Revit 2027 absent. Compilation and remote development available.'
        } elseif (Get-Process -Name Revit -ErrorAction SilentlyContinue) {
            Write-Host 'Local plugin: deferred while Revit is open. After closing, run hb.cmd install HbSummary.'
        } else { & "$plugin\Install.ps1" }
        Write-Host 'Development setup complete. Restart Codex to load hb-revit.'
        if ($ClientFile) { Connect-HbWorker $ClientFile }
        elseif (![IO.File]::Exists("$state\client.json")) {
            Write-Host 'Remote worker: NOT CONFIGURED. Use hb.cmd connect with your assigned private client.json.'
        } else { Write-Host 'Remote profile found. Run hb.cmd doctor for a read-only mailbox check.' }
    }
    'verify' {
        [void](Build-HbBridge)
        foreach ($dir in Get-ChildItem -LiteralPath "$repo\plugins" -Directory) {
            if (Test-Path -LiteralPath "$($dir.FullName)\plugin.json") { [void](Build-HbPlugin $dir.Name) }
        }
    }
    'new' { New-HbPlugin $Target; [void](Build-HbPlugin $Target) }
    'package' { [void](Build-HbPlugin $Target) }
    'install' { $plugin = Build-HbPlugin $Target; & "$plugin\Install.ps1" }
    'watch' { Watch-HbPlugin $Target }
    'connect' { Connect-HbWorker $ClientFile }
    'doctor' {
        $dll = Get-HbInstalledBridge
        Test-HbStdio $dll
        $cli = Get-HbCodex
        if (!(Test-HbRegistration $cli $dll)) { throw 'Run hb.cmd setup to register hb-revit.' }
        Invoke-HbDotnet $dll --status
        Write-Host 'Mailbox accessible. A worker run is still needed to verify real execution.'
    }
}

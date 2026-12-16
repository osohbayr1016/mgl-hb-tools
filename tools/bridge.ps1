function Connect-HbWorker([string]$ProfilePath) {
    $dll = Get-HbInstalledBridge
    Invoke-HbDotnet $dll --check-profile $ProfilePath
    $profileFile = Join-Path $state 'client.json'
    if ($ProfilePath -ne $profileFile -and (![IO.File]::Exists($profileFile) -or
        (Get-FileHash -LiteralPath $ProfilePath).Hash -ne (Get-FileHash -LiteralPath $profileFile).Hash)) {
        $tmp = "$profileFile.$([guid]::NewGuid()).tmp"
        [IO.File]::Copy($ProfilePath,$tmp)
        if ([IO.File]::Exists($profileFile)) { [IO.File]::Replace($tmp,$profileFile,"$tmp.bak") }
        else { [IO.File]::Move($tmp,$profileFile) }
    }
    Invoke-HbDotnet $dll --status
    Write-Host 'Mailbox readable. Worker execution has not been tested.'
}

function Test-HbStdio([string]$Dll) {
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $dotnet
    $info.Arguments = '"' + $Dll + '"'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $requests = @(
            '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"hb-check","version":"1"}}}',
            '{"jsonrpc":"2.0","method":"notifications/initialized"}',
            '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
        )
        foreach ($request in $requests) {
            $process.StandardInput.WriteLine($request)
            if ($request -like '*notifications/initialized*') { continue }
            $read = $process.StandardOutput.ReadLineAsync()
            if (!$read.Wait(20000)) { throw 'MCP handshake timed out.' }
            $reply = $read.Result | ConvertFrom-Json
            if (!$reply.result -or $reply.error) { throw 'MCP protocol failure.' }
        }
        $names = ($reply.result.tools.name | Sort-Object) -join ','
        if ($names -ne 'revit_models,revit_submit,revit_sync') { throw "Unexpected tools: $names" }
        Write-Host "MCP stdio passed: $names"
    } finally {
        $process.StandardInput.Close()
        [void]$process.WaitForExit(5000)
        $process.Dispose()
    }
}

function Build-HbBridge {
    $project = Join-Path $repo 'src\Bridge\Bridge.csproj'
    $folder = Join-Path $scratch 'bridge'
    Invoke-HbDotnet restore $project --locked-mode --configfile "$repo\NuGet.Config"
    Invoke-HbDotnet publish $project -c Release --no-restore -o $folder
    $archive = Publish-HbZip $folder 'HbBridge' 'Bridge'
    $expanded = Join-Path $scratch 'bridge-check'
    [IO.Compression.ZipFile]::ExtractToDirectory($archive,$expanded)
    Invoke-HbDotnet "$expanded\HbBridge.dll" --self-test
    Test-HbStdio "$expanded\HbBridge.dll"
    return $archive
}

function Get-HbCodex {
    $found = Get-Command codex.exe,codex.cmd -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    $extension = Get-ChildItem -Path "$HOME\.vscode\extensions\openai.chatgpt-*\bin\windows-x86_64\codex.exe" -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    if ($extension) { return $extension.FullName }
    $desktop = Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($desktop) {
        $appCli = Join-Path $desktop.InstallLocation 'app\resources\codex.exe'
        if (Test-Path -LiteralPath $appCli -PathType Leaf) { return $appCli }
    }
    throw 'No Codex executable found. Install Codex CLI for this account and retry setup.'
}

function Get-HbInstalledBridge {
    $marker = Join-Path $state 'bridge-version.txt'
    if (![IO.File]::Exists($marker)) { throw 'First run hb.cmd setup.' }
    $version = [IO.File]::ReadAllText($marker).Trim()
    if ($version -notmatch '^[0-9a-f]{64}$') { throw 'Invalid bridge marker.' }
    $dll = Join-Path $state "Bridge\$($version.Substring(0,12))\HbBridge.dll"
    if (![IO.File]::Exists($dll)) { throw 'Bridge missing. Re-run hb.cmd setup.' }
    return $dll
}

function Test-HbRegistration([string]$Cli,[string]$Dll) {
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $result = & $Cli mcp get hb-revit --json 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previousPreference }
    if ($code -ne 0) {
        if (($result -join ' ') -match 'No MCP server named') { return $false }
        throw 'Unable to check existing Codex MCP configuration.'
    }
    $config = ($result | Where-Object { $_ -is [string] }) -join [Environment]::NewLine | ConvertFrom-Json
    $argsList = @($config.transport.args)
    if (!$config.enabled) { throw 'hb-revit is disabled in this Codex profile.' }
    if ($argsList.Count -eq 1 -and $argsList[0] -eq $Dll -and $config.transport.command -eq $dotnet) { return $true }
    if ($argsList.Count -eq 1 -and [IO.File]::Exists("$state\bridge-version.txt") -and
        $argsList[0] -eq (Get-HbInstalledBridge)) { return $false }
    throw 'Existing hb-revit belongs to another installation. Configuration preserved.'
}

function Install-HbBridge([string]$Archive) {
    $hash = (Get-FileHash -LiteralPath $Archive).Hash
    $installed = Join-Path $state "Bridge\$($hash.Substring(0,12))"
    if (![IO.Directory]::Exists($installed)) {
        $staging = "$installed.$([guid]::NewGuid()).tmp"
        [IO.Compression.ZipFile]::ExtractToDirectory($Archive,$staging)
        [IO.Directory]::Move($staging,$installed)
    }
    $verified = Join-Path $scratch 'bridge-check'
    foreach ($item in Get-ChildItem -LiteralPath $verified -File -Recurse) {
        $copy = Join-Path $installed $item.FullName.Substring($verified.Length+1)
        if ((Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $item.FullName).Hash) {
            throw 'Installed bridge checksum mismatch.'
        }
    }
    $dll = Join-Path $installed 'HbBridge.dll'
    Test-HbStdio $dll
    $codex = Get-HbCodex
    if (!(Test-HbRegistration $codex $dll)) {
        & $codex mcp add hb-revit -- $dotnet $dll
        if ($LASTEXITCODE -ne 0 -or !(Test-HbRegistration $codex $dll)) { throw 'Codex registration failed.' }
    }
    [IO.File]::WriteAllText("$state\bridge-version.txt",$hash)
    Write-Host "Codex hb-revit is registered: $dll"
}

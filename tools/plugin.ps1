function Get-HbPluginRoot([string]$Name) {
    if ($Name -cnotmatch '^[A-Z][A-Za-z0-9]{2,39}$' -or $Name -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') {
        throw 'Use a plugin name such as RoomSchedule. Start with an uppercase letter and use 3-40 ASCII letters or digits.'
    }
    return Join-Path $repo "plugins\$Name"
}

function New-HbPlugin([string]$Name) {
    $target = Get-HbPluginRoot $Name
    if (Test-Path -LiteralPath $target) { throw "Already exists: $Name" }
    $template = Get-HbPluginRoot 'HbSummary'
    [void][IO.Directory]::CreateDirectory("$target\tests")
    foreach ($f in @('HbSummary.csproj','Command.cs','Summary.cs','packages.lock.json','tests\Tests.csproj','tests\Program.cs','tests\packages.lock.json')) {
        $out = Join-Path $target ($f.Replace('HbSummary',$Name))
        $body = [IO.File]::ReadAllText((Join-Path $template $f)).Replace('HbSummary',$Name)
        [IO.File]::WriteAllText($out,$body)
    }
    $json = [ordered]@{ id = [guid]::NewGuid().ToString(); label = $Name } | ConvertTo-Json
    [IO.File]::WriteAllText("$target\plugin.json",$json)
    Write-Host "Created $target"
}

function Build-HbPlugin([string]$Name) {
    $project = Get-HbPluginRoot $Name
    $csproj = Join-Path $project "$Name.csproj"
    $tests = Join-Path $project 'tests\Tests.csproj'
    if (!(Test-Path -LiteralPath $csproj -PathType Leaf)) { throw "Plugin not found. Use hb.cmd new $Name" }
    $meta = [IO.File]::ReadAllText("$project\plugin.json") | ConvertFrom-Json
    $version = ([xml][IO.File]::ReadAllText($csproj)).Project.PropertyGroup.Version
    if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Use a numeric Version in the plugin csproj.' }
    Invoke-HbDotnet restore $csproj --locked-mode --configfile "$repo\NuGet.Config"
    Invoke-HbDotnet restore $tests --locked-mode --configfile "$repo\NuGet.Config"
    Invoke-HbDotnet build $csproj -c Release --no-restore
    $dll = "$project\bin\Release\net10.0-windows\$Name.dll"
    Invoke-HbDotnet run --project $tests -c Release --no-restore -- $dll
    $stage = Join-Path $scratch "payload-$Name"
    [void][IO.Directory]::CreateDirectory($stage)
    [IO.File]::Copy($dll,"$stage\$Name.dll")
    foreach ($script in 'Install.cmd','Install.ps1') { [IO.File]::Copy("$repo\packaging\$script","$stage\$script") }
    $manifest = [ordered]@{
        name = $Name
        year = 2027
        id = $meta.id
        label = $meta.label
        version = $version
        sha256 = (Get-FileHash -LiteralPath $dll).Hash
    }
    [IO.File]::WriteAllText("$stage\plugin.json",($manifest | ConvertTo-Json))
    $artifact = Publish-HbZip $stage "$Name-R2027-$version" $Name
    $expanded = Join-Path $scratch "expanded-$Name"
    [IO.Compression.ZipFile]::ExtractToDirectory($artifact,$expanded)
    & "$expanded\Install.ps1" -CheckOnly | Out-Host
    & "$expanded\Install.ps1" -Sandbox | Out-Host
    & "$expanded\Install.ps1" -Sandbox | Out-Host
    [xml]$registered = [IO.File]::ReadAllText("$expanded\sandbox\manifests\HBTools.$Name.addin")
    if ($registered.RevitAddIns.AddIn.AddInId -ne $meta.id -or
        $registered.RevitAddIns.AddIn.FullClassName -cne "$Name.Command" -or
        (Get-FileHash -LiteralPath $registered.RevitAddIns.AddIn.Assembly).Hash -ne $manifest.sha256) {
        throw 'Sandbox installation mismatch.'
    }
    return $expanded
}

function Watch-HbPlugin([string]$Name) {
    $project = Get-HbPluginRoot $Name
    $last = ''
    Write-Host "Watching $Name. Press Ctrl+C to stop. No live reload."
    while ($true) {
        $files = Get-ChildItem -LiteralPath $project -File -Recurse | Where-Object { $_.FullName -notmatch '\\(obj|bin)\\' }
        $current = ($files | Sort-Object FullName | ForEach-Object { $_.FullName + ':' + $_.LastWriteTimeUtc.Ticks }) -join '|'
        if ($current -ne $last) {
            $last = $current
            try {
                $scratch = New-HbScratch
                [void](Build-HbPlugin $Name)
            } catch { Write-Warning $_.Exception.Message }
        }
        Start-Sleep -Seconds 2
    }
}

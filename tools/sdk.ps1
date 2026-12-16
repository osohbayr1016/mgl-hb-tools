function Get-HbSdk([switch]$AllowInstall) {
    $private = Join-Path $env:LOCALAPPDATA 'HBTools\dotnet10'
    $bin = Join-Path $private 'dotnet.exe'
    $pathCommand = Get-Command dotnet.exe -ErrorAction SilentlyContinue
    foreach ($candidate in @($bin, $pathCommand.Source, "$env:ProgramFiles\dotnet\dotnet.exe")) {
        if ($candidate -and [IO.File]::Exists($candidate) -and
            ((& $candidate --list-sdks) -match '^10\.0\.[0-9]+ ')) { return $candidate }
    }
    if (!$AllowInstall) { throw 'Run hb.cmd setup to install the .NET 10 SDK.' }
    if ([IO.Directory]::Exists($private)) { throw "A partial SDK already exists at $private. Check it before retrying." }
    Write-Host 'Installing .NET 10 SDK for this Windows account ...'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $metadata = Invoke-RestMethod -Uri 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json' -TimeoutSec 60
    $version = $metadata.'latest-sdk'
    if ($version -notmatch '^10\.0\.\d+$') { throw 'Invalid SDK release metadata.' }
    $release = $metadata.releases | Where-Object { $_.sdk.version -eq $version } | Select-Object -First 1
    $file = $release.sdk.files | Where-Object { $_.rid -eq 'win-x64' -and $_.url -like '*.zip' } | Select-Object -First 1
    $url = "https://builds.dotnet.microsoft.com/dotnet/Sdk/$version/dotnet-sdk-$version-win-x64.zip"
    if ($file.url -ne $url -or $file.hash -notmatch '^[a-f0-9]{128}$') { throw 'Unexpected SDK URL or SHA-512.' }
    $cache = Join-Path $local "dotnet-sdk-$version-win-x64.zip"
    if (!(Test-Path -LiteralPath $cache) -or (Get-FileHash -LiteralPath $cache -Algorithm SHA512).Hash -ne $file.hash) {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $cache -TimeoutSec 1200
    }
    if ((Get-FileHash -LiteralPath $cache -Algorithm SHA512).Hash -ne $file.hash) { throw 'SDK SHA-512 mismatch.' }
    $temp = "$private.$([Guid]::NewGuid().ToString('N'))"
    [IO.Compression.ZipFile]::ExtractToDirectory($cache,$temp)
    $signature = Get-AuthenticodeSignature -LiteralPath "$temp\dotnet.exe"
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
        throw 'Untrusted SDK executable.'
    }
    [IO.Directory]::Move($temp,$private)
    return $bin
}

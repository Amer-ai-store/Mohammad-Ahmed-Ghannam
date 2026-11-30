param(
    [Parameter(Mandatory)] [ValidatePattern('^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$')] [string]$Version,
    [Parameter(Mandatory)] [string]$WindowsBuild,
    [Parameter(Mandatory)] [string]$ReleaseOutput,
    [Parameter(Mandatory)] [string]$ManifestUrl
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$manifest = [uri]$ManifestUrl
if (-not $manifest.IsAbsoluteUri -or $manifest.Scheme -ne 'https' -or $manifest.UserInfo -or $manifest.Query -or $manifest.Fragment -or
    [IO.Path]::GetFileName($manifest.AbsolutePath) -ne 'windows-x64.json') {
    throw 'An HTTPS URL ending in windows-x64.json is required.'
}
if (-not $env:ERP_WINDOWS_PFX_BASE64 -or -not $env:ERP_WINDOWS_PFX_PASSWORD) {
    throw 'The dedicated Windows signing certificate is required.'
}
$source = (Resolve-Path $WindowsBuild).Path
$output = [IO.Path]::GetFullPath($ReleaseOutput)
New-Item -ItemType Directory -Force $output | Out-Null
$scratch = Join-Path ([IO.Path]::GetTempPath()) ("jawafa-windows-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $scratch | Out-Null
$certificate = $null
try {
    $pfx = Join-Path $scratch 'certificate.pfx'
    [IO.File]::WriteAllBytes($pfx, [Convert]::FromBase64String($env:ERP_WINDOWS_PFX_BASE64))
    $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $pfx, $env:ERP_WINDOWS_PFX_PASSWORD, [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    $thumbprint = $certificate.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
    if ($thumbprint -ne $env:ERP_WINDOWS_PUBLISHER_SHA256) { throw 'Unexpected Windows certificate.' }
    if (-not $certificate.HasPrivateKey) { throw 'The Windows certificate private key is unavailable.' }
    $signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" |
        Sort-Object { [version]$_.Directory.Parent.Name } -Descending | Select-Object -First 1
    if (-not $signtool) { throw 'Windows SDK SignTool is unavailable.' }
    $inno = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
    if (-not (Test-Path $inno)) { throw 'Inno Setup 6 is unavailable.' }

    function Sign-Application([string]$Path) {
        & $signtool.FullName sign /fd SHA256 /td SHA256 /tr https://timestamp.digicert.com /f $pfx /p $env:ERP_WINDOWS_PFX_PASSWORD $Path
        & $signtool.FullName verify /pa $Path
    }

    $app = Join-Path $scratch 'app'
    Copy-Item -Recurse $source $app
    Sign-Application (Join-Path $app 'jawafa_erp_ai.exe')
    $updateName = "jawafa-windows-$Version.zip"
    $updatePath = Join-Path $output $updateName
    if (Test-Path $updatePath) { throw 'The output version already exists.' }
    [IO.Compression.ZipFile]::CreateFromDirectory($app, $updatePath, [IO.Compression.CompressionLevel]::Optimal, $false)
    $payload = @{
        version = $Version
        archive = $updateName
        sha256 = (Get-FileHash $updatePath -Algorithm SHA256).Hash.ToLowerInvariant()
        size = (Get-Item $updatePath).Length
    } | ConvertTo-Json -Compress
    $raw = [Text.Encoding]::UTF8.GetBytes($payload)
    $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($certificate)
    if (-not $rsa) { throw 'The Windows release certificate must use RSA.' }
    try {
        $signed = $rsa.SignData($raw, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } finally { $rsa.Dispose() }
    @{
        payload = [Convert]::ToBase64String($raw)
        signature = [Convert]::ToBase64String($signed)
    } | ConvertTo-Json -Compress | Set-Content -Encoding utf8NoBOM (Join-Path $output 'windows-x64.json')

    $config = Join-Path $scratch 'update.json'
    @{
        manifestUrl = $manifest.AbsoluteUri
        publisherCertificate = [Convert]::ToBase64String($certificate.RawData)
        installedVersion = $Version
    } | ConvertTo-Json -Compress | Set-Content -Encoding utf8NoBOM $config
    $launcher = Join-Path $scratch 'launcher'
    dotnet publish (Join-Path $PSScriptRoot 'JawafaLauncher.csproj') -c Release -o $launcher "-p:JawafaUpdateConfig=$config"
    Sign-Application (Join-Path $launcher 'JawafaLauncher.exe')
    & $inno "/DAppVersion=$Version" "/DAppDir=$app" "/DLauncherDir=$launcher" "/DReleaseDir=$output" (Join-Path $PSScriptRoot 'setup.iss')
    Sign-Application (Join-Path $output 'Jawafa-Setup.exe')

    Get-ChildItem $output -File | Get-FileHash -Algorithm SHA256 | ForEach-Object {
        "$($_.Hash.ToLowerInvariant())  $([IO.Path]::GetFileName($_.Path))"
    } | Set-Content -Encoding ascii (Join-Path $output 'SHA256SUMS')
} finally {
    if ($certificate) { $certificate.Dispose() }
    Remove-Item -Recurse -Force $scratch
}

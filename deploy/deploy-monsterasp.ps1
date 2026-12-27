<#
  Publishes the Hafizen backend and uploads it to MonsterASP over FTPS.

  Secrets are typed into this script's prompts. They are written only to a temporary
  appsettings.Production.json that is uploaded and then deleted from this computer.
  Nothing secret is stored in the repository.

  Run from anywhere:
    powershell -ExecutionPolicy Bypass -File .\deploy\deploy-monsterasp.ps1 -FrontendUrl https://your-app.vercel.app
#>
param(
    [string]$FrontendUrl = 'http://localhost:4200',
    [string]$ApiUrl      = 'https://hafizun-api.tryasp.net',
    [string]$FtpHost     = 'site122229.siteasp.net',
    [string]$FtpUser     = 'site122229',
    [string]$DbHost      = 'db40888.databaseasp.net',
    [string]$DbName      = 'db40888',
    [string]$DbUser      = 'db40888',
    [string]$AsrUrl      = 'ws://localhost:8000',
    [string]$OldSettings = 'E:\ITI Matirals\ITI\Projects\GP\Project\Hafizun-BackEnd\src\Hafizun\Hafizun\appsettings.Production.json',
    [switch]$SkipCertCheck
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$out  = Join-Path $env:TEMP 'hafizen-publish'

function Read-Secret([string]$prompt, [switch]$Optional) {
    $s = Read-Host -Prompt $prompt -AsSecureString
    $p = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
    if (-not $p -and -not $Optional) { throw "$prompt is required." }
    return $p
}
function Set-Prop($obj, [string]$name, $value) {
    if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
    else { Add-Member -InputObject $obj -NotePropertyName $name -NotePropertyValue $value }
}

if ($SkipCertCheck) { [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true } }

try {
    Write-Host '1/4 Publishing the backend...'
    if (Test-Path $out) { Remove-Item $out -Recurse -Force }
    dotnet publish "$repo\backend\src\Hafizun\Hafizun\Hafizun.csproj" -c Release -o $out --nologo -v q
    if ($LASTEXITCODE -ne 0) { throw 'dotnet publish failed.' }

    Write-Host '2/4 Building appsettings.Production.json (answers stay on this computer until uploaded)...'
    $ftpPass = Read-Secret "FTP password for $FtpUser (MonsterASP panel > website > FTP > Show)"
    $dbPass  = Read-Secret "Database password for $DbUser (MonsterASP panel > database > Show)"
    $jwtKey  = Read-Secret 'JWT signing key (press Enter to generate a random one)' -Optional
    if (-not $jwtKey) { $jwtKey = [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes(64)) }
    $gId  = Read-Host 'Google client id (Enter to skip, Google sign-in will not work)'
    $gSec = if ($gId) { Read-Secret 'Google client secret' } else { '' }
    $aiKey = Read-Secret 'AI gateway key SBG_API_KEY (Enter to skip, AI feedback will not work)' -Optional

    $cfg = Get-Content "$out\appsettings.example.json" -Raw | ConvertFrom-Json
    $cfg.ConnectionStrings.MonsterConnection = "Server=$DbHost; Database=$DbName; User Id=$DbUser; Password=$dbPass; Encrypt=False; MultipleActiveResultSets=True"
    $cfg.EmailSettings.AppBaseUrl      = $ApiUrl
    $cfg.EmailSettings.FrontendBaseUrl = $FrontendUrl
    $cfg.Jwt.Issuer   = $ApiUrl
    $cfg.Jwt.Audience = $FrontendUrl
    Set-Prop $cfg.Jwt 'Key' $jwtKey
    Set-Prop $cfg 'AllowedOrigins' @($FrontendUrl)
    $cfg.RecitationAsr.BaseUrl = $AsrUrl
    if ($aiKey) { Set-Prop $cfg.AiOptions 'ApiKey' $aiKey }
    Set-Prop $cfg 'GOOGLE_CLIENT_ID'     ($(if ($gId)  { $gId }  else { 'not-configured' }))
    Set-Prop $cfg 'GOOGLE_CLIENT_SECRET' ($(if ($gSec) { $gSec } else { 'not-configured' }))

    if (Test-Path $OldSettings) {
        $raw = (Get-Content $OldSettings -Raw) -replace '(?m)^\s*//.*$', ''
        $old = $raw | ConvertFrom-Json
        if ($old.EmailSettings.Password) {
            $cfg.EmailSettings.Username = $old.EmailSettings.Username
            $cfg.EmailSettings.FromEmail = $old.EmailSettings.FromEmail
            $cfg.EmailSettings.Password = $old.EmailSettings.Password
            Write-Host '   Email settings copied from your old local production file.'
        }
    }
    [IO.File]::WriteAllText("$out\appsettings.Production.json", ($cfg | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
    Remove-Item "$out\appsettings.example.json" -ErrorAction SilentlyContinue

    Write-Host "3/4 Uploading to ftp://$FtpHost/wwwroot (FTPS)..."
    $cred = New-Object Net.NetworkCredential($FtpUser, $ftpPass)
    function Ftp([string]$path, [string]$method, [string]$file) {
        $req = [Net.FtpWebRequest]::Create("ftp://$FtpHost/wwwroot/$path")
        $req.Method = $method; $req.Credentials = $cred; $req.EnableSsl = $true
        $req.UsePassive = $true; $req.UseBinary = $true; $req.KeepAlive = $false
        if ($file) {
            $bytes = [IO.File]::ReadAllBytes($file)
            $req.ContentLength = $bytes.Length
            $s = $req.GetRequestStream(); $s.Write($bytes, 0, $bytes.Length); $s.Close()
        }
        $req.GetResponse().Close()
    }
    $offline = Join-Path $env:TEMP 'app_offline.htm'
    Set-Content $offline '<html><body>Updating...</body></html>'
    try { Ftp 'app_offline.htm' ([Net.WebRequestMethods+Ftp]::UploadFile) $offline } catch { }

    $files = Get-ChildItem $out -Recurse -File
    $made = @{}
    $i = 0
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($out.Length + 1).Replace('\', '/')
        $dir = ''
        foreach ($part in ($rel -split '/' | Select-Object -SkipLast 1)) {
            $dir = if ($dir) { "$dir/$part" } else { $part }
            if (-not $made[$dir]) {
                try { Ftp "$dir/" ([Net.WebRequestMethods+Ftp]::MakeDirectory) $null } catch { }
                $made[$dir] = $true
            }
        }
        Ftp $rel ([Net.WebRequestMethods+Ftp]::UploadFile) $f.FullName
        $i++
        if ($i % 25 -eq 0 -or $i -eq $files.Count) { Write-Host "   $i / $($files.Count) files" }
    }
    try { Ftp 'app_offline.htm' ([Net.WebRequestMethods+Ftp]::DeleteFile) $null } catch { }

    Write-Host '4/4 Checking the site (the first start applies database migrations and can take a minute)...'
    Start-Sleep -Seconds 20
    try { $r = Invoke-WebRequest $ApiUrl -UseBasicParsing -TimeoutSec 120; Write-Host "   $ApiUrl answered $($r.StatusCode)" }
    catch { Write-Host "   $ApiUrl answered: $($_.Exception.Message)  (a 404 is normal, it means the API is running)" }
    Write-Host 'Done.'
}
finally {
    if (Test-Path $out) { Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item (Join-Path $env:TEMP 'app_offline.htm') -ErrorAction SilentlyContinue
}

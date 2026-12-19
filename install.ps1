$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$manifestUrl = 'https://github.com/Razex4777/computer-use-fleet-releases/releases/latest/download/latest.json'
$dst = Join-Path $env:LOCALAPPDATA 'Programs\computer-use-mcp'
$tmpRoot = Join-Path $env:TEMP ('fleet-setup-' + [guid]::NewGuid().ToString('N'))

function Find-FleetKitJson {
    $dirs = New-Object System.Collections.Generic.List[string]
    try {
        $regVal = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue).'{374DE290-123F-4565-9164-39C4925E467B}'
        if ($regVal) { $dirs.Add([Environment]::ExpandEnvironmentVariables($regVal)) }
    } catch {}
    foreach ($candidate in @(
        (Join-Path $env:USERPROFILE 'Downloads'),
        [Environment]::GetFolderPath('Desktop'),
        (Get-Location).Path
    )) {
        if ($candidate -and -not $dirs.Contains($candidate)) { $dirs.Add($candidate) }
    }

    $matches = @()
    foreach ($d in $dirs) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        $files = Get-ChildItem -LiteralPath $d -Filter 'fleet-kit*.json' -File -ErrorAction SilentlyContinue
        foreach ($f in $files) {
            try {
                $txt = Get-Content -LiteralPath $f.FullName -Raw -ErrorAction Stop
                if ($txt -match '"fleetId"' -and $txt -match '"devicePfxBase64"') {
                    $matches += $f
                }
            } catch {}
        }
    }
    if ($matches.Count -eq 0) { return $null }
    return ($matches | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}

try {
    Write-Host ''
    Write-Host '=== Computer Use Fleet - Automatic Installer ===' -ForegroundColor Cyan

    $kitJson = Find-FleetKitJson
    if ($kitJson) {
        Write-Host "Found Fleet kit: $kitJson" -ForegroundColor Green
    } else {
        Write-Host 'Note: No fleet-kit.json found in Downloads yet (will still install the app).' -ForegroundColor Yellow
    }

    Write-Host '[1/5] Checking latest signed Fleet release...'
    $rawJson = $null
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        $rawJson = (& curl.exe -fsSL $manifestUrl) -join "`n"
    }
    if ([string]::IsNullOrWhiteSpace($rawJson)) {
        $resp = (Invoke-WebRequest -Uri $manifestUrl -UseBasicParsing -TimeoutSec 30).Content
        $rawJson = if ($resp -is [byte[]]) { [Text.Encoding]::UTF8.GetString($resp) } else { [string]$resp }
    }
    $manifest = $rawJson.TrimStart([char]0xFEFF) | ConvertFrom-Json
    $ver = [string]$manifest.version
    $bundleUrl = [string]$manifest.bundleUrl
    $expectedSha = ([string]$manifest.bundleSha256).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($bundleUrl) -or [string]::IsNullOrWhiteSpace($expectedSha)) {
        throw 'Release manifest is missing bundleUrl or bundleSha256.'
    }

    New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null
    $zipPath = Join-Path $tmpRoot "fleet-bundle-v$ver.zip"
    $extractDir = Join-Path $tmpRoot 'extracted'
    $mb = [math]::Round(([double]$manifest.bundleBytes) / 1MB, 1)

    Write-Host "[2/5] Downloading Computer Use Fleet v$ver ($mb MB)..." -ForegroundColor Cyan
    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        & curl.exe -fL --progress-bar -o $zipPath $bundleUrl
        if ($LASTEXITCODE -ne 0) { throw "Download failed (curl exit $LASTEXITCODE)." }
    } else {
        Invoke-WebRequest -Uri $bundleUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 600
    }

    Write-Host '[3/5] Verifying SHA-256 integrity...'
    $actualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToLowerInvariant()
    if ($actualSha -ne $expectedSha) {
        throw "SHA-256 mismatch! Expected $expectedSha but got $actualSha."
    }

    Write-Host '[4/5] Installing Fleet binaries & Chrome extension...'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)

    $running = Get-CimInstance Win32_Process -Filter "Name = 'computer-use-fleet.exe' OR Name = 'computer-use-mcp.exe'" -ErrorAction SilentlyContinue
    foreach ($p in $running) {
        if ($p.Name -eq 'computer-use-fleet.exe' -or ($p.CommandLine -and $p.CommandLine -match '--host\b')) {
            Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
        }
    }
    Start-Sleep -Milliseconds 500

    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    foreach ($f in @('computer-use-mcp.exe', 'computer-use-fleet.exe', 'WebView2Loader.dll')) {
        $src = Join-Path $extractDir $f
        if (Test-Path -LiteralPath $src) {
            $target = Join-Path $dst $f
            if (Test-Path -LiteralPath $target) {
                try { Rename-Item -LiteralPath $target -NewName ("$f.old-{0:yyyyMMddHHmmss}" -f (Get-Date)) -ErrorAction SilentlyContinue } catch {}
            }
            Copy-Item -LiteralPath $src -Destination $target -Force
            Unblock-File -LiteralPath $target -ErrorAction SilentlyContinue
        }
    }
    $extSrc = Join-Path $extractDir 'extension'
    if (Test-Path -LiteralPath $extSrc) {
        $extDst = Join-Path $dst 'extension'
        if (Test-Path -LiteralPath $extDst) { Remove-Item -LiteralPath $extDst -Recurse -Force -ErrorAction SilentlyContinue }
        Copy-Item -Path $extSrc -Destination $extDst -Recurse -Force
    }

    $mcpExe = Join-Path $dst 'computer-use-mcp.exe'
    $appExe = Join-Path $dst 'computer-use-fleet.exe'

    Write-Host '[5/5] Importing Fleet certificate & launching Control Center...'
    if ($kitJson -and (Test-Path -LiteralPath $kitJson)) {
        & $mcpExe --fleet-import $kitJson
        if ($LASTEXITCODE -ne 0) { throw "Fleet import failed ($LASTEXITCODE)" }
    } else {
        Write-Host 'Warning: fleet-kit.json was not found in Downloads. Download fleet-kit.json and run again to link this PC.' -ForegroundColor Yellow
    }

    & $mcpExe --register-browser | Out-Null

    $action = New-ScheduledTaskAction -Execute $appExe -Argument '--minimized'
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
    $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds 0) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    try {
        Register-ScheduledTask -TaskName 'ComputerUseFleet' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    } catch {
        $startup = [Environment]::GetFolderPath('Startup')
        $vbs = Join-Path $startup 'ComputerUseFleet.vbs'
        Set-Content -Path $vbs -Value "CreateObject(`"WScript.Shell`").Run `"`"`"$appExe`"`" --minimized`", 0, False" -Encoding ASCII
    }

    try {
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($isAdmin) {
            New-NetFirewallRule -DisplayName 'Computer Use Fleet (LAN TCP)' -Direction Inbound -Protocol TCP -LocalPort 47900 -Profile Private -Action Allow -ErrorAction SilentlyContinue | Out-Null
            New-NetFirewallRule -DisplayName 'Computer Use Fleet (LAN Discovery UDP)' -Direction Inbound -Protocol UDP -LocalPort 47901 -Profile Private -Action Allow -ErrorAction SilentlyContinue | Out-Null
        }
    } catch {}

    Start-Process -FilePath $appExe
    Write-Host ''
    Write-Host "Computer Use Fleet v$ver is installed, auto-update ON, and CONNECTED!" -ForegroundColor Green
    Write-Host 'Optional (Chrome browser tools on this PC): chrome://extensions -> Developer mode -> Load unpacked -> %LOCALAPPDATA%\Programs\computer-use-mcp\extension' -ForegroundColor DarkGray
    Start-Sleep -Seconds 5
}
catch {
    Write-Host ''
    Write-Host "Setup failed: $($_.Exception.Message)" -ForegroundColor Red
    Read-Host 'Press Enter to close'
    exit 1
}
finally {
    Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}

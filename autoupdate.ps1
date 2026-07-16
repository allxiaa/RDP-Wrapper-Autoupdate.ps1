#Requires -Version 4.0
<#
.SYNOPSIS
    Automatic RDP Wrapper installer and updater (PowerShell).
    Supports Windows 8.1 and above. Highly compatible with PS 4.0 up to 7.x.

.PARAMETER TaskAdd
    Register this script as a Task Scheduler job (runs at system startup as SYSTEM).

.PARAMETER TaskRemove
    Remove the Task Scheduler startup job.

.PARAMETER Uninstall
    Completely uninstall RDP Wrapper, remove startup tasks and clean registry keys.

.PARAMETER TaskRun
    Internal switch used by Task Scheduler to trigger a startup delay.

.EXAMPLE
    .\autoupdate.ps1
    .\autoupdate.ps1 -TaskAdd
    .\autoupdate.ps1 -TaskRemove
    .\autoupdate.ps1 -Uninstall
	
LastVer
	By Allxiaa
#>


[CmdletBinding()]
param(
    [switch]$TaskAdd,
    [switch]$TaskRemove,
    [switch]$Uninstall,
    [switch]$TaskRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Paths (relative to script folder — RDPWInst.exe must be here)
# ---------------------------------------------------------------------------
$ScriptDir     = Split-Path -Parent $MyInvocation.MyCommand.Definition
$RDPWInst      = Join-Path $ScriptDir 'RDPWInst.exe'
$RdpwrapNewIni = Join-Path $ScriptDir 'rdpwrap_new.ini'
$TaskName      = 'RDP Wrapper Autoupdate'

# Remote rdpwrap.ini sources — tried in order
$IniSources = @(
    'http://srv:88/test/RDPWrapper/rdpwrap.ini',
    'https://raw.githubusercontent.com/sebaxakerhtc/rdpwrap.ini/master/rdpwrap.ini'

)

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Write-Header {
    Write-Host ('=' * 60)
    Write-Host ' Automatic RDP Wrapper installer and updater (PS)'
    Write-Host ('=' * 60)
    Write-Host ''
}

function Test-Admin {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object System.Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-TermsrvVersionClean {
    $path = "$env:windir\System32\termsrv.dll"
    if (-not (Test-Path $path)) { return $null }
    $fi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path)
    return '{0}.{1}.{2}.{3}' -f $fi.FileMajorPart, $fi.FileMinorPart, $fi.FileBuildPart, $fi.FilePrivatePart
}

function Get-WrapperIniPath {
    try {
        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
        $svcDll  = (Get-ItemProperty -Path $regPath -ErrorAction Stop).ServiceDll
        $svcDll  = [System.Environment]::ExpandEnvironmentVariables($svcDll)
        if ($env:ProgramW6432) {
            $svcDll = $svcDll -replace '%ProgramW6432%', $env:ProgramW6432
        }
        $dir = Split-Path -Parent $svcDll
        return Join-Path $dir 'rdpwrap.ini'
    } catch {
        return $null
    }
}

function Test-RdpwrapInstalled {
    try {
        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
        $svcDll  = (Get-ItemProperty -Path $regPath -ErrorAction Stop).ServiceDll
        return ($svcDll -imatch 'rdpwrap')
    } catch { return $false }
}

function Get-SavedTermsrvVersion {
    try {
        $val = Get-ItemProperty -Path 'HKLM:\SOFTWARE\RDP-Wrapper\Autoupdate' -Name 'termsrv.dll' -ErrorAction Stop
        return $val.'termsrv.dll'
    } catch { return $null }
}

function Set-SavedTermsrvVersion ([string]$Version) {
    $regPath = 'HKLM:\SOFTWARE\RDP-Wrapper\Autoupdate'
    if (-not (Test-Path $regPath)) {
        New-Item -Path $regPath -Force | Out-Null
    }
    Set-ItemProperty -Path $regPath -Name 'termsrv.dll' -Value $Version -Type String
}

function Test-VersionInIni {
    param(
        [string]$IniPath,
        [string]$Version
    )
    if (-not (Test-Path -LiteralPath $IniPath)) { return $false }

    $content = Get-Content -LiteralPath $IniPath -Encoding UTF8 -ErrorAction SilentlyContinue
    if (-not $content) { return $false }

    $found = @($content | Where-Object {
        $_ -match ('^' + [regex]::Escape('[' + $Version + ']'))
    })
    return ($found.Count -gt 0)
}

function Test-InternetAvailable {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar  = $tcp.BeginConnect('8.8.8.8', 53, $null, $null)
        $ok  = $ar.AsyncWaitHandle.WaitOne(2000)
        try { $tcp.Close() } catch {}
        return [bool]$ok
    } catch { return $false }
}

function Invoke-DownloadIni {
    param(
        [string]$Url,
        [string]$Destination
    )
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
        $wc = New-Object System.Net.WebClient
        $wc.DownloadFile($Url, $Destination)
        return $true
    } catch {
        Write-Host "    [!] Failed from ${Url}: $_" -ForegroundColor Yellow
        return $false
    }
}

function Copy-IniContent {
    param(
        [string]$Source,
        [string]$Destination
    )
    $content = [System.IO.File]::ReadAllText($Source, [System.Text.Encoding]::UTF8)
    $fs = New-Object System.IO.FileStream($Destination, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::ReadWrite)
    $sw = New-Object System.IO.StreamWriter($fs, [System.Text.Encoding]::UTF8)
    $sw.Write($content)
    $sw.Dispose()
    $fs.Dispose()
}

function Set-NLA {
    Write-Host '[*] Setting Network Level Authentication in the registry...'
    $rdpPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
    Set-ItemProperty -Path $rdpPath -Name 'SecurityLayer'      -Value 2 -Type DWord
    Set-ItemProperty -Path $rdpPath -Name 'MinEncryptionLevel' -Value 2 -Type DWord
    Write-Host '[+] NLA registry values set.'
}

function Invoke-RDPWInst {
    param([string[]]$Arguments)
    & $RDPWInst @Arguments 2>&1 | ForEach-Object { Write-Host $_ }
}

function Invoke-Install {
    Write-Host ''
    Write-Host '[*] Uninstalling existing RDP Wrapper...'
    Invoke-RDPWInst @('-u')
    Write-Host '[*] Installing RDP Wrapper (online mode)...'
    Invoke-RDPWInst @('-i', '-o')
    Set-NLA
}

function Invoke-Restart {
    param([string]$NewIniPath)

    $wrapperIni = Get-WrapperIniPath
    if ($wrapperIni -and (Test-Path -LiteralPath $NewIniPath)) {
        Write-Host '[*] Stopping TermService to unlock rdpwrap.ini...'
        Stop-Service -Name 'TermService' -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2

        Write-Host "[*] Streaming $NewIniPath -> $wrapperIni ..."
        Copy-IniContent -Source $NewIniPath -Destination $wrapperIni
        Write-Host '[+] rdpwrap.ini updated successfully.'
    }
    Write-Host ''
    Write-Host '[*] Restarting RDP Wrapper...'
    Invoke-RDPWInst @('-r')
    Set-NLA
}

# ---------------------------------------------------------------------------
# Task Scheduler via native schtasks.exe
# ---------------------------------------------------------------------------
function Register-StartupTask {
    Write-Host "[+] Registering startup task '$TaskName' via schtasks.exe..."
    $psExe      = (Get-Process -Id $PID).MainModule.FileName
    $scriptPath = $MyInvocation.PSCommandPath

    $taskRun = "\`"$psExe\`" -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File \`"$scriptPath\`" -TaskRun"

    schtasks.exe /create /tn $TaskName /tr $taskRun /sc ONSTART /ru "SYSTEM" /rl HIGHEST /f > $null
    
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[+] Task '$TaskName' registered successfully."
    } else {
        Write-Error "[-] Failed to register task via schtasks.exe. Exit code: $LASTEXITCODE"
    }
}




function Unregister-StartupTask {
    Write-Host "[-] Removing startup task '$TaskName' via schtasks.exe..."
    cmd.exe /c "schtasks.exe /delete /tn `"$TaskName`" /f 2>nul"
    Write-Host "[-] Task '$TaskName' removed (or did not exist)."
}

# ===========================================================================
# MAIN
# ===========================================================================
Write-Header

# Спрацьовує, якщо скрипт запущено Планувальником завдань при старті ОС
if ($TaskRun) {
    Write-Host '[*] Launched by Task Scheduler. Waiting 30 seconds for system network and services to initialize...'
    Start-Sleep -Seconds 30
}

# Обробка параметрів виклику
if ($TaskAdd) {
    if (-not (Test-Admin)) {
        Write-Host '[-] Administrator rights required.' -ForegroundColor Red; exit 1
    }
    Register-StartupTask; exit 0
}
if ($TaskRemove) {
    if (-not (Test-Admin)) {
        Write-Host '[-] Administrator rights required.' -ForegroundColor Red; exit 1
    }
    Unregister-StartupTask; exit 0
}
if ($Uninstall) {
    if (-not (Test-Admin)) {
        Write-Host '[-] Administrator rights required.' -ForegroundColor Red; exit 1
    }
    Write-Host '[*] Starting complete uninstallation process...' -ForegroundColor Cyan
    
    Unregister-StartupTask
    
    if (Test-Path $RDPWInst) {
        Write-Host '[*] Uninstalling RDP Wrapper binaries...'
        Invoke-RDPWInst @('-u')
    } else {
        Write-Host '[!] RDPWInst.exe not found in script directory. Skipping binaries uninstallation.' -ForegroundColor Yellow
    }
    
    $regPath = 'HKLM:\SOFTWARE\RDP-Wrapper'
    if (Test-Path $regPath) {
        Write-Host '[-] Removing script registry keys...'
        Remove-Item -Path $regPath -Recurse -Force -ErrorAction SilentlyContinue
    }
    
    Write-Host '[+] Uninstallation finished successfully.' -ForegroundColor Green
    exit 0
}

# Перевірка прав адміністратора для основного циклу
if (-not (Test-Admin)) {
    Write-Host '[-] This script must be run as Administrator.' -ForegroundColor Red
    Write-Host '    Right-click and select "Run with PowerShell as Administrator".'
    exit 1
}

if (-not (Test-Path $RDPWInst)) {
    Write-Host '[-] RDPWInst.exe not found!' -ForegroundColor Red
    Write-Host '    Place RDPWInst.exe in the same folder as this script.'
    exit 1
}

$needInstall = $false

# Check 1 — TermService running?
$svc = Get-Service -Name 'TermService' -ErrorAction SilentlyContinue
if ($svc -and $svc.Status -eq 'Running') {
    Write-Host '[+] TermService is running.'
} else {
    Write-Host '[-] TermService NOT running!' -ForegroundColor Yellow
    $needInstall = $true
}

# Check 2 — RDP-Tcp listener session?
try {
    $null = & "$env:SystemRoot\System32\query.exe" session 'rdp-tcp' 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host '[+] Listener session rdp-tcp found.'
    } else {
        Write-Host '[-] Listener session rdp-tcp NOT found.' -ForegroundColor Yellow
    }
} catch {
    Write-Host '[-] Could not query rdp-tcp session.' -ForegroundColor Yellow
}

# Check 3 — rdpwrap.dll in registry?
if (Test-RdpwrapInstalled) {
    Write-Host '[+] Registry entry for rdpwrap.dll found.'
} else {
    Write-Host '[-] Registry entry for rdpwrap.dll NOT found!' -ForegroundColor Yellow
    $needInstall = $true
}

# Check 4 — rdpwrap.ini exists in wrapper install folder?
$wrapperIni = Get-WrapperIniPath
if ($wrapperIni -and (Test-Path -LiteralPath $wrapperIni)) {
    Write-Host "[+] Found: $wrapperIni"
} else {
    Write-Host "[-] rdpwrap.ini NOT found (expected at: $wrapperIni)" -ForegroundColor Yellow
    $needInstall = $true
}

# Check 5 — termsrv.dll version
$termsrvVer = Get-TermsrvVersionClean
if (-not $termsrvVer) {
    Write-Host '[x] Cannot determine termsrv.dll version!' -ForegroundColor Red
    exit 1
}
Write-Host "[+] Installed termsrv.dll version: $termsrvVer"

# Check 6 — compare with last saved version
Write-Host '[*] Reading last saved termsrv.dll version from registry...'
$savedVer = Get-SavedTermsrvVersion

if ($savedVer -eq $termsrvVer) {
    Write-Host "[+] termsrv.dll version unchanged ($termsrvVer)."
} else {
    Write-Host "[-] termsrv.dll changed: saved=[$savedVer] -> current=[$termsrvVer]" -ForegroundColor Yellow
    Write-Host '[*] Updating saved version in registry...'
    Set-SavedTermsrvVersion -Version $termsrvVer
    $needInstall = $true
}

if ($needInstall) {
    Invoke-Install
    $wrapperIni = Get-WrapperIniPath
}

# Check 7 — version entry present in ini?
Write-Host ''
Write-Host "[*] Checking rdpwrap.ini for version entry [$termsrvVer]..."

if (-not $wrapperIni) {
    Write-Host '[x] Cannot determine rdpwrap.ini path from registry!' -ForegroundColor Red
    exit 1
}

if (Test-VersionInIni -IniPath $wrapperIni -Version $termsrvVer) {
    Write-Host "[+] Version [$termsrvVer] found - RDP Wrapper is up-to-date." -ForegroundColor Green
} else {
    Write-Host "[-] Version [$termsrvVer] NOT found in ini - update needed." -ForegroundColor Yellow

    $gotNewIni = $false

    # 1. Local file check
    if (Test-Path -LiteralPath $RdpwrapNewIni) {
        Write-Host "[*] Local file found: $RdpwrapNewIni. Checking content..."
        if (Test-VersionInIni -IniPath $RdpwrapNewIni -Version $termsrvVer) {
            Write-Host "[+] Version [$termsrvVer] successfully found in local file!"
            $gotNewIni = $true
        } else {
            Write-Host "[-] Local file does NOT contain version [$termsrvVer]. Will try to download update..."
        }
    } else {
        Write-Host "[-] Local file $RdpwrapNewIni not found."
    }

    # 2. Download from remote sources
    if (-not $gotNewIni) {
        if (Test-InternetAvailable) {
            Write-Host '[*] Internet available — trying remote sources...'
            foreach ($url in $IniSources) {
                Write-Host "    -> $url"
                if (Invoke-DownloadIni -Url $url -Destination $RdpwrapNewIni) {
                    if (Test-VersionInIni -IniPath $RdpwrapNewIni -Version $termsrvVer) {
                        Write-Host "[+] Downloaded valid update to: $RdpwrapNewIni"
                        $gotNewIni = $true
                        break
                    } else {
                        Write-Host "    [!] Downloaded file from $url doesn't support version [$termsrvVer]." -ForegroundColor Yellow
                    }
                }
            }
            if (-not $gotNewIni) {
                Write-Host '[-] All remote sources failed or did not contain the needed version.' -ForegroundColor Yellow
            }
        } else {
            Write-Host '[!] No internet connection detected to download update.' -ForegroundColor Yellow
        }
    }

    # 3. Final apply
    if ($gotNewIni) {
        Invoke-Restart -NewIniPath $RdpwrapNewIni
        Write-Host '[+] RDP Wrapper updated and restarted.' -ForegroundColor Green
    } else {
        Write-Host "[x] Version [$termsrvVer] NOT found locally and couldnt be downloaded " -ForegroundColor Red
        Write-Host '    This termsrv.dll version may not be supported yet.'
        exit 1
    }
}

Write-Host ''
Write-Host '[+] All checks passed.' -ForegroundColor Green
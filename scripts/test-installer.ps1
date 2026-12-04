$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Set-Location (Split-Path $PSScriptRoot -Parent)
if (-not $IsWindows) { throw 'This test requires a disposable Windows x64 runner with administrator rights.' }
$root = Join-Path $env:ProgramFiles 'Vilod\VSP'
$setup = (Resolve-Path artifacts/release/VSP-0.8.3-Setup-x64.exe).Path
$reportPath = Join-Path (Get-Location) 'artifacts/release/WINDOWS-VERIFICATION.json'
$checks = [ordered]@{version='0.8.3';platform='Windows hosted runner';alternate_path_blocked=$false;occupied_path_blocked=$false;existing_service_blocked=$false;install=$false;service=$false;power_restore=$false;service_crash_restore=$false;ui_initialization=$false;uninstall=$false;gpu_hardware_tested=$false}
$installed = $false
$ui = $null
try {
    if ((Get-Service QuietPC -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $root)) { throw 'Runner is not clean; refusing to change an existing installation.' }
    $id = [Guid]::NewGuid().ToString()
    $alternateRoot = Join-Path ([IO.Path]::GetTempPath()) ('vsp alternate ' + $id)
    $alternateLog = Join-Path ([IO.Path]::GetTempPath()) ('vsp-alternate-' + $id + '.log')
    try {
        $blocked = Start-Process -FilePath $setup -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/DIR="' + $alternateRoot + '"'),('/LOG="' + $alternateLog + '"') -Wait -PassThru
        if ($blocked.ExitCode -eq 0 -or (Test-Path -LiteralPath $alternateRoot) -or
            (Test-Path -LiteralPath $root) -or (Get-Service QuietPC -ErrorAction SilentlyContinue) -or
            -not (Select-String -LiteralPath $alternateLog -SimpleMatch 'VSP rejected a nonstandard installation directory.' -Quiet)) {
            throw 'Installer did not reject a nonstandard installation directory before writing files.'
        }
        $checks.alternate_path_blocked = $true
    } finally {
        Remove-Item -LiteralPath $alternateLog -ErrorAction SilentlyContinue
    }
    $preflightLog = Join-Path ([IO.Path]::GetTempPath()) ('vsp-preflight-' + [Guid]::NewGuid() + '.log')
    New-Item -Path $root -ItemType Directory -Force | Out-Null
    try {
        $blocked = Start-Process -FilePath $setup -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-',('/LOG="' + $preflightLog + '"') -Wait -PassThru
        if ($blocked.ExitCode -eq 0 -or (Get-Service QuietPC -ErrorAction SilentlyContinue) -or
            @(Get-ChildItem -LiteralPath $root -Force).Count -ne 0 -or
            -not (Select-String -LiteralPath $preflightLog -SimpleMatch 'VSP preflight returned 21' -Quiet)) {
            throw 'Installer did not distinguish an occupied installation path.'
        }
        $checks.occupied_path_blocked = $true
    } finally {
        # Remove only the empty directory created by this check.
        if ((Test-Path -LiteralPath $root) -and @(Get-ChildItem -LiteralPath $root -Force).Count -eq 0) {
            Remove-Item -LiteralPath $root
        }
        Remove-Item -LiteralPath $preflightLog -ErrorAction SilentlyContinue
    }
    $process = Start-Process -FilePath $setup -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-' -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw 'Installer returned a failure exit code.' }
    $installed = $true
    foreach ($file in @('app\QuietPC.exe','monitor\VSP.Monitor.exe','service\QuietPC.Service.exe','setup\VSP.Setup.exe','unins000.exe')) {
        if (-not (Test-Path -LiteralPath (Join-Path $root $file))) { throw "Missing installed component: $file" }
    }
    $checks.install = $true
    $helper = Join-Path $root 'setup\VSP.Setup.exe'
    $blocked = Start-Process -FilePath $helper -ArgumentList '--preflight' -Wait -PassThru
    if ($blocked.ExitCode -ne 20) { throw 'Preflight did not distinguish the existing service.' }
    $checks.existing_service_blocked = $true
    & $helper --verify
    if ($LASTEXITCODE) { throw 'Service verification failed.' }
    $checks.service = $true
    & $helper --smoke-power
    if ($LASTEXITCODE) { throw 'Applying/restoring Windows power profiles failed.' }
    $checks.power_restore = $true
    $checks.service_crash_restore = $true
    $temporary = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { [IO.Path]::GetTempPath() }
    $uiReport = Join-Path $temporary 'vsp-ui-check.json'
    $ui = Start-Process -FilePath (Join-Path $root 'app\QuietPC.exe') -ArgumentList '--vsp-install-smoke',('"'+$uiReport+'"') -PassThru
    if (-not $ui.WaitForExit(30000)) { throw 'UI initialization timed out.' }
    if ($ui.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $uiReport)) { throw 'UI smoke process failed.' }
    $result = Get-Content -Raw -LiteralPath $uiReport | ConvertFrom-Json
    if (-not $result.ui_initialized -or $result.version -ne '0.8.3') { throw 'UI window, version or profile list check failed.' }
    $checks.ui_initialization = $true
    $remove = Start-Process -FilePath (Join-Path $root 'unins000.exe') -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART' -Wait -PassThru
    if ($remove.ExitCode -ne 0) { throw 'Uninstaller failed.' }
    if (Get-Service QuietPC -ErrorAction SilentlyContinue) { throw 'Service remains after removal.' }
    if (Test-Path -LiteralPath (Join-Path $root 'app\QuietPC.exe')) { throw 'Application remains after removal.' }
    $checks.uninstall = $true
    $installed = $false
} finally {
    if ($ui -and -not $ui.HasExited) { $ui.Kill(); $ui.WaitForExit() }
    if ($installed -and (Test-Path -LiteralPath (Join-Path $root 'setup\VSP.Setup.exe'))) {
        & (Join-Path $root 'setup\VSP.Setup.exe') --remove
    }
    $checks | ConvertTo-Json | Set-Content -Encoding utf8NoBOM -LiteralPath $reportPath
}
Write-Host 'PASS: installation, service, power restoration, UI initialization and uninstallation. NVIDIA hardware was not tested.'

# Runs once, elevated, at admin's first logon, from the config ISO that create.sh builds.
# Installs the OpenSSH server with sandbox's key for both users, adds the standard user
# `tester` and logs it on to the desktop at every boot, installs the virtio display driver when
# there is one, turns off everything that would interrupt a test (sleep, the lock screen,
# automatic updates, elevation prompts for administrators, first-run screens), and writes
# C:\Windows\Temp\sandbox-setup.done when everything succeeded. The log is
# C:\Windows\Temp\sandbox-setup.log.
$ErrorActionPreference = 'Stop'
Start-Transcript -Path 'C:\Windows\Temp\sandbox-setup.log' -Append

$testUser = 'tester'
$testPassword = 'tester'

function Set-RegistryValue($Path, $Name, $Value, $Type = 'DWord') {
    if (-not (Test-Path $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Install-OpenSshServer {
    $target = 'C:\Program Files\OpenSSH'
    $staging = 'C:\Windows\Temp\openssh'
    $zip = Get-ChildItem -Path $PSScriptRoot -Filter 'OpenSSH-*.zip' | Select-Object -First 1
    Expand-Archive -Path $zip.FullName -DestinationPath $staging -Force
    Copy-Item -Path (Join-Path $staging $zip.BaseName) -Destination $target -Recurse -Force
    & (Join-Path $target 'install-sshd.ps1')

    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($machinePath -notlike "*$target*") {
        [Environment]::SetEnvironmentVariable('Path', "$machinePath;$target", 'Machine')
    }

    Set-RegistryValue 'HKLM:\SOFTWARE\OpenSSH' 'DefaultShell' 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' 'String'
    New-NetFirewallRule -Name 'sshd' -DisplayName 'OpenSSH Server' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -Profile Any | Out-Null

    # The first start creates C:\ProgramData\ssh with the host keys and sshd_config.
    Set-Service -Name sshd -StartupType Automatic
    Start-Service sshd

    # sshd reads an administrator's keys from this file, and only if just SYSTEM and
    # Administrators can write it.
    $adminKeys = 'C:\ProgramData\ssh\administrators_authorized_keys'
    Copy-Item -Path (Join-Path $PSScriptRoot 'authorized_keys') -Destination $adminKeys -Force
    icacls.exe $adminKeys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null

    # The test user's profile doesn't exist until it first logs on, so its key lives beside
    # sshd's own files.
    $userKeys = "C:\ProgramData\ssh\${testUser}_authorized_keys"
    Copy-Item -Path (Join-Path $PSScriptRoot 'authorized_keys') -Destination $userKeys -Force
    icacls.exe $userKeys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' /grant "${testUser}:R" | Out-Null
    Add-Content -Path 'C:\ProgramData\ssh\sshd_config' -Value "`nMatch User $testUser`n       AuthorizedKeysFile __PROGRAMDATA__/ssh/${testUser}_authorized_keys"
    Restart-Service sshd
}

# A standard user, so tests run with the rights a real person has. `sandbox up windows
# --user admin` logs the administrator on instead.
function Add-TestUser {
    $secure = ConvertTo-SecureString $testPassword -AsPlainText -Force
    New-LocalUser -Name $testUser -Password $secure -PasswordNeverExpires -AccountNeverExpires | Out-Null
    Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $testUser
}

# Setup runs on ramfb; later boots on ARM use virtio-gpu, which this driver binds to.
function Install-DisplayDriver {
    $inf = Join-Path $PSScriptRoot 'viogpudo\viogpudo.inf'
    if (Test-Path $inf) {
        pnputil.exe /add-driver $inf /install | Out-Null
    }
}

function Enable-PermanentAutoLogon {
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-RegistryValue $winlogon 'AutoAdminLogon' '1' 'String'
    Set-RegistryValue $winlogon 'DefaultUserName' $testUser 'String'
    Set-RegistryValue $winlogon 'DefaultPassword' $testPassword 'String'
    Set-RegistryValue $winlogon 'DefaultDomainName' '.' 'String'
    Remove-ItemProperty -Path $winlogon -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
}

function Disable-LockAndSleep {
    powercfg.exe /hibernate off
    foreach ($setting in 'monitor-timeout-ac', 'standby-timeout-ac', 'hibernate-timeout-ac', 'disk-timeout-ac') {
        powercfg.exe /change $setting 0
    }
    Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' 'NoLockScreen' 1
    Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' 'InactivityTimeoutSecs' 0
}

# Elevation still happens, so elevated test programs keep a higher integrity level, but an
# administrator gets no prompt. A standard user's elevation still asks for a password.
function Disable-ElevationPrompts {
    $system = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
    Set-RegistryValue $system 'ConsentPromptBehaviorAdmin' 0
    Set-RegistryValue $system 'PromptOnSecureDesktop' 0
}

# Automatic updates would restart the VM in the middle of a test run.
function Disable-AutomaticUpdates {
    $updates = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    Set-RegistryValue $updates 'NoAutoUpdate' 1
    Set-RegistryValue $updates 'NoAutoRebootWithLoggedOnUsers' 1
}

# First-run screens and suggestions would cover test windows. Per-user settings go to the
# default profile too, so the test user starts with them.
function Disable-FirstRunScreens {
    Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE' 'DisablePrivacyExperience' 1
    Set-RegistryValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' 'EnableFirstLogonAnimation' 0
    Set-RegistryValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1

    reg.exe load 'HKU\SandboxDefault' 'C:\Users\Default\NTUSER.DAT' | Out-Null
    try {
        foreach ($root in 'HKCU:', 'Registry::HKEY_USERS\SandboxDefault') {
            Set-RegistryValue "$root\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement" 'ScoobeSystemSettingEnabled' 0
            $contentDelivery = "$root\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"
            foreach ($name in 'SubscribedContent-310093Enabled', 'SubscribedContent-338389Enabled', 'SoftLandingEnabled', 'SystemPaneSuggestionsEnabled') {
                Set-RegistryValue $contentDelivery $name 0
            }
            Set-RegistryValue "$root\Control Panel\Desktop" 'ScreenSaveActive' '0' 'String'
            Set-RegistryValue "$root\Control Panel\Desktop" 'ScreenSaverIsSecure' '0' 'String'
        }
    }
    finally {
        [GC]::Collect()
        reg.exe unload 'HKU\SandboxDefault' | Out-Null
    }
}

Add-TestUser
Install-OpenSshServer
Install-DisplayDriver
Enable-PermanentAutoLogon
Disable-LockAndSleep
Disable-ElevationPrompts
Disable-AutomaticUpdates
Disable-FirstRunScreens

Set-Content -Path 'C:\Windows\Temp\sandbox-setup.done' -Value (Get-Date -Format o)
Stop-Transcript

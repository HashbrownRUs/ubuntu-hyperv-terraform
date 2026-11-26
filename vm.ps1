param([Parameter(Mandatory)][ValidateSet('Create','Destroy')][string]$Action)
$ErrorActionPreference = 'Stop'
Import-Module Hyper-V
$name = $env:VM_NAME
if ($name -cnotmatch '^[a-z][a-z0-9-]{0,62}$') { throw 'Invalid VM name' }
$dir = Join-Path $env:VM_ROOT $name
$disk = Join-Path $dir 'os.vhdx'
$marker = Join-Path $dir '.terraform-owned'
$vm = Get-VM -Name $name -ErrorAction SilentlyContinue
if ($Action -eq 'Destroy') {
    if (-not (Test-Path -LiteralPath $marker)) { throw 'Ownership marker missing; refusing deletion' }
    if ($vm) {
        if ($vm.Id.ToString() -ne (Get-Content -LiteralPath $marker -Raw).Trim()) { throw 'VM ownership mismatch' }
        if ($vm.State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
        Remove-VM -VM $vm -Force
    }
    Remove-Item -LiteralPath $dir -Recurse -Force
    return
}
if ($vm -or (Test-Path -LiteralPath $dir)) { throw 'VM or directory already exists; refusing overwrite' }
Get-VMSwitch -Name $env:VM_SWITCH | Out-Null
if (-not (Test-Path -LiteralPath $env:VM_BASE)) { throw 'Base VHDX not found' }
if (-not (Test-Path -LiteralPath $env:VM_OSCDIMG)) { throw 'oscdimg.exe not found' }
if ($env:VM_KEY -notmatch '^ssh-(ed25519|rsa) [A-Za-z0-9+/=]+(?: [^\r\n]*)?$') { throw 'Invalid SSH public key' }
$created = $null
New-Item -ItemType Directory -Path $dir | Out-Null
try {
    Copy-Item -LiteralPath $env:VM_BASE -Destination $disk
    Resize-VHD -Path $disk -SizeBytes ([long]$env:VM_DISK * 1GB)
    $seed = Join-Path $dir 'seed'
    New-Item -ItemType Directory -Path $seed | Out-Null
    $key = $env:VM_KEY.Split(' ')[0..1] -join ' '
    $data = @"
#cloud-config
hostname: $name
manage_etc_hosts: true
users:
  - name: $env:VM_USER
    groups: [adm, sudo]
    shell: /bin/bash
    sudo: 'ALL=(ALL) NOPASSWD:ALL'
    lock_passwd: true
    ssh_authorized_keys:
      - $key
ssh_pwauth: false
disable_root: true
package_update: true
packages:
  - openssh-server
  - linux-virtual
  - linux-cloud-tools-virtual
  - linux-tools-virtual
runcmd:
  - [systemctl, enable, --now, ssh]
  - [systemctl, start, hv-kvp-daemon.service]
power_state:
  mode: reboot
  timeout: 120
  condition: true
"@
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $seed 'user-data'), ($data -replace "`r`n", "`n") + "`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $seed 'meta-data'), "instance-id: $([guid]::NewGuid())`nlocal-hostname: $name`n", $utf8)
    $iso = Join-Path $dir 'seed.iso'
    & $env:VM_OSCDIMG -n -j2 -lCIDATA $seed $iso
    if ($LASTEXITCODE -ne 0) { throw 'ISO creation failed' }
    $created = New-VM -Name $name -Generation 2 -MemoryStartupBytes ([long]$env:VM_RAM * 1MB) -VHDPath $disk -SwitchName $env:VM_SWITCH -Path $dir
    Set-Content -LiteralPath $marker -Value $created.Id.ToString()
    Set-VMProcessor -VMName $name -Count ([int]$env:VM_CPU)
    Set-VM -Name $name -AutomaticStartAction Start -AutomaticStopAction ShutDown -AutomaticCheckpointsEnabled $false
    Set-VMFirmware -VMName $name -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority -FirstBootDevice (Get-VMHardDiskDrive -VMName $name | Select-Object -First 1)
    # The integration service ID is independent of display language.
    Get-VMIntegrationService -VMName $name | Where-Object { $_.Name -eq 'Key-Value Pair Exchange' } | Enable-VMIntegrationService
    Add-VMDvdDrive -VMName $name -Path $iso
    Start-VM -Name $name
} catch {
    if ($created) {
        Stop-VM -VM $created -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -VM $created -Force
    }
    Remove-Item -LiteralPath $dir -Recurse -Force
    throw
}

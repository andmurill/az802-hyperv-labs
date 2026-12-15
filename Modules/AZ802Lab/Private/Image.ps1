# Windows images: cached base VHDX per (ISO, image, size), differencing OS disks, unattend.xml.
#
# The cache key is SHA1("<iso full path lower>|<iso length>|<image pattern>|<size GB>"), first 10 hex chars:
#   <CachePath>\base-<key>.vhdx      Windows applied with DISM, never booted (built on first use)
#   <CachePath>\patched-<key>.vhdx   fully updated + sysprepped (Tools\New-PatchedBaseImage.ps1); preferred when present
# Both are read-only parents of differencing disks: never edit or delete them while VMs use them.

function Get-LabImageKey {
    param([Parameter(Mandatory)][string]$Iso, [Parameter(Mandatory)][string]$ImagePattern, [Parameter(Mandatory)][int]$SizeGB)
    $item = Get-Item -LiteralPath $Iso
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(('{0}|{1}|{2}|{3}' -f $item.FullName.ToLower(), $item.Length, $ImagePattern, $SizeGB))
        ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').Substring(0, 10)
    }
    finally { $sha.Dispose() }
}

function Get-LabBaseImage {
    # Path of the patched base if present (unless -IgnorePatched), else the plain base (built once; a named mutex makes
    # parallel builds wait for the one that creates it).
    param(
        [Parameter(Mandatory)][string]$Iso, [Parameter(Mandatory)][string]$ImagePattern, [Parameter(Mandatory)][int]$SizeGB,
        [Parameter(Mandatory)][string]$CachePath, [switch]$IgnorePatched
    )
    New-Item -ItemType Directory -Force -Path $CachePath | Out-Null
    $key = Get-LabImageKey -Iso $Iso -ImagePattern $ImagePattern -SizeGB $SizeGB
    $patched = Join-Path $CachePath "patched-$key.vhdx"
    if (-not $IgnorePatched -and (Test-Path $patched)) { return $patched }
    $base = Join-Path $CachePath "base-$key.vhdx"
    $mutex = New-Object System.Threading.Mutex($false, "Global\LabBaseImage_$key")
    try { [void]$mutex.WaitOne() } catch [System.Threading.AbandonedMutexException] { }
    try {
        if (Test-Path $base) { return $base }
        Write-LabInfo "Building the cached base image from $(Split-Path $Iso -Leaf) (first time only, 3-6 minutes)"
        $tmp = Join-Path $CachePath "base-$key.building.vhdx"
        if (Test-Path $tmp) { Dismount-VHD -Path $tmp -ErrorAction SilentlyContinue; Remove-Item $tmp -Force }
        Mount-DiskImage -ImagePath $Iso | Out-Null
        try {
            $letter = (Get-DiskImage -ImagePath $Iso | Get-Volume).DriveLetter
            $wim = "${letter}:\sources\install.wim"
            if (-not (Test-Path $wim)) { $wim = "${letter}:\sources\install.esd" }
            if (-not (Test-Path $wim)) { throw "No install.wim or install.esd in $Iso." }
            $images = @(Get-WindowsImage -ImagePath $wim)
            $img = $images | Where-Object ImageName -like $ImagePattern | Select-Object -First 1
            if (-not $img) {
                $names = ($images | ForEach-Object { "[$($_.ImageIndex)] $($_.ImageName)" }) -join '; '
                throw "No image in $Iso matches '$ImagePattern'. Available: $names"
            }
            Write-LabInfo "Image: $($img.ImageName)"
            New-VHD -Path $tmp -SizeBytes ([int64]$SizeGB * 1GB) -Dynamic | Out-Null
            $disk = Mount-VHD -Path $tmp -Passthru | Get-Disk
            try {
                Initialize-Disk -Number $disk.Number -PartitionStyle GPT
                $efi = New-Partition -DiskNumber $disk.Number -Size 260MB -GptType '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' -AssignDriveLetter
                Format-Volume -Partition $efi -FileSystem FAT32 -NewFileSystemLabel 'System' -Confirm:$false | Out-Null
                New-Partition -DiskNumber $disk.Number -Size 16MB -GptType '{e3c9e316-0b5c-4db8-817d-f92df00215ae}' | Out-Null
                $win = New-Partition -DiskNumber $disk.Number -UseMaximumSize -GptType '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}' -AssignDriveLetter
                Format-Volume -Partition $win -FileSystem NTFS -NewFileSystemLabel 'Windows' -Confirm:$false | Out-Null
                Expand-WindowsImage -ImagePath $wim -Index $img.ImageIndex -ApplyPath "$($win.DriveLetter):\" | Out-Null
                & bcdboot "$($win.DriveLetter):\Windows" /s "$($efi.DriveLetter):" /f UEFI | Out-Null
                if ($LASTEXITCODE -ne 0) { throw 'bcdboot failed.' }
            }
            finally { Dismount-VHD -Path $tmp }
        }
        finally { Dismount-DiskImage -ImagePath $Iso | Out-Null }
        Move-Item -Path $tmp -Destination $base -Force
        Set-ItemProperty -Path $base -Name IsReadOnly -Value $true
        "ISO: $(Split-Path $Iso -Leaf)`r`nImage: $($img.ImageName)`r`nSize: $SizeGB GB`r`nBuilt: $(Get-Date)" | Set-Content -Path (Join-Path $CachePath "base-$key.txt")
        return $base
    }
    finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

function New-LabUnattendXml {
    # First-boot answer file. -LocalAdmin empty = set the built-in Administrator password (servers); otherwise create that
    # extra local admin (Windows client). OOBE is skipped entirely.
    param([Parameter(Mandatory)][string]$ComputerName, [Parameter(Mandatory)][string]$Password,
          [string]$LocalAdmin = '', [string]$TimeZone = 'UTC')
    $pw = [System.Security.SecurityElement]::Escape($Password)
    $accounts = if ($LocalAdmin) {
        "<LocalAccounts><LocalAccount wcm:action=`"add`"><Name>$LocalAdmin</Name><Group>Administrators</Group><Password><Value>$pw</Value><PlainText>true</PlainText></Password></LocalAccount></LocalAccounts>"
    } else {
        "<AdministratorPassword><Value>$pw</Value><PlainText>true</PlainText></AdministratorPassword>"
    }
    $ns = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
    @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $ns>
      <ComputerName>$ComputerName</ComputerName>
      <TimeZone>$TimeZone</TimeZone>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $ns>
      <InputLocale>0409:00000409</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $ns>
      <OOBE><HideEULAPage>true</HideEULAPage><HideLocalAccountScreen>true</HideLocalAccountScreen><HideOEMRegistrationScreen>true</HideOEMRegistrationScreen><HideOnlineAccountScreens>true</HideOnlineAccountScreens><HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE><ProtectYourPC>3</ProtectYourPC><SkipMachineOOBE>true</SkipMachineOOBE><SkipUserOOBE>true</SkipUserOOBE></OOBE>
      <UserAccounts>$accounts</UserAccounts>
    </component>
  </settings>
</unattend>
"@
}

function Set-LabVhdUnattend {
    # Writes \Windows\Panther\unattend.xml into an offline Windows VHDX. Disks built on the same base share a disk GUID and
    # Windows takes the second one offline, so only one is mounted at a time (global mutex).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$UnattendXml)
    $mutex = New-Object System.Threading.Mutex($false, 'Global\LabVhdMount')
    try { [void]$mutex.WaitOne() } catch [System.Threading.AbandonedMutexException] { }
    try {
        $disk = Mount-VHD -Path $Path -Passthru | Get-Disk
        try {
            $part = Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq 'Basic' | Sort-Object Size -Descending | Select-Object -First 1
            if (-not $part) { throw "No Windows partition found in $Path." }
            if (-not $part.DriveLetter) {
                Add-PartitionAccessPath -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber -AssignDriveLetter
                $part = Get-Partition -DiskNumber $disk.Number -PartitionNumber $part.PartitionNumber
            }
            if (-not $part.DriveLetter) { throw "Could not get a drive letter for the Windows partition in $Path." }
            $panther = "$($part.DriveLetter):\Windows\Panther"
            New-Item -ItemType Directory -Force -Path $panther | Out-Null
            [System.IO.File]::WriteAllText("$panther\unattend.xml", $UnattendXml, (New-Object System.Text.UTF8Encoding $false))
        }
        finally { Dismount-VHD -Path $Path }
    }
    finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

function New-LabOsDisk {
    # Per-VM OS disk: differencing disk on the cached base (starts at a few MB) + that VM's unattend.xml.
    param(
        [Parameter(Mandatory)][string]$Iso, [Parameter(Mandatory)][string]$ImagePattern, [Parameter(Mandatory)][int]$SizeGB,
        [Parameter(Mandatory)][string]$CachePath, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$UnattendXml,
        [switch]$IgnorePatched
    )
    $parent = Get-LabBaseImage -Iso $Iso -ImagePattern $ImagePattern -SizeGB $SizeGB -CachePath $CachePath -IgnorePatched:$IgnorePatched
    Write-LabInfo ('OS disk on {0}' -f (Split-Path $parent -Leaf))
    if (Test-Path $Path) { Remove-Item $Path -Force }
    New-Item -ItemType Directory -Force -Path (Split-Path $Path -Parent) | Out-Null
    New-VHD -Path $Path -ParentPath $parent -Differencing | Out-Null
    Set-LabVhdUnattend -Path $Path -UnattendXml $UnattendXml
}

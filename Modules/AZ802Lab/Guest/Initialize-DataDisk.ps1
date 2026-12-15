# Runs INSIDE any lab VM with data disks over PowerShell Direct (RAW data disks: GPT, one partition, letter/file system/label).
# Called by the module with Invoke-LabGuest -ScriptFile. To run it by hand from the host:
#   Invoke-Command -VMName <VM> -Credential (Get-Credential) -FilePath <this file> -ArgumentList (, @(@{ SizeGB = 20; Letter = 'E' }))
# Arguments: $Specs = DataDisks entries of the VM in Lab.psd1

param($Specs)
$ErrorActionPreference = 'Stop'
$raw = @(Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Sort-Object Number)
for ($i = 0; $i -lt [Math]::Min($raw.Count, @($Specs).Count); $i++) {
    $s = @($Specs)[$i]
    $fs = if ($s.FileSystem) { $s.FileSystem } else { 'NTFS' }
    $label = if ($s.Label) { $s.Label } else { "Data$($i + 1)" }
    Initialize-Disk -Number $raw[$i].Number -PartitionStyle GPT
    $part = if ($s.Letter) { New-Partition -DiskNumber $raw[$i].Number -UseMaximumSize -DriveLetter $s.Letter } else { New-Partition -DiskNumber $raw[$i].Number -UseMaximumSize -AssignDriveLetter }
    $fmt = @{ FileSystem = $fs; NewFileSystemLabel = $label; Confirm = $false }
    if ($s.AllocationUnitSize) { $fmt.AllocationUnitSize = [int]$s.AllocationUnitSize }
    $part | Format-Volume @fmt | Out-Null
}


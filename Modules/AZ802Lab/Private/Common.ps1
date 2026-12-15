# Common helpers: console output, retries, credentials, small conversions.

# One color scheme for all console output (readable on the default black/blue PowerShell backgrounds).
$script:LabTheme = @{
    Step = 'Cyan'; Label = 'Gray'; Value = 'White'; Name = 'Cyan'; Address = 'Yellow'; Domain = 'Green'
    Time = 'Magenta'; Good = 'Green'; Bad = 'Red'; Warn = 'Yellow'; Dim = 'DarkGray'
}
# Prefix colors for parallel VM output, assigned in build order.
$script:LabPrefixColors = @('Cyan', 'Magenta', 'Yellow', 'Green', 'Blue', 'DarkCyan', 'DarkYellow', 'DarkMagenta', 'DarkGreen')

function Write-LabStep {
    # Section header. While a measured run is in automatic mode (VM builds, Reset, Remove, patched base) it also closes the
    # previous timing step of the current scope and opens a new one named -Step (default: the message).
    param([Parameter(Mandatory)][string]$Message, [string]$Step)
    Write-Host "`n==> $Message" -ForegroundColor Cyan
    if ($script:Timing -and $script:Timing.Auto) { Start-LabTimingStep -Step $(if ($Step) { $Step } else { $Message }) }
}

function Write-LabValue {
    # "  Label      : value" with the label and the value in different colors.
    param([Parameter(Mandatory)][string]$Label, [AllowEmptyString()][string]$Value, [string]$Color = $script:LabTheme.Value, [int]$Width = 12)
    Write-Host ("  {0,-$Width} : " -f $Label) -NoNewline -ForegroundColor $script:LabTheme.Label
    Write-Host $Value -ForegroundColor $Color
}

function Write-LabInfo {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Message, [ConsoleColor]$Color = [ConsoleColor]::Gray)
    Write-Host "  $Message" -ForegroundColor $Color
}

function Invoke-LabRetry {
    <#
    Runs -ScriptBlock until it returns a truthy value (returned) or the timeout expires (throws with the last error).
    Internal variables use a __retry prefix so the caller's script block never sees them shadow its own variables.
    Script blocks run with dynamic scope: they must not rely on variables named like this function's parameters.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$ScriptBlock,
        [string]$Activity = 'the operation',
        [int]$TimeoutMinutes = 10,
        [int]$IntervalSeconds = 15,
        [int]$NoteSeconds = 90
    )
    $__retryDeadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $__retryNote = Get-Date
    $__retryLast = ''
    while ($true) {
        try {
            $__retryResult = & $ScriptBlock
            if ($__retryResult) { return $__retryResult }
            $__retryLast = 'condition not met yet'
        }
        catch { $__retryLast = $_.Exception.Message }
        if ((Get-Date) -ge $__retryDeadline) { throw "Timed out after $TimeoutMinutes min waiting for $Activity. Last result: $__retryLast" }
        if (((Get-Date) - $__retryNote).TotalSeconds -ge $NoteSeconds) {
            Write-LabInfo "still waiting for $Activity ($__retryLast)" -Color DarkYellow
            $__retryNote = Get-Date
        }
        Start-Sleep -Seconds $IntervalSeconds
    }
}

function New-LabCredential {
    param([Parameter(Mandatory)][string]$UserName, [Parameter(Mandatory)][string]$Password)
    New-Object System.Management.Automation.PSCredential($UserName, (ConvertTo-SecureString $Password -AsPlainText -Force))
}

function ConvertTo-LabDistinguishedName {
    param([Parameter(Mandatory)][string]$DomainName)
    'DC=' + ($DomainName -replace '\.', ',DC=')
}

function Write-LabResult {
    # Prints PASS/FAIL lines for an ordered dictionary of check => bool and throws when any check failed.
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Results, [Parameter(Mandatory)][string]$Stage)
    foreach ($key in @($Results.Keys)) {
        $ok = [bool]$Results[$key]
        Write-Host ('  {0,-52} ' -f $key) -NoNewline -ForegroundColor $script:LabTheme.Value
        Write-Host $(if ($ok) { 'PASS' } else { 'FAIL' }) -ForegroundColor $(if ($ok) { $script:LabTheme.Good } else { $script:LabTheme.Bad })
    }
    if (@($Results.Values | ForEach-Object { [bool]$_ }) -contains $false) { throw "$Stage self-test failed. Paste the FAIL lines above." }
}

function Assert-LabHost {
    # Administrator + Hyper-V module present.
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this from an elevated PowerShell (Run as administrator).' }
    if (-not (Get-Command New-VM -ErrorAction SilentlyContinue)) { throw 'The Hyper-V PowerShell module is missing. Enable Hyper-V and its management tools first.' }
}

function Write-LabFailure {
    <#
    Clean end of a failed run in the entry scripts (instead of a PowerShell stack trace): what failed, why, where the
    diagnostics and logs are, and what to run next.
    #>
    param([Parameter(Mandatory)]$ErrorRecord, $Run, [string]$Next)
    $msg = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception.Message } else { "$ErrorRecord" }
    $T = $script:LabTheme
    Write-Host ''
    Write-Host ('  ' + ('=' * 78)) -ForegroundColor $T.Bad
    $lines = @($msg -split "`r?`n" | Where-Object { $_ -match '\S' })
    Write-Host '  FAILED  ' -NoNewline -ForegroundColor $T.Bad; Write-Host $lines[0] -ForegroundColor $T.Value
    foreach ($l in ($lines | Select-Object -Skip 1)) { Write-Host "          $l" -ForegroundColor $T.Value }
    if ($Run -and $Run.Directory) {
        $diag = Join-Path $Run.Directory 'diag'
        if (Test-Path $diag) { Write-LabValue 'Diagnostics' $diag -Color $T.Address -Width 11 }
        Write-LabValue 'Run folder' $Run.Directory -Color $T.Address -Width 11
    }
    if ($Next) { Write-LabValue 'Next' $Next -Color $T.Warn -Width 11 }
    Write-Host ('  ' + ('=' * 78)) -ForegroundColor $T.Bad
}

function Send-LabNotification {
    # Windows toast (Windows PowerShell 5.1, WinRT) so a long run is noticed when you are away; a beep if toasts are not available.
    param([Parameter(Mandatory)][string]$Title, [string]$Message = '', [switch]$Failed)
    try {
        $null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        $null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
        $esc = { param($t) [System.Security.SecurityElement]::Escape($t) }
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml("<toast><visual><binding template=`"ToastGeneric`"><text>$(& $esc $Title)</text><text>$(& $esc $Message)</text></binding></visual></toast>")
        $appId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show([Windows.UI.Notifications.ToastNotification]::new($xml))
    }
    catch { try { if ($Failed) { [console]::Beep(440, 600) } else { [console]::Beep(880, 250); [console]::Beep(1175, 250) } } catch { } }
}

function Get-LabMemoryAndDiskCheck {
    # Preflight capacity for the VMs about to be built: free RAM (static memory, so all of it is needed at start) and free
    # disk (differencing OS disk grows to roughly 8-12 GB per VM during a build). Returns problems (empty = enough).
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][object[]]$VMs)
    $problems = @()
    $needRam = [int](($VMs | Measure-Object MemoryGB -Sum).Sum)
    $freeRam = [math]::Floor((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB)
    if ($needRam -gt $freeRam) { $problems += "RAM: the VMs to build need $needRam GB, only $freeRam GB is free (close apps, stop other labs, or remove optional VMs)." }
    $needDisk = 12 * $VMs.Count + 10
    $freeDisk = [math]::Floor((Get-PSDrive -Name ($Config.VMPath.Substring(0, 1))).Free / 1GB)
    if ($needDisk -gt $freeDisk) { $problems += "Disk: about $needDisk GB needed on $($Config.VMPath.Substring(0, 2)), only $freeDisk GB free." }
    [pscustomobject]@{ NeedRamGB = $needRam; FreeRamGB = $freeRam; NeedDiskGB = $needDisk; FreeDiskGB = $freeDisk; Problems = $problems }
}

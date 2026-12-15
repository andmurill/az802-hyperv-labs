# Run timing: every Deploy/Reset/Remove/patched-base run gets its own folder under Logs\<Lab>\ with the transcript, raw
# timing records (JSON lines, one file per scope so parallel jobs never write the same file) and a CSV + Markdown report.
#
#   Scope  'Lab' (the run itself) or a VM name.     Phase  'Wave 1', 'Finish', ... (deploy) or the operation.
#   Step   a short name; in VM builds every Write-LabStep opens a new step and closes the previous one automatically.

$script:Timing = @{ Directory = $null; Lab = $null; Scope = 'Lab'; Phase = ''; Auto = $false; Open = @{} }

function Set-LabTimingContext {
    # Sets scope/phase/auto-step for this process; returns the previous context so the caller can restore it.
    param([string]$Directory, [string]$Lab, [string]$Scope, [string]$Phase, [Nullable[bool]]$Auto)
    $prev = @{ Directory = $script:Timing.Directory; Lab = $script:Timing.Lab; Scope = $script:Timing.Scope; Phase = $script:Timing.Phase; Auto = $script:Timing.Auto }
    if ($PSBoundParameters.ContainsKey('Directory')) { $script:Timing.Directory = $Directory }
    if ($PSBoundParameters.ContainsKey('Lab'))       { $script:Timing.Lab = $Lab }
    if ($PSBoundParameters.ContainsKey('Scope'))     { $script:Timing.Scope = $Scope }
    if ($PSBoundParameters.ContainsKey('Phase'))     { $script:Timing.Phase = $Phase }
    if ($null -ne $Auto)                             { $script:Timing.Auto = [bool]$Auto }
    $prev
}

function Add-LabTimingRecord {
    param([Parameter(Mandatory)][hashtable]$Record, [string]$Scope = $script:Timing.Scope)
    if (-not $script:Timing.Directory) { return }
    $file = Join-Path $script:Timing.Directory (($Scope -replace '[^\w\-]', '_') + '.jsonl')
    $Record.Lab = $script:Timing.Lab
    Add-Content -Path $file -Value ([pscustomobject]$Record | ConvertTo-Json -Compress -Depth 5) -Encoding UTF8
}

function Start-LabTimingStep {
    # Closes the open step of the scope (status OK) and opens a new one.
    param([Parameter(Mandatory)][string]$Step, [string]$Scope = $script:Timing.Scope, [string]$Phase = $script:Timing.Phase)
    if (-not $script:Timing.Directory) { return }
    Stop-LabTimingStep -Scope $Scope
    $script:Timing.Open[$Scope] = @{ Step = $Step; Phase = $Phase; Start = Get-Date; Watch = [Diagnostics.Stopwatch]::StartNew() }
}

function Stop-LabTimingStep {
    param([string]$Scope = $script:Timing.Scope, [ValidateSet('OK', 'Failed')][string]$Status = 'OK')
    if (-not $script:Timing.Directory -or -not $script:Timing.Open.ContainsKey($Scope)) { return }
    $o = $script:Timing.Open[$Scope]; $script:Timing.Open.Remove($Scope)
    $o.Watch.Stop()
    Add-LabTimingRecord -Scope $Scope -Record @{
        Type = 'Step'; Scope = $Scope; Phase = $o.Phase; Step = $o.Step; Status = $Status
        Start = $o.Start.ToString('o'); End = $o.Start.Add($o.Watch.Elapsed).ToString('o'); Seconds = [math]::Round($o.Watch.Elapsed.TotalSeconds, 1)
    }
}

function Get-LabHostInfo {
    # Hardware/OS facts for the report (best effort: anything that cannot be read is left empty).
    param([string]$Path = 'C:\')
    $info = [ordered]@{ Cpu = ''; LogicalCpus = 0; RamGB = 0; FreeRamGB = 0; Os = ''; Disk = '' }
    try {
        $cpu = @(Get-CimInstance Win32_Processor)
        $info.Cpu = ($cpu[0].Name -replace '\s+', ' ').Trim()
        $info.LogicalCpus = ($cpu | Measure-Object NumberOfLogicalProcessors -Sum).Sum
        $os = Get-CimInstance Win32_OperatingSystem
        $info.RamGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
        $info.FreeRamGB = [math]::Round($os.FreePhysicalMemory / 1MB)
        $info.Os = "$($os.Caption) (build $($os.BuildNumber))"
        $part = Get-Partition -DriveLetter $Path.Substring(0, 1) -ErrorAction Stop
        $disk = Get-Disk -Number $part.DiskNumber
        $media = (Get-PhysicalDisk -ErrorAction SilentlyContinue | Where-Object DeviceId -eq "$($disk.Number)").MediaType
        $info.Disk = "$($Path.Substring(0, 2)) $($disk.FriendlyName) ($($disk.BusType)$(if ($media) { ", $media" }))"
    }
    catch { }
    $info
}

function Start-LabRun {
    <#
    .SYNOPSIS
        Starts a measured run: folder Logs\<Lab>\<yyyyMMdd-HHmmss>-<operation>\ with transcript and timing records.
        End it with Stop-LabRun (in a finally block).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [Parameter(Mandatory)][string]$Operation, [hashtable]$Option = @{})
    $cfg = Import-LabConfig -Lab $Lab
    $stamp = Get-Date
    $dir = Join-Path $script:RepoRoot ('Logs\{0}\{1:yyyyMMdd-HHmmss}-{2}' -f $cfg.Name, $stamp, $Operation.ToLower())
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    try { Start-Transcript -Path (Join-Path $dir 'transcript.log') | Out-Null } catch { }
    Set-LabTimingContext -Directory $dir -Lab $cfg.Name -Scope 'Lab' -Phase $Operation -Auto $true | Out-Null
    $script:Timing.Open = @{}
    $key = $null; $patched = $false
    if ($cfg.Media.ServerIso) {
        $key = Get-LabImageKey -Iso $cfg.Media.ServerIso -ImagePattern $cfg.Media.ServerImage -SizeGB (@($cfg.VMs.Values)[0].OsDiskGB)
        $patched = Test-Path (Join-Path $cfg.Media.CachePath "patched-$key.vhdx")
    }
    $module = Get-Module AZ802Lab | Select-Object -First 1
    Add-LabTimingRecord -Scope 'Lab' -Record @{
        Type = 'Meta'; Operation = $Operation; Start = $stamp.ToString('o'); Options = $Option
        Host = (Get-LabHostInfo -Path $cfg.VMPath); ModuleVersion = "$($module.Version)"
        ServerIso = $(if ($cfg.Media.ServerIso) { Split-Path $cfg.Media.ServerIso -Leaf }); PatchedBase = $patched
        MaxParallel = $cfg.MaxParallel; Description = $cfg.Description
        VMs = @($cfg.VMs.Values | ForEach-Object { @{ Name = $_.Name; Kind = $_.Kind; Wave = $_.Wave; Domain = $_.Domain.Name; Ip = $_.Ip; MemoryGB = $_.MemoryGB; Optional = $_.Optional } })
    }
    Write-LabValue 'Run folder' $dir -Color $script:LabTheme.Address
    [pscustomobject]@{ Lab = $cfg.Name; LabDir = $cfg.LabDir; Operation = $Operation; Directory = $dir; Start = $stamp; Watch = [Diagnostics.Stopwatch]::StartNew() }
}

function Stop-LabRun {
    <#
    .SYNOPSIS
        Ends a measured run: closes open steps, writes timing.csv and timing.md into the run folder, prints the summary and,
        with -Publish, copies the report to Labs\<Lab>\Timings\ (tracked in git) and adds it to that folder's index.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Run, [ValidateSet('Succeeded', 'Failed', 'Interrupted')][string]$Status = 'Succeeded', [switch]$Publish)
    $Run.Watch.Stop()
    foreach ($s in @($script:Timing.Open.Keys)) { Stop-LabTimingStep -Scope $s -Status $(if ($Status -eq 'Succeeded') { 'OK' } else { 'Failed' }) }
    Add-LabTimingRecord -Scope 'Lab' -Record @{
        Type = 'Run'; Operation = $Run.Operation; Status = $Status
        Start = $Run.Start.ToString('o'); End = $Run.Start.Add($Run.Watch.Elapsed).ToString('o'); Seconds = [math]::Round($Run.Watch.Elapsed.TotalSeconds, 1)
    }
    try { Stop-Transcript | Out-Null } catch { }
    Set-LabTimingContext -Directory $null -Auto $false | Out-Null
    $report = Get-LabTimingReport -Path $Run.Directory
    $T = $script:LabTheme
    $statusColor = if ($Status -eq 'Succeeded') { $T.Good } else { $T.Bad }
    Write-Host ''
    Write-Host '  Total ' -NoNewline -ForegroundColor $T.Label
    Write-Host $report.Total -NoNewline -ForegroundColor $T.Time
    Write-Host "  ($Status)" -ForegroundColor $statusColor
    foreach ($ph in $report.Phases) {
        Write-Host ('    {0,-50} ' -f $ph.Step) -NoNewline -ForegroundColor $T.Value
        Write-Host $ph.Duration -NoNewline -ForegroundColor $T.Time
        if ($ph.Status -ne 'OK') { Write-Host "  $($ph.Status)" -ForegroundColor $T.Bad } else { Write-Host '' }
    }
    Write-LabValue 'Timing report' $report.Markdown -Color $T.Address
    if ($Publish) {
        $dest = Join-Path $Run.LabDir 'Timings'
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        $name = (Split-Path $Run.Directory -Leaf) + '.md'
        Copy-Item $report.Markdown (Join-Path $dest $name) -Force
        $index = Join-Path $dest 'README.md'
        if (-not (Test-Path $index)) {
            Set-Content -Path $index -Encoding UTF8 -Value @(
                "# Lab $($Run.Lab): measured run times", '',
                'Each row links to the full report (phases, every VM and every step, host hardware).', '',
                '| Date | Operation | Result | Total | Host | Base image | Report |', '| --- | --- | --- | --- | --- | --- | --- |')
        }
        Add-Content -Path $index -Encoding UTF8 -Value ('| {0:yyyy-MM-dd HH:mm} | {1} | {2} | {3} | {4} | {5} | [{6}]({6}) |' -f $Run.Start, $Run.Operation, $Status, $report.Total, $report.HostShort, $report.Base, $name)
        Write-LabValue 'Published' (Join-Path $dest $name) -Color $script:LabTheme.Address
    }
    # long runs: a Windows notification, so the end is noticed when you are away from the console
    if ($Run.Watch.Elapsed.TotalMinutes -ge 3) {
        Send-LabNotification -Title "Lab $($Run.Lab): $($Run.Operation) $($Status.ToLower())" -Message "Total $($report.Total)" -Failed:($Status -ne 'Succeeded')
    }
}

function Get-LabLastSuccessfulRun {
    # Newest SUCCEEDED run of an operation for a lab: total seconds and seconds per phase ('Prepare', 'Wave 1', ..., 'Finish').
    # Used for time estimates. $null when there is none.
    param([Parameter(Mandatory)][string]$Lab, [string]$Operation = 'Deploy')
    $root = Join-Path $script:RepoRoot "Logs\$Lab"
    foreach ($d in @(Get-ChildItem $root -Directory -Filter "*-$($Operation.ToLower())" -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
        $f = Join-Path $d.FullName 'Lab.jsonl'
        if (-not (Test-Path $f)) { continue }
        $recs = @(Get-Content $f -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
        $run = $recs | Where-Object Type -eq 'Run' | Select-Object -Last 1
        if (-not $run -or $run.Status -ne 'Succeeded') { continue }
        $phases = @{}
        foreach ($st in @($recs | Where-Object Type -eq 'Step')) { $k = "$($st.Phase)"; $phases[$k] = [double]$phases[$k] + [double]$st.Seconds }
        return [pscustomobject]@{ Folder = $d.Name; Seconds = [double]$run.Seconds; Phases = $phases; Start = [datetime]$run.Start }
    }
    $null
}

function Get-LabTimingReport {
    <#
    .SYNOPSIS
        Builds timing.csv and timing.md from the raw records of a run folder (also usable to regenerate an old report).
        Returns the paths, the total duration and a short console summary.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $recs = @(Get-ChildItem -Path $Path -Filter *.jsonl | ForEach-Object { Get-Content $_.FullName -Encoding UTF8 } | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    $meta  = $recs | Where-Object Type -eq 'Meta' | Select-Object -First 1
    $run   = $recs | Where-Object Type -eq 'Run' | Select-Object -Last 1
    $steps = @($recs | Where-Object Type -eq 'Step' | Sort-Object { [datetime]$_.Start })
    $fmt = { param($sec) $t = [TimeSpan]::FromSeconds([double]$sec); '{0:00}:{1:00}:{2:00}' -f [math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds }
    $time = { param($iso) ([datetime]$iso).ToString('HH:mm:ss') }

    $steps | Select-Object Lab, Scope, Phase, Step, Status, Start, End, Seconds | Export-Csv -Path (Join-Path $Path 'timing.csv') -NoTypeInformation -Encoding UTF8

    $totalSec = if ($run) { $run.Seconds } elseif ($steps) { (([datetime]$steps[-1].End) - ([datetime]$steps[0].Start)).TotalSeconds } else { 0 }
    $total = & $fmt $totalSec
    $h = $meta.Host
    $hostShort = if ($h) { "$($h.LogicalCpus) vCPU, $($h.RamGB) GB" } else { '' }
    $base = if ($meta.PatchedBase) { 'patched' } else { 'ISO level' }
    $vmMeta = @{}; foreach ($v in @($meta.VMs)) { $vmMeta[$v.Name] = $v }

    $md = New-Object System.Collections.Generic.List[string]
    $md.Add("# Lab $($meta.Lab): $($meta.Operation) - $(([datetime]$meta.Start).ToString('yyyy-MM-dd HH:mm'))")
    $md.Add('')
    $md.Add('| | |'); $md.Add('| --- | --- |')
    $md.Add("| Result | $(if ($run) { $run.Status } else { 'Interrupted (no end record)' }) |")
    $md.Add("| Total | **$total** |")
    $md.Add("| Lab | $($meta.Description) |")
    if ($h) {
        $md.Add("| CPU | $($h.Cpu), $($h.LogicalCpus) logical processors |")
        $md.Add("| Memory | $($h.RamGB) GB ($($h.FreeRamGB) GB free at start) |")
        $md.Add("| Host OS | $($h.Os) |")
        $md.Add("| VM disk | $($h.Disk) |")
    }
    $md.Add("| Base image | $base ($($meta.ServerIso)) |")
    $md.Add("| Parallel builds | $($meta.MaxParallel) |")
    if ($meta.Options) { $opts = ($meta.Options.PSObject.Properties | Where-Object { $_.Value } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ', '; if ($opts) { $md.Add("| Options | $opts |") } }
    $md.Add("| Module | AZ802Lab $($meta.ModuleVersion) |")

    $labSteps = @($steps | Where-Object Scope -eq 'Lab')
    if ($labSteps) {
        $md.Add(''); $md.Add('## Phases'); $md.Add('')
        $md.Add('| Phase | Start | End | Duration | Result |'); $md.Add('| --- | --- | --- | --- | --- |')
        foreach ($s in $labSteps) { $md.Add("| $($s.Step) | $(& $time $s.Start) | $(& $time $s.End) | $(& $fmt $s.Seconds) | $($s.Status) |") }
    }
    $vmNames = @($steps | Where-Object Scope -ne 'Lab' | ForEach-Object Scope | Select-Object -Unique)
    if ($vmNames) {
        $md.Add(''); $md.Add('## Virtual machines'); $md.Add('')
        $md.Add('| VM | Wave | Kind | Start | End | Duration | Result |'); $md.Add('| --- | --- | --- | --- | --- | --- | --- |')
        $rows = foreach ($n in $vmNames) {
            $vs = @($steps | Where-Object Scope -eq $n)
            $sec = (([datetime]$vs[-1].End) - ([datetime]$vs[0].Start)).TotalSeconds
            [pscustomobject]@{ Name = $n; Wave = $vmMeta[$n].Wave; Kind = $vmMeta[$n].Kind; Start = $vs[0].Start; End = $vs[-1].End; Seconds = $sec
                               Result = $(if ($vs | Where-Object Status -eq 'Failed') { 'Failed' } else { 'OK' }) }
        }
        foreach ($r in ($rows | Sort-Object Wave, Start)) { $md.Add("| $($r.Name) | $($r.Wave) | $($r.Kind) | $(& $time $r.Start) | $(& $time $r.End) | $(& $fmt $r.Seconds) | $($r.Result) |") }
        $md.Add(''); $md.Add('## Steps per VM'); $md.Add('')
        $md.Add('| VM | Step | Duration | Share | Result |'); $md.Add('| --- | --- | --- | --- | --- |')
        foreach ($r in ($rows | Sort-Object Wave, Start)) {
            foreach ($s in @($steps | Where-Object Scope -eq $r.Name)) {
                $share = if ($r.Seconds -gt 0) { '{0:N0} %' -f (100 * [double]$s.Seconds / $r.Seconds) } else { '' }
                $md.Add("| $($r.Name) | $($s.Step) | $(& $fmt $s.Seconds) | $share | $($s.Status) |")
            }
        }
    }
    $md.Add(''); $md.Add("_Raw data: timing.csv (one row per step, ISO 8601 start/end, seconds). Generated by AZ802Lab Get-LabTimingReport._")
    $mdPath = Join-Path $Path 'timing.md'
    Set-Content -Path $mdPath -Value $md -Encoding UTF8

    $summary = "Total $total ($(if ($run) { $run.Status } else { 'interrupted' }))"
    foreach ($s in $labSteps) { $summary += "`n  {0,-48} {1}" -f $s.Step, (& $fmt $s.Seconds) }
    $phases = @($labSteps | ForEach-Object { [pscustomobject]@{ Step = $_.Step; Duration = (& $fmt $_.Seconds); Status = $_.Status } })
    [pscustomobject]@{ Markdown = $mdPath; Csv = (Join-Path $Path 'timing.csv'); Total = $total; HostShort = $hostShort; Base = $base; Summary = $summary; Phases = $phases }
}

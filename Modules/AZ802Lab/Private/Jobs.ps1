# Parallel VM builds: background job queue and the relay of their output with a [VM] prefix.

function Write-LabJobOutput {
    <#
    Relays new output of a background job once, with a colored "[VM]" prefix and the message's own colors.
    Reads the child job's streams directly (Receive-Job would also echo Write-Host lines a second time, unprefixed).
    Write-Host -NoNewline pieces are joined into one line per job.
    #>
    param([Parameter(Mandatory)]$Job, [string]$PrefixColor = 'Cyan')
    $cj = $Job.ChildJobs | Select-Object -First 1
    if (-not $cj) { return }
    if (-not $script:JobLineBuffer) { $script:JobLineBuffer = @{} }
    if (-not $script:JobLineBuffer.ContainsKey($Job.Name)) { $script:JobLineBuffer[$Job.Name] = New-Object System.Collections.ArrayList }
    $buf = $script:JobLineBuffer[$Job.Name]
    $flush = {
        if (-not $buf.Count) { return }
        if (($buf | ForEach-Object { $_.Text }) -join '' -match '\S') {
            Write-Host "[$($Job.Name)] " -NoNewline -ForegroundColor $PrefixColor
            foreach ($seg in $buf) { Write-Host $seg.Text -NoNewline -ForegroundColor $seg.Color }
            Write-Host ''
        }
        $buf.Clear()
    }
    foreach ($rec in @($cj.Information.ReadAll())) {
        $md = $rec.MessageData
        $isHost = $md -and $md.PSObject.Properties['Message']
        $text = if ($isHost) { [string]$md.Message } else { [string]$md }
        $color = if ($isHost -and $md.ForegroundColor -ne $null -and "$($md.ForegroundColor)" -ne '' -and "$($md.ForegroundColor)" -ne '-1') { "$($md.ForegroundColor)" } else { 'Gray' }
        $lines = $text -split "`r?`n"
        for ($i = 0; $i -lt $lines.Count; $i++) {
            [void]$buf.Add([pscustomobject]@{ Text = $lines[$i]; Color = $color })
            if ($i -lt $lines.Count - 1) { & $flush }
        }
        if (-not ($isHost -and $md.NoNewLine)) { & $flush }
    }
    foreach ($w in @($cj.Warning.ReadAll())) { & $flush; Write-Host "[$($Job.Name)] " -NoNewline -ForegroundColor $PrefixColor; Write-Host "WARNING: $w" -ForegroundColor $script:LabTheme.Warn }
    foreach ($o in @($cj.Output.ReadAll())) { & $flush; Write-Host "[$($Job.Name)] " -NoNewline -ForegroundColor $PrefixColor; Write-Host "$o" }
    foreach ($e in @($cj.Error.ReadAll())) { & $flush; Write-Host "[$($Job.Name)] " -NoNewline -ForegroundColor $PrefixColor; Write-Host "ERROR: $e" -ForegroundColor $script:LabTheme.Bad }
    if ($Job.State -eq 'Failed' -and $cj.JobStateInfo.Reason -and -not $script:JobLineBuffer.ContainsKey("$($Job.Name)#reason")) {
        $script:JobLineBuffer["$($Job.Name)#reason"] = $true
        Write-Host "[$($Job.Name)] " -NoNewline -ForegroundColor $PrefixColor
        Write-Host "FAILED: $($cj.JobStateInfo.Reason.Message)" -ForegroundColor $script:LabTheme.Bad
    }
}

function Invoke-LabJobQueue {
    # Builds the given VMs as background jobs, at most -MaxParallel at a time, relaying their output prefixed with the VM name.
    # Returns one result object per VM (Name, State, Minutes).
    param([Parameter(Mandatory)][string]$LabFile, [Parameter(Mandatory)][string[]]$Name, [int]$MaxParallel = 4)
    $modulePath = Join-Path $script:ModuleRoot 'AZ802Lab.psd1'
    $timingDir = $script:Timing.Directory
    $queue = New-Object System.Collections.Queue
    foreach ($n in $Name) { $queue.Enqueue($n) }
    $running = @(); $results = @()
    $colors = @{}; $k = 0
    foreach ($n in $Name) { $colors[$n] = $script:LabPrefixColors[$k % $script:LabPrefixColors.Count]; $k++ }
    $relay = { param($j) try { Write-LabJobOutput -Job $j -PrefixColor $colors[$j.Name] } catch { Write-Host "[$($j.Name)] $($_.Exception.Message)" -ForegroundColor Red } }
    while ($queue.Count -or $running.Count) {
        while ($queue.Count -and $running.Count -lt $MaxParallel) {
            $n = $queue.Dequeue()
            $running += Start-Job -Name $n -ArgumentList $modulePath, $LabFile, $n, $timingDir -ScriptBlock {
                param($ModulePath, $Lab, $VMName, $TimingDir)
                $ErrorActionPreference = 'Stop'
                $ProgressPreference = 'SilentlyContinue'
                Import-Module $ModulePath -Force
                Invoke-LabVMBuild -Lab $Lab -Name $VMName -TimingDirectory $TimingDir
            }
        }
        foreach ($j in $running) { & $relay $j }
        foreach ($j in @($running | Where-Object { $_.State -notin 'Running', 'NotStarted' })) {
            & $relay $j
            $reason = $j.ChildJobs | Select-Object -First 1 | ForEach-Object { $_.JobStateInfo.Reason } | Where-Object { $_ } | ForEach-Object Message
            $results += [pscustomobject]@{ Name = $j.Name; State = "$($j.State)"; Minutes = [math]::Round(($j.PSEndTime - $j.PSBeginTime).TotalMinutes, 1); Reason = "$reason" }
            Remove-Job -Job $j -Force
        }
        $running = @($running | Where-Object { $_.State -in 'Running', 'NotStarted' })
        Start-Sleep -Seconds 3
    }
    $results
}

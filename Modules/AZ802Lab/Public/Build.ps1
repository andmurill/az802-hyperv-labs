# Whole-lab deployment: waves of parallel VM builds, role finishing steps, lab test, baseline checkpoint.

function Invoke-LabVMBuild {
    <#
    .SYNOPSIS
        Builds ONE lab VM end to end (disk, VM, role, self-test). Used by Start-LabDeployment, in parallel jobs.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [Parameter(Mandatory)][string]$Name, [string]$TimingDirectory)
    $ErrorActionPreference = 'Stop'
    $cfg = Import-LabConfig -Lab $Lab
    if (-not $cfg.VMs.Contains($Name)) { throw "VM $Name is not defined in lab $($cfg.Name)." }
    $vm = $cfg.VMs[$Name]; $d = $vm.Domain
    # timing: this VM is its own scope; every Write-LabStep below opens a new measured step
    $dir = if ($TimingDirectory) { $TimingDirectory } else { $script:Timing.Directory }
    $prev = Set-LabTimingContext -Directory $dir -Lab $cfg.Name -Scope $Name -Phase "Wave $($vm.Wave)" -Auto $true
    try {
        Invoke-LabVMBuildCore -Config $cfg -VM $vm
        Stop-LabTimingStep -Scope $Name
    }
    catch {
        Stop-LabTimingStep -Scope $Name -Status Failed
        if ($dir -and (Get-VM -Name $Name -ErrorAction SilentlyContinue)) {
            $failure = $_
            Write-LabInfo "collecting diagnostics of $Name ..." -Color DarkYellow
            $p = Save-LabVMDiagnostic -Config $cfg -VM $vm -Directory $dir
            Write-LabInfo "diagnostics: $p" -Color DarkYellow
            throw $failure
        }
        throw
    }
    finally { Set-LabTimingContext -Directory $prev.Directory -Lab $prev.Lab -Scope $prev.Scope -Phase $prev.Phase -Auto $prev.Auto | Out-Null }
}

function Get-LabFailedStep {
    # Name of the failed timing step of a VM in a run folder ('' if none was recorded).
    param([Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$Scope)
    $f = Join-Path $Directory (($Scope -replace '[^\w\-]', '_') + '.jsonl')
    if (-not (Test-Path $f)) { return '' }
    $rec = @(Get-Content $f -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object Status -eq 'Failed') | Select-Object -Last 1
    if ($rec) { $rec.Step } else { '' }
}

function Write-LabWaveSummary {
    # Short table after each wave: VM, kind, result, minutes, and the estimated time left (from the last successful deploy).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [datetime]$Started, $Estimate, [int]$Wave)
    $T = $script:LabTheme
    Write-Host ''
    foreach ($r in $Rows) {
        $color = switch ($r.Result) { 'OK' { $T.Good } 'Kept' { $T.Dim } default { $T.Bad } }
        Write-Host ('  {0,-14}{1,-12}' -f $r.Name, $r.Kind) -NoNewline -ForegroundColor $T.Value
        Write-Host ('{0,-8}' -f $r.Result) -NoNewline -ForegroundColor $color
        Write-Host $(if ($null -ne $r.Minutes) { '{0,5:N1} min' -f $r.Minutes } else { '' }) -ForegroundColor $T.Time
    }
    if ($Started) {
        $elapsed = ((Get-Date) - $Started).TotalMinutes
        $line = '  elapsed {0:N0} min' -f $elapsed
        if ($Estimate) {
            $left = 0
            foreach ($k in $Estimate.Phases.Keys) { if (($k -match '^Wave (\d+)$' -and [int]$Matches[1] -gt $Wave) -or $k -eq 'Finish') { $left += $Estimate.Phases[$k] } }
            # only when the last successful deploy had the same phases still to come (an older run of a different shape has none)
            if ($left -ge 30) { $line += ', about {0:N0} min left (last successful deploy)' -f ($left / 60) }
        }
        Write-Host $line -ForegroundColor $T.Dim
    }
}

function Start-LabDeployment {
    <#
    .SYNOPSIS
        Builds a whole lab: VMs wave by wave (parallel inside a wave), cross-forest DNS, DC DNS order, initial-sync cleanup,
        lab test, and one 'baseline' checkpoint on every VM together. Inside a measured run (Start-LabRun) every phase is timed.
    .PARAMETER Rebuild
        Remove an existing deployment of this lab first (timed as its own phase).
    .PARAMETER Resume
        Keep the VMs that exist and pass their self-test, build only the missing ones. A member VM that fails its self-test
        is rebuilt; a DC that fails stops the run (a DC cannot be rebuilt in place without AD metadata cleanup).
    .PARAMETER IncludeOptional
        Also build the VMs marked Optional in Lab.psd1 (for example a Windows 11 client).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [switch]$Rebuild, [switch]$Resume, [switch]$IncludeOptional, [int]$MaxParallel = 0, [switch]$NoCheckpoint)
    $ErrorActionPreference = 'Stop'
    if ($Rebuild -and $Resume) { throw 'Use either -Rebuild or -Resume, not both.' }
    Assert-LabHost
    $started = Get-Date
    $prev = Set-LabTimingContext -Scope 'Lab' -Auto $false          # phases below are timed explicitly
    $runDir = $script:Timing.Directory
    $collectAll = $false
    try {
        if ($Rebuild) {
            Start-LabTimingStep -Step 'Remove previous deployment' -Phase 'Prepare'
            Remove-LabDeployment -Lab $Lab -Confirm:$false
        }
        Start-LabTimingStep -Step 'Preflight' -Phase 'Prepare'
        $cfg = Import-LabConfig -Lab $Lab -CreateNetwork
        $vms = Get-LabVM -Config $cfg -IncludeOptional:$IncludeOptional
        if ($MaxParallel -lt 1) { $MaxParallel = $cfg.MaxParallel }
        $existing = @($vms | Where-Object { Get-VM -Name $_.Name -ErrorAction SilentlyContinue })
        $toBuild = @($vms | Where-Object { $_.Name -notin $existing.Name })

        Write-LabStep "Lab $($cfg.Name): $($cfg.Description)"
        $T = $script:LabTheme
        Write-LabValue 'Network' "$($cfg.Network.SwitchName), gateway $($cfg.Network.Gateway)" -Color $T.Address
        Write-LabValue 'VM files' $cfg.VMPath -Color $T.Address
        Write-LabValue 'Server ISO' "$($cfg.Media.ServerIso)" -Color $T.Address
        if (-not $cfg.Media.ServerIso) { throw "No Server ISO matching the lab's pattern in $($cfg.Media.SearchPaths -join ', ')." }
        if (@($toBuild | Where-Object Os -eq 'Client') -and -not $cfg.Media.ClientIso) { throw "No client ISO found in $($cfg.Media.SearchPaths -join ', ')." }
        $key = Get-LabImageKey -Iso $cfg.Media.ServerIso -ImagePattern $cfg.Media.ServerImage -SizeGB ($vms[0].OsDiskGB)
        if (Test-Path (Join-Path $cfg.Media.CachePath "patched-$key.vhdx")) { Write-LabValue 'Base image' 'patched (fully updated)' -Color $T.Good }
        else { Write-Warning 'No patched base image: VMs start at the ISO patch level (Windows LAPS and other features may be missing). Run Tools\New-PatchedBaseImage.ps1 once.' }
        if ($Resume) { Write-LabValue 'Resume' "keep $($existing.Count) existing VM(s) that pass their self-test, build $($toBuild.Count)" -Color $T.Warn }
        elseif ($existing) { throw "VM(s) $($existing.Name -join ', ') already exist. Run Deploy-Lab.ps1 (removes them first) or Deploy-Lab.ps1 -Resume (keeps healthy ones)." }
        if ($toBuild) {
            $cap = Get-LabMemoryAndDiskCheck -Config $cfg -VMs $toBuild
            Write-LabValue 'VM memory' "$($cap.NeedRamGB) GB for $($toBuild.Count) VM(s) to build, $($cap.FreeRamGB) GB free; up to $MaxParallel built at a time" -Color $(if ($cap.NeedRamGB -le $cap.FreeRamGB) { $T.Value } else { $T.Bad })
            Write-LabValue 'Free space' "$($cap.FreeDiskGB) GB on $($cfg.VMPath.Substring(0, 2)) (about $($cap.NeedDiskGB) GB needed)" -Color $(if ($cap.NeedDiskGB -le $cap.FreeDiskGB) { $T.Good } else { $T.Bad })
            if ($cap.Problems) { throw ("Not enough capacity for this lab:`n" + ($cap.Problems -join "`n")) }
        }
        foreach ($v in $toBuild) {
            if (Test-Connection -ComputerName $v.Ip -Count 1 -Quiet -ErrorAction SilentlyContinue) { throw "IP $($v.Ip) ($($v.Name)) already answers ping. Change Ip in $($cfg.File)." }
        }
        $estimate = Get-LabLastSuccessfulRun -Lab $cfg.Name -Operation 'Deploy'
        if ($estimate) { Write-LabValue 'Last success' ('{0:N0} min ({1:yyyy-MM-dd HH:mm})' -f ($estimate.Seconds / 60), $estimate.Start) -Color $T.Time }
        New-Item -ItemType Directory -Force -Path $cfg.VMPath | Out-Null

        foreach ($w in 1..$cfg.Waves) {
            $wave = @($vms | Where-Object Wave -eq $w)
            if (-not $wave) { continue }
            Write-Host "`n############ Wave ${w}: $(($wave | ForEach-Object Name) -join ', ') ############" -ForegroundColor Magenta
            Start-LabTimingStep -Step "Wave ${w}: $(($wave | ForEach-Object Name) -join ', ')" -Phase "Wave $w"
            $rows = @(); $names = @()
            foreach ($v in $wave) {
                if ($v.Name -notin $existing.Name) { $names += $v.Name; continue }
                # -Resume: an existing VM is kept only if it passes its self-test now
                Write-LabStep "Checking existing $($v.Name)"
                $cred = Get-LabVMCredential -Config $cfg -VM $v -Refresh
                $ok = $false
                if ($cred) {
                    try { $r = Test-LabVMHealth -Config $cfg -VM $v -Credential $cred -DcDiagMinutes 3; Write-LabResult -Results $r -Stage $v.Name; $ok = $true } catch { }
                }
                if ($ok) { $rows += [pscustomobject]@{ Name = $v.Name; Kind = $v.Kind; Result = 'Kept'; Minutes = $null }; continue }
                if ((Get-LabRole -Role $v.Role).RebuildInPlace) {
                    Write-LabInfo "$($v.Name) fails its self-test: rebuilding it" -Color $T.Warn
                    Remove-LabVMInstance -Config $cfg -VM $v
                    $names += $v.Name
                }
                else {
                    if ($runDir) { Save-LabVMDiagnostic -Config $cfg -VM $v -Directory $runDir | Out-Null }
                    throw ("$($v.Name) ($($v.Kind)) exists but fails its self-test, and its role cannot be rebuilt in place (a domain " +
                           "controller would leave AD metadata behind): fix it (see the FAIL lines and diag\$($v.Name).txt) and run -Resume again, or run a full deploy.")
                }
            }
            if ($names.Count -eq 1) {
                $t0 = Get-Date
                try { Invoke-LabVMBuild -Lab $cfg.File -Name $names[0]; $res = @([pscustomobject]@{ Name = $names[0]; State = 'Completed'; Minutes = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1); Reason = '' }) }
                catch { $res = @([pscustomobject]@{ Name = $names[0]; State = 'Failed'; Minutes = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1); Reason = $_.Exception.Message }) }
            }
            elseif ($names.Count) { $res = @(Invoke-LabJobQueue -LabFile $cfg.File -Name $names -MaxParallel $MaxParallel) }
            else { $res = @() }
            foreach ($x in $res) { $rows += [pscustomobject]@{ Name = $x.Name; Kind = $cfg.VMs[$x.Name].Kind; Result = $(if ($x.State -eq 'Completed') { 'OK' } else { 'FAILED' }); Minutes = $x.Minutes } }
            Write-LabWaveSummary -Rows $rows -Started $started -Estimate $estimate -Wave $w
            $failed = @($res | Where-Object State -ne 'Completed')
            if ($failed) {
                $lines = foreach ($f in $failed) {
                    $step = if ($runDir) { Get-LabFailedStep -Directory $runDir -Scope $f.Name } else { '' }
                    "$($f.Name)$(if ($step) { " at step '$step'" }): $(if ($f.Reason) { $f.Reason } else { 'see the lines above prefixed with the VM name' })"
                }
                throw ("Wave $w failed. No checkpoint was taken.`n" + ($lines -join "`n"))
            }
        }

        Write-Host "`n############ Finishing ############" -ForegroundColor Magenta
        $collectAll = $true            # from here on a failure is not tied to one VM: collect diagnostics of every VM
        # lab-level steps of each role plug-in that has VMs in this lab (ADDS: DNS between forests, DC DNS order, initial sync)
        foreach ($role in @(Get-LabRole -All | Where-Object { $_.Finish })) {
            if (@($vms | Where-Object { $_.Role -in $role.Handles })) { & $role.Finish -Config $cfg }
        }
        Start-LabTimingStep -Step 'Lab test' -Phase 'Finish'
        if (-not (Test-LabDeployment -Lab $cfg.File -DcDiagMinutes 10)) { throw 'The lab test failed (FAIL lines above). No checkpoint was taken.' }
        if (-not $NoCheckpoint) {
            Start-LabTimingStep -Step "Checkpoint 'baseline'" -Phase 'Finish'
            Save-LabCheckpoint -Lab $cfg.File -Name 'baseline'
        }
        Stop-LabTimingStep -Scope 'Lab'
    }
    catch {
        $failure = $_
        Stop-LabTimingStep -Scope 'Lab' -Status Failed
        if ($collectAll -and $runDir -and $cfg) {
            Write-LabInfo 'collecting diagnostics of every lab VM ...' -Color DarkYellow
            foreach ($v in @(Get-LabVM -Config $cfg -IncludeOptional | Where-Object { Get-VM -Name $_.Name -ErrorAction SilentlyContinue })) {
                Save-LabVMDiagnostic -Config $cfg -VM $v -Directory $runDir | Out-Null
            }
        }
        throw $failure
    }
    finally { Set-LabTimingContext -Scope $prev.Scope -Auto $prev.Auto | Out-Null }

    Write-Host ("`nLab {0} ready in {1:N1} min." -f $cfg.Name, ((Get-Date) - $started).TotalMinutes) -ForegroundColor Green
    Write-LabVMTable -Config $cfg
    Write-LabValue 'Sign in' "<NETBIOS>\Administrator / $($cfg.Password)" -Color $script:LabTheme.Address
    Write-LabValue 'Exercises' (Join-Path $cfg.LabDir 'README.md') -Color $script:LabTheme.Address
}

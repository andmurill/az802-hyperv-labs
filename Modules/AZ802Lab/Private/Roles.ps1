# Role plug-ins. Each folder under Roles\ registers one plug-in at module load with Register-LabRole: which Lab.psd1 'Role'
# values it builds and how (install, self-test, diagnostics, readiness after a start, lab-level finishing steps and checks).
# The core (VM life cycle, waves, timing, checkpoints) never needs to know what a role does: a new kind of server for a new
# lab is a new folder, for example Roles\FileServer\FileServer.ps1 + Roles\FileServer\Guest\*.ps1.
#
# Contract (script blocks are bound to this module, so they can call its private functions):
#   -Install  param($Config, $VM, $LocalCredential)        after first boot; returns the credential that works afterwards
#   -Test     param($Config, $VM, $Credential, $DcDiagMinutes)  returns an ordered dictionary check => bool
#   -Collect  param($Config, $VM, $Credential)             optional; returns extra diagnostics text for diag\<VM>.txt
#   -Ready    guest condition after a start (Reset-Lab)   optional; truthy = the role is up
#   -Finish   param($Config)                               optional; lab-level steps after all waves (Finishing phase)
#   -LabTest  param($Config)                               optional; lab-level checks, ordered dictionary check => bool
#   -StartOrder      Reset-Lab starts lower numbers first, all VMs of one number together (ADDS 10, Member 90)
#   -CheckpointType  Hyper-V checkpoint type of its VMs (ADDS: ProductionOnly)
#   -RebuildInPlace  Deploy-Lab -Resume may delete and rebuild a VM of this role that fails its self-test

$script:LabRoles = [ordered]@{}

function Register-LabRole {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$Handles,
        [Parameter(Mandatory)][scriptblock]$Install,
        [Parameter(Mandatory)][scriptblock]$Test,
        [scriptblock]$Collect, [scriptblock]$Ready, [scriptblock]$Finish, [scriptblock]$LabTest,
        [string]$Description = '', [int]$StartOrder = 50,
        [ValidateSet('Production', 'ProductionOnly', 'Standard')][string]$CheckpointType = 'Production',
        [switch]$RebuildInPlace
    )
    foreach ($h in $Handles) {
        $other = $script:LabRoles.Values | Where-Object { $_.Name -ne $Name -and $h -in $_.Handles }
        if ($other) { throw "Role '$h' is handled by two plug-ins: $($other.Name) and $Name." }
    }
    $script:LabRoles[$Name] = [pscustomobject]@{
        Name = $Name; Handles = @($Handles); Description = $(if ($Description) { $Description } else { $Name })
        Install = $Install; Test = $Test; Collect = $Collect; Ready = $Ready; Finish = $Finish; LabTest = $LabTest
        StartOrder = $StartOrder; CheckpointType = $CheckpointType; RebuildInPlace = [bool]$RebuildInPlace
    }
}

function Get-LabRole {
    # The plug-in that handles a Lab.psd1 'Role' value; -All = every registered plug-in; -Names = every Role value handled.
    [CmdletBinding(DefaultParameterSetName = 'One')]
    param([Parameter(Mandatory, ParameterSetName = 'One', Position = 0)][string]$Role,
          [Parameter(Mandatory, ParameterSetName = 'All')][switch]$All,
          [Parameter(Mandatory, ParameterSetName = 'Names')][switch]$Names)
    if ($All) { return @($script:LabRoles.Values) }
    if ($Names) { return @($script:LabRoles.Values | ForEach-Object { $_.Handles }) }
    foreach ($p in $script:LabRoles.Values) { if ($Role -in $p.Handles) { return $p } }
    throw "No role plug-in handles Role '$Role'. Known roles: $((@($script:LabRoles.Values | ForEach-Object { $_.Handles })) -join ', ')."
}

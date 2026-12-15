function Import-LabConfig {
    <#
    .SYNOPSIS
        Loads Labs\<Lab>\Lab.psd1, validates it and resolves everything the engine needs (IPs, domain roles, build order).
    .PARAMETER Lab
        Lab name (folder under Labs\) or the path of a Lab.psd1.
    .PARAMETER CreateNetwork
        Create the internal switch + NAT if it does not exist (only the orchestrator does this; parallel jobs never do).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Lab, [switch]$CreateNetwork)

    $file = if (Test-Path $Lab -PathType Leaf) { (Resolve-Path $Lab).Path }
            elseif (Test-Path (Join-Path $Lab 'Lab.psd1')) { (Resolve-Path (Join-Path $Lab 'Lab.psd1')).Path }
            else { Join-Path $script:RepoRoot "Labs\$Lab\Lab.psd1" }
    if (-not (Test-Path $file)) {
        $known = (Get-ChildItem (Join-Path $script:RepoRoot 'Labs') -Directory -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', '
        throw "Lab '$Lab' not found ($file). Labs: $known"
    }
    $raw = Import-PowerShellDataFile -Path $file
    foreach ($k in 'Name', 'Network', 'Media', 'Domains', 'VMs') { if (-not $raw.ContainsKey($k)) { throw "$file is missing '$k'." } }

    $def = @{ OsDiskGB = 100; MemoryGB = 3; ProcessorCount = 2; TimeZone = 'UTC'; Password = 'M!crosoft'; ClientLocalAdmin = 'labadmin'; MaxParallel = 4
              TimeServers = 'time.windows.com,0x8' }      # NTP peers of each forest root PDC (w32tm /manualpeerlist syntax)
    if ($raw.Defaults) { foreach ($k in $raw.Defaults.Keys) { $def[$k] = $raw.Defaults[$k] } }

    $netCfg = $raw.Network
    $hostIp = if ($netCfg.HostIp) { $netCfg.HostIp } else { '192.168.100.1' }
    $prefix = if ($netCfg.PrefixLength) { [int]$netCfg.PrefixLength } else { 24 }
    try { $net = Initialize-LabNetwork -SwitchName $netCfg.SwitchName -HostIp $hostIp -PrefixLength $prefix -NoCreate:(-not $CreateNetwork) }
    catch {
        if ($CreateNetwork) { throw }
        # switch not there yet (fresh host): resolve from the config so Remove/Test still work; deployment creates it
        $net = [pscustomobject]@{ SwitchName = $netCfg.SwitchName; Gateway = $hostIp; Subnet = (($hostIp -split '\.')[0..2] -join '.'); PrefixLength = $prefix }
    }

    $labDir = Split-Path $file -Parent
    $vmPath = if ($raw.VMPath) { $raw.VMPath } else { Join-Path $script:RepoRoot "VMs\$($raw.Name)" }
    $media = $raw.Media
    $cache = if ($media.CachePath) { $media.CachePath } else { Join-Path $script:RepoRoot 'Cache' }

    # ---- domains
    $domains = [ordered]@{}
    foreach ($d in $raw.Domains) {
        if (-not $d.Name -or -not $d.NetBios) { throw 'Every domain needs Name and NetBios.' }
        if ($d.NetBios.Length -gt 15) { throw "NetBIOS name $($d.NetBios) is longer than 15 characters." }
        $parent = if ($d.Parent) { $d.Parent } else { $null }
        if ($parent -and -not $d.Name.EndsWith(".$parent")) { throw "Child domain $($d.Name) must end with .$parent." }
        $domains[$d.Name] = [pscustomobject]@{
            Name = $d.Name; NetBios = $d.NetBios; Parent = $parent; ParentNetBios = $null
            Label = $(if ($parent) { $d.Name.Substring(0, $d.Name.Length - $parent.Length - 1) } else { $null })
            ForestRoot = $null; Creator = $null; CreatorIp = $null; WritableDcIps = @(); Dcs = @()
            ForestMode = $d.ForestMode; DomainMode = $d.DomainMode
            Sites = @($d.Sites); SiteLinks = @($d.SiteLinks); OUs = @($d.OUs); Users = @($d.Users); Groups = @($d.Groups)
            Forwarders = @($d.Forwarders); ConditionalForwarders = @($d.ConditionalForwarders); ComputerOU = $d.ComputerOU
        }
    }
    foreach ($d in $domains.Values) {
        if ($d.Parent) {
            if (-not $domains.Contains($d.Parent)) { throw "Domain $($d.Name): parent $($d.Parent) is not defined." }
            $d.ParentNetBios = $domains[$d.Parent].NetBios
        }
        $root = $d; while ($root.Parent) { $root = $domains[$root.Parent] }
        $d.ForestRoot = $root.Name
        if ($d.Parent -and $d.Sites.Count -and $d.Sites[0]) { throw "Domain $($d.Name): sites are forest-wide, define them on $($d.ForestRoot)." }
    }

    # ---- VMs
    $vms = [ordered]@{}; $ips = @{}
    foreach ($v in $raw.VMs) {
        if (-not $v.Name) { throw 'Every VM needs a Name.' }
        if ($v.Name.Length -gt 15) { throw "VM/computer name $($v.Name) is longer than 15 characters." }
        if ($vms.Contains($v.Name)) { throw "VM $($v.Name) is defined twice." }
        $knownRoles = Get-LabRole -Names
        if ($v.Role -notin $knownRoles) { throw "VM $($v.Name): Role must be one of $($knownRoles -join ', ') (role plug-ins in Modules\AZ802Lab\Roles)." }
        $octet = [int]$v.Ip
        if ($octet -lt 2 -or $octet -gt 254) { throw "VM $($v.Name): Ip must be the last octet (2-254)." }
        if ($ips.ContainsKey($octet)) { throw "VMs $($ips[$octet]) and $($v.Name) use the same IP .$octet." }
        $ips[$octet] = $v.Name
        if (-not $domains.Contains($v.Domain)) { throw "VM $($v.Name): domain '$($v.Domain)' is not defined." }
        $d = $domains[$v.Domain]
        $os = if ($v.Os) { $v.Os } else { 'Server' }
        if ($os -notin 'Server', 'Client') { throw "VM $($v.Name): Os must be Server or Client." }
        $kind = switch ($v.Role) {
            'DC'     { if (-not $d.Creator) { if ($d.Parent) { 'ChildRoot' } else { 'ForestRoot' } } else { 'Replica' } }
            'RODC'   { 'Rodc' }
            default  { $v.Role }          # Member and any non-AD role plug-in: the kind is the role
        }
        if ($v.Role -in 'DC', 'RODC' -and $os -ne 'Server') { throw "VM $($v.Name): a domain controller must be a Server." }
        if ($kind -eq 'Rodc' -and -not $v.Site) { throw "VM $($v.Name): an RODC needs a Site." }
        $ip = "$($net.Subnet).$octet"
        if ($kind -in 'ForestRoot', 'ChildRoot') { $d.Creator = $v.Name; $d.CreatorIp = $ip }
        if ($v.Role -in 'DC', 'RODC') { $d.Dcs += $v.Name }
        if ($v.Role -eq 'DC') { $d.WritableDcIps += $ip }
        $vms[$v.Name] = [pscustomobject]@{
            Name = $v.Name; Role = $v.Role; Kind = $kind; Os = $os; Domain = $d; Ip = $ip; Octet = $octet
            Site = $v.Site; DelegatedAdmin = $v.DelegatedAdmin
            MemoryGB = $(if ($v.MemoryGB) { [int]$v.MemoryGB } else { [int]$def.MemoryGB })
            ProcessorCount = $(if ($v.ProcessorCount) { [int]$v.ProcessorCount } else { [int]$def.ProcessorCount })
            OsDiskGB = [int]$def.OsDiskGB
            Tpm = [bool]$v.Tpm; NestedVirtualization = [bool]$v.NestedVirtualization
            Features = @($v.Features | Where-Object { $_ }); DataDisks = @($v.DataDisks | Where-Object { $_ })
            Optional = [bool]$v.Optional
            LocalAdmin = $(if ($os -eq 'Client') { $def.ClientLocalAdmin } else { $null })
            DependsOn = @(); Wave = 0
        }
    }
    foreach ($d in $domains.Values) {
        if (-not $d.Creator) { throw "Domain $($d.Name) has no DC (Role = 'DC') in VMs." }
        $d.WritableDcIps = @($d.CreatorIp) + @($d.WritableDcIps | Where-Object { $_ -ne $d.CreatorIp })   # first DC first
    }
    foreach ($v in $vms.Values) {
        $v.DependsOn = @(switch ($v.Kind) {
            'ForestRoot' { }
            'ChildRoot'  { $domains[$v.Domain.Parent].Creator }
            default      { $v.Domain.Creator }
        })
    }
    foreach ($v in $raw.VMs) { if ($v.DependsOn) { $vms[$v.Name].DependsOn += @($v.DependsOn) } }
    # waves: a VM builds once everything it depends on is built
    $assigned = 0; $wave = 0
    while ($assigned -lt $vms.Count) {
        $wave++; $now = @()
        foreach ($v in $vms.Values) {
            if ($v.Wave) { continue }
            $ready = $true
            foreach ($dep in $v.DependsOn) {
                if (-not $vms.Contains($dep)) { throw "VM $($v.Name) depends on unknown VM $dep." }
                if (-not $vms[$dep].Wave -or $vms[$dep].Wave -ge $wave) { $ready = $false }
            }
            if ($ready) { $now += $v }
        }
        if (-not $now) { throw 'The VM dependencies contain a cycle.' }
        foreach ($v in $now) { $v.Wave = $wave; $assigned++ }
    }

    # ---- media
    $isoPaths = @($media.IsoPaths | Where-Object { $_ -and (Test-Path $_) })
    $findIso = {
        param($pattern)
        foreach ($p in $isoPaths) { $f = Get-ChildItem $p -Filter $pattern -ErrorAction SilentlyContinue | Select-Object -First 1; if ($f) { return $f.FullName } }
        $null
    }

    [pscustomobject]@{
        Name        = $raw.Name
        Description = $raw.Description
        File        = $file
        LabDir      = $labDir
        VMPath      = $vmPath
        Password    = $def.Password
        TimeZone    = $def.TimeZone
        MaxParallel = [int]$def.MaxParallel
        TimeServers = [string]$def.TimeServers
        Network     = $net
        Media       = [pscustomobject]@{
            CachePath   = $cache
            ServerIso   = (& $findIso $media.Server.IsoPattern)
            ServerImage = $media.Server.Image
            ClientIso   = $(if ($media.Client) { & $findIso $media.Client.IsoPattern })
            ClientImage = $(if ($media.Client) { $media.Client.Image })
            SearchPaths = @($media.IsoPaths)
        }
        Domains     = $domains
        VMs         = $vms
        Waves       = $wave
    }
}

function Get-LabVM {
    # VMs of a lab in build order (forest roots first). -IncludeOptional adds the optional ones.
    param([Parameter(Mandatory)]$Config, [switch]$IncludeOptional)
    @($Config.VMs.Values | Where-Object { $IncludeOptional -or -not $_.Optional } | Sort-Object Wave, Octet)
}

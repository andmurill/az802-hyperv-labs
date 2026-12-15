# Host networking: one internal switch with a host vNIC and a NAT, shared by every lab (each lab uses its own IP block).

function Initialize-LabNetwork {
    <#
    Returns @{ SwitchName; Gateway; Subnet ('a.b.c'); PrefixLength }.
    An existing switch is used as it is (its host vNIC IP becomes the gateway). A missing one is created with -HostIp/-PrefixLength
    and a NAT, unless -NoCreate.
    #>
    param(
        [Parameter(Mandatory)][string]$SwitchName,
        [string]$HostIp = '192.168.100.1',
        [int]$PrefixLength = 24,
        [switch]$NoCreate
    )
    if ($PrefixLength -ne 24) { throw 'Only /24 lab networks are supported (VM addresses are <subnet>.<octet>).' }
    if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
        if ($NoCreate) { throw "Hyper-V switch $SwitchName not found." }
        Write-LabStep "Creating internal switch $SwitchName ($HostIp/$PrefixLength) with NAT"
        New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null
        New-NetIPAddress -InterfaceAlias "vEthernet ($SwitchName)" -IPAddress $HostIp -PrefixLength $PrefixLength | Out-Null
        $prefix = (($HostIp -split '\.')[0..2] -join '.') + ".0/$PrefixLength"
        if (-not (Get-NetNat -ErrorAction SilentlyContinue | Where-Object InternalIPInterfaceAddressPrefix -eq $prefix)) {
            New-NetNat -Name "$SwitchName-NAT" -InternalIPInterfaceAddressPrefix $prefix | Out-Null
        }
    }
    $ip = Get-NetIPAddress -InterfaceAlias "vEthernet ($SwitchName)" -AddressFamily IPv4 -ErrorAction SilentlyContinue |
          Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
    if (-not $ip) { throw "vEthernet ($SwitchName) has no IPv4 address. Give it one (for example $HostIp/$PrefixLength) and a NAT." }
    [pscustomobject]@{
        SwitchName   = $SwitchName
        Gateway      = $ip.IPAddress
        Subnet       = ($ip.IPAddress -split '\.')[0..2] -join '.'
        PrefixLength = $ip.PrefixLength
    }
}

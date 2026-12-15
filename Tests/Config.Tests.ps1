#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
Config tests: Import-LabConfig on the real AD lab and on small generated labs. No VMs, no Hyper-V changes; runs in seconds.
    Invoke-Pester .\Tests -Output Detailed
#>

BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'Modules\AZ802Lab\AZ802Lab.psd1') -Force

    # writes a minimal Lab.psd1 to TestDrive; -Domains / -VMs replace the default content of those arrays
    function New-TestLab {
        param(
            [string]$Domains = "@{ Name = 'test.local'; NetBios = 'TEST' }",
            [string]$VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }",
            [string]$Extra = ''
        )
        $path = Join-Path $TestDrive ("Lab{0}.psd1" -f ([guid]::NewGuid().ToString('N').Substring(0, 8)))
        @"
@{
    Name = 'TEST'
    $Extra
    Network = @{ SwitchName = 'vSwitch-NAT'; HostIp = '192.168.100.1'; PrefixLength = 24 }
    Media   = @{ IsoPaths = @('$TestDrive'); CachePath = '$TestDrive'; Server = @{ IsoPattern = '*.iso'; Image = '*' } }
    Domains = @(
        $Domains
    )
    VMs = @(
        $VMs
    )
}
"@ | Set-Content -Path $path -Encoding UTF8
        $path
    }
}

Describe 'Import-LabConfig - the AD lab' {
    BeforeAll { $cfg = Import-LabConfig -Lab AD }

    It 'defines 7 VMs in 3 waves' {
        $cfg.VMs.Count | Should -Be 7
        $cfg.Waves | Should -Be 3
    }

    It 'gives every DC its kind' {
        $cfg.VMs['ADLAB-DC01'].Kind   | Should -Be 'ForestRoot'
        $cfg.VMs['PARTNER-DC01'].Kind | Should -Be 'ForestRoot'
        $cfg.VMs['EMEA-DC01'].Kind    | Should -Be 'ChildRoot'
        $cfg.VMs['ADLAB-DC02'].Kind   | Should -Be 'Replica'
        $cfg.VMs['ADLAB-RODC01'].Kind | Should -Be 'Rodc'
        $cfg.VMs['ADLAB-SRV01'].Kind  | Should -Be 'Member'
    }

    It 'builds forest roots first, then the child domain and DC02, then the RODC after EMEA-DC01' {
        $cfg.VMs['ADLAB-DC01'].Wave   | Should -Be 1
        $cfg.VMs['PARTNER-DC01'].Wave | Should -Be 1
        $cfg.VMs['EMEA-DC01'].Wave    | Should -Be 2
        $cfg.VMs['ADLAB-DC02'].Wave   | Should -Be 2
        $cfg.VMs['ADLAB-RODC01'].Wave | Should -Be 3
    }

    It 'makes a child domain depend on the first DC of its parent' {
        $cfg.VMs['EMEA-DC01'].DependsOn | Should -Contain 'ADLAB-DC01'
    }

    It 'lists the first DC of a domain first among its writable DC IPs' {
        $cfg.Domains['adlab.local'].WritableDcIps[0] | Should -Be $cfg.VMs['ADLAB-DC01'].Ip
        $cfg.Domains['adlab.local'].WritableDcIps    | Should -Contain $cfg.VMs['ADLAB-DC02'].Ip
    }

    It 'keeps the optional client out of the default VM list' {
        (Get-LabVM -Config $cfg).Name                  | Should -Not -Contain 'ADLAB-CL01'
        (Get-LabVM -Config $cfg -IncludeOptional).Name | Should -Contain 'ADLAB-CL01'
    }

    It 'resolves VM IPs inside the lab subnet' {
        $cfg.VMs['ADLAB-DC01'].Ip | Should -Be '192.168.100.110'
    }
}

Describe 'Import-LabConfig - generated labs' {
    It 'loads a one-DC lab' {
        $cfg = Import-LabConfig -Lab (New-TestLab)
        $cfg.VMs['TEST-DC01'].Kind | Should -Be 'ForestRoot'
        $cfg.Waves | Should -Be 1
    }

    It 'puts a member in the wave after its domain''s first DC' {
        $cfg = Import-LabConfig -Lab (New-TestLab -VMs @"
@{ Name = 'TEST-DC01';  Role = 'DC';     Domain = 'test.local'; Ip = 10 }
        @{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'test.local'; Ip = 20 }
"@)
        $cfg.VMs['TEST-SRV01'].Wave | Should -Be 2
    }

    It 'honours an explicit DependsOn' {
        $cfg = Import-LabConfig -Lab (New-TestLab -VMs @"
@{ Name = 'TEST-DC01';  Role = 'DC';     Domain = 'test.local'; Ip = 10 }
        @{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'test.local'; Ip = 20 }
        @{ Name = 'TEST-SRV02'; Role = 'Member'; Domain = 'test.local'; Ip = 21; DependsOn = 'TEST-SRV01' }
"@)
        $cfg.VMs['TEST-SRV02'].Wave | Should -Be 3
    }

    It 'applies Defaults (MemoryGB, TimeServers)' {
        $cfg = Import-LabConfig -Lab (New-TestLab -Extra "Defaults = @{ MemoryGB = 6; TimeServers = 'pool.ntp.org,0x8' }")
        $cfg.VMs['TEST-DC01'].MemoryGB | Should -Be 6
        $cfg.TimeServers | Should -Be 'pool.ntp.org,0x8'
    }
}

Describe 'Import-LabConfig - validation' {
    It 'rejects <Case>' -ForEach @(
        @{ Case = 'a duplicate VM name'; Message = '*defined twice*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-DC01'; Role = 'Member'; Domain = 'test.local'; Ip = 11 }" }
        @{ Case = 'a duplicate IP'; Message = '*same IP*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'test.local'; Ip = 10 }" }
        @{ Case = 'an unknown role'; Message = '*Role must be one of*DC*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-X01'; Role = 'Toaster'; Domain = 'test.local'; Ip = 11 }" }
        @{ Case = 'a DependsOn on an unknown VM'; Message = '*unknown VM*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'test.local'; Ip = 11; DependsOn = 'NOPE' }" }
        @{ Case = 'a dependency cycle'; Message = '*cycle*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-A'; Role = 'Member'; Domain = 'test.local'; Ip = 11; DependsOn = 'TEST-B' }`n@{ Name = 'TEST-B'; Role = 'Member'; Domain = 'test.local'; Ip = 12; DependsOn = 'TEST-A' }" }
        @{ Case = 'a computer name over 15 characters'; Message = '*longer than 15*'
           VMs = "@{ Name = 'TEST-DC01-TOO-LONG'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }" }
        @{ Case = 'an IP outside 2-254'; Message = '*last octet*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 255 }" }
        @{ Case = 'a VM in an unknown domain'; Message = '*is not defined*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'other.local'; Ip = 11 }" }
        @{ Case = 'an RODC without a site'; Message = '*needs a Site*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'TEST-RODC01'; Role = 'RODC'; Domain = 'test.local'; Ip = 11 }" }
        @{ Case = 'a DC on a client OS'; Message = '*must be a Server*'
           VMs = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10; Os = 'Client' }" }
        @{ Case = 'a domain without a DC'; Message = '*has no DC*'
           VMs = "@{ Name = 'TEST-SRV01'; Role = 'Member'; Domain = 'test.local'; Ip = 11 }" }
    ) {
        { Import-LabConfig -Lab (New-TestLab -VMs $VMs) } | Should -Throw -ExpectedMessage $Message
    }

    It 'rejects a NetBIOS name over 15 characters' {
        { Import-LabConfig -Lab (New-TestLab -Domains "@{ Name = 'test.local'; NetBios = 'TESTDOMAINTOOLONG' }") } | Should -Throw -ExpectedMessage '*longer than 15*'
    }

    It 'rejects a child domain whose name does not end with its parent' {
        $domains = "@{ Name = 'test.local'; NetBios = 'TEST' }`n@{ Name = 'emea.other.local'; NetBios = 'EMEA'; Parent = 'test.local' }"
        $vms = "@{ Name = 'TEST-DC01'; Role = 'DC'; Domain = 'test.local'; Ip = 10 }`n@{ Name = 'EMEA-DC01'; Role = 'DC'; Domain = 'emea.other.local'; Ip = 11 }"
        { Import-LabConfig -Lab (New-TestLab -Domains $domains -VMs $vms) } | Should -Throw -ExpectedMessage '*must end with*'
    }

    It 'rejects a lab without VMs' {
        $path = Join-Path $TestDrive 'NoVms.psd1'
        "@{ Name = 'X'; Network = @{ SwitchName = 'vSwitch-NAT' }; Media = @{}; Domains = @() }" | Set-Content $path
        { Import-LabConfig -Lab $path } | Should -Throw -ExpectedMessage "*missing 'VMs'*"
    }
}

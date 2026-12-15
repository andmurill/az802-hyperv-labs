@{
    # AZ-802 lab: Active Directory Domain Services (two forests, a child domain, two sites, an RODC, a member server)
    Name        = 'AD'
    Description = 'AZ-802 AD DS: forest + child domain + second forest, sites HQ/Branch, RODC, member server'

    Network = @{
        SwitchName   = 'vSwitch-NAT'        # internal switch shared by all labs; created with HostIp + NAT if missing
        HostIp       = '192.168.100.1'
        PrefixLength = 24
    }

    Media = @{
        IsoPaths  = @('X:\ISO', 'C:\LAB\ISO')                                 # first match wins
        CachePath = 'C:\LAB\ISO\cache'                                       # base images; must be on a fast internal disk
        Server    = @{ IsoPattern = '*20348*SERVER*.iso'; Image = '*Standard*Desktop Experience*' }   # Windows Server 2022
        Client    = @{ IsoPattern = '*WIN*11*.iso';       Image = '*Enterprise*' }                    # only for optional clients
    }

    Defaults = @{
        Password       = 'M!crosoft'        # lab only: every local admin, domain admin, DSRM and test user
        TimeZone       = 'Central America Standard Time'
        OsDiskGB       = 100                # dynamic; keep it stable so the cached/patched base image is reused
        MemoryGB       = 3
        ProcessorCount = 2
        MaxParallel    = 4                  # VMs built at the same time inside one wave
    }

    # IP block of this lab: .110 - .139. VM names = <domain>-<role><nn> (ADLAB-DC01, EMEA-DC01, PARTNER-DC01...);
    # every lab in the repo uses its own IP block and its own domain names, so VM names never collide.
    Domains = @(
        @{
            Name = 'adlab.local'; NetBios = 'ADLAB'
            Forwarders = @('1.1.1.1', '8.8.8.8')
            ConditionalForwarders = @('adpartner.local')
            Sites = @(
                @{ Name = 'HQ';     Subnets = @('0/25');   ReplaceDefault = $true }     # renames Default-First-Site-Name
                @{ Name = 'Branch'; Subnets = @('128/26') }
            )
            SiteLinks = @( @{ Name = 'HQ-Branch'; Sites = @('HQ', 'Branch'); Cost = 100; IntervalMinutes = 15 } )
            OUs = @('LabUsers', 'LabComputers', 'Branch')
            ComputerOU = 'LabComputers'
            Users = @(
                @{ Name = 'tuser';       OU = 'LabUsers' }
                @{ Name = 'tuser2';      OU = 'LabUsers' }
                @{ Name = 'tadmin';      OU = 'LabUsers' }
                @{ Name = 'branchuser1'; OU = 'Branch' }
                @{ Name = 'branchuser2'; OU = 'Branch' }
            )
            Groups = @(
                @{ Name = 'LabAdmins';    OU = 'LabUsers'; Members = @('tadmin') }
                @{ Name = 'BranchUsers';  OU = 'Branch';   Members = @('branchuser1', 'branchuser2') }
                @{ Name = 'BranchAdmins'; OU = 'Branch' }
            )
        }
        @{
            Name = 'emea.adlab.local'; NetBios = 'EMEA'; Parent = 'adlab.local'
            Forwarders = @('1.1.1.1', '8.8.8.8')
            OUs = @('EmeaUsers')
            Users = @( @{ Name = 'emeauser1'; OU = 'EmeaUsers' }, @{ Name = 'emeauser2'; OU = 'EmeaUsers' } )
            Groups = @( @{ Name = 'EMEA-Sales'; OU = 'EmeaUsers'; Members = @('emeauser1', 'emeauser2') } )
        }
        @{
            Name = 'adpartner.local'; NetBios = 'ADPARTNER'
            Forwarders = @('1.1.1.1', '8.8.8.8')
            ConditionalForwarders = @('adlab.local')      # DNS only: building the forest trust is an exercise
            OUs = @('PartnerUsers')
            Users = @( @{ Name = 'puser1'; OU = 'PartnerUsers' }, @{ Name = 'puser2'; OU = 'PartnerUsers' } )
            Groups = @( @{ Name = 'Partner-Consultants'; OU = 'PartnerUsers'; Members = @('puser1', 'puser2') } )
        }
    )

    # Role: DC (the first DC of a domain creates it), RODC, Member.  Ip = last octet on the lab switch.
    # Build order is worked out from the domains: forest roots, then everything that needs them.
    VMs = @(
        @{ Name = 'ADLAB-DC01';   Role = 'DC';     Domain = 'adlab.local';      Ip = 110; Site = 'HQ'; MemoryGB = 4 }
        # ADLAB-DC02 builds in wave 2, next to EMEA-DC01: the child zone loss that once made it wait was the child DC's
        # loopback-first DNS order (fixed in Install-LabDomainController). If a deploy shows DC02's GC or EMEA's zone failing
        # again, put DependsOn = 'EMEA-DC01' back. ADLAB-RODC01 still waits for the child domain (wave 3).
        @{ Name = 'ADLAB-DC02';   Role = 'DC';     Domain = 'adlab.local';      Ip = 111; Site = 'HQ' }
        @{ Name = 'EMEA-DC01';    Role = 'DC';     Domain = 'emea.adlab.local'; Ip = 112; Site = 'HQ' }
        @{ Name = 'PARTNER-DC01'; Role = 'DC';     Domain = 'adpartner.local';  Ip = 115 }
        @{ Name = 'ADLAB-SRV01';  Role = 'Member'; Domain = 'adlab.local';      Ip = 120; MemoryGB = 4
           Tpm = $true; NestedVirtualization = $true                            # VBS / Credential Guard inside the guest
           Features = @('RSAT-AD-Tools', 'RSAT-DNS-Server', 'GPMC', 'RSAT-DFS-Mgmt-Con') }
        @{ Name = 'ADLAB-CL01';   Role = 'Member'; Domain = 'adlab.local';      Ip = 121; MemoryGB = 4; Os = 'Client'; Tpm = $true; Optional = $true }
        @{ Name = 'ADLAB-RODC01'; Role = 'RODC';   Domain = 'adlab.local';      Ip = 130; Site = 'Branch'; DelegatedAdmin = 'BranchAdmins'; DependsOn = 'EMEA-DC01' }
    )
}

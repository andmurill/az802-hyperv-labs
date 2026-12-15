#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
<#
Role plug-in tests: registration and the contract every plug-in must meet. No VMs needed.
    Invoke-Pester .\Tests -Output Detailed
#>

BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    Import-Module (Join-Path $repo 'Modules\AZ802Lab\AZ802Lab.psd1') -Force
}

Describe 'Role plug-ins' {
    It 'DC and RODC are built by the ADDS plug-in, with production-only checkpoints, started first' {
        InModuleScope AZ802Lab {
            foreach ($r in 'DC', 'RODC') {
                $p = Get-LabRole -Role $r
                $p.Name           | Should -Be 'ADDS'
                $p.CheckpointType | Should -Be 'ProductionOnly'
                $p.StartOrder     | Should -Be 10
                $p.RebuildInPlace | Should -BeFalse
            }
        }
    }

    It 'Member is built by the Member plug-in, which -Resume may rebuild in place' {
        InModuleScope AZ802Lab {
            $p = Get-LabRole -Role 'Member'
            $p.Name           | Should -Be 'Member'
            $p.RebuildInPlace | Should -BeTrue
            $p.StartOrder     | Should -BeGreaterThan (Get-LabRole -Role 'DC').StartOrder
        }
    }

    It 'throws for a role no plug-in handles' {
        InModuleScope AZ802Lab { { Get-LabRole -Role 'Toaster' } | Should -Throw -ExpectedMessage '*No role plug-in*' }
    }

    It 'every plug-in has Install and Test, and no Role value is handled twice' {
        InModuleScope AZ802Lab {
            $all = Get-LabRole -All
            $all.Count | Should -BeGreaterOrEqual 2
            foreach ($p in $all) {
                $p.Install | Should -Not -BeNullOrEmpty
                $p.Test    | Should -Not -BeNullOrEmpty
            }
            $names = Get-LabRole -Names
            ($names | Select-Object -Unique).Count | Should -Be $names.Count
        }
    }

    It 'a second plug-in cannot claim a Role value that is already handled' {
        InModuleScope AZ802Lab {
            { Register-LabRole -Name 'Other' -Handles 'DC' -Install { } -Test { } } | Should -Throw -ExpectedMessage '*two plug-ins*'
        }
    }
}

Describe 'Guest scripts' {
    It 'every guest script the module references exists' {
        $module = Join-Path (Split-Path $PSScriptRoot -Parent) 'Modules\AZ802Lab'
        $refs = Get-ChildItem $module -Recurse -Filter *.ps1 | Where-Object { $_.FullName -notmatch '\\Guest\\' } |
            Select-String -Pattern 'Get-LabGuestScript(?: -Role (\w+))? -Name ([\w-]+)' -AllMatches |
            ForEach-Object { $_.Matches } | ForEach-Object {
                if ($_.Groups[1].Success) { Join-Path $module "Roles\$($_.Groups[1].Value)\Guest\$($_.Groups[2].Value).ps1" }
                else { Join-Path $module "Guest\$($_.Groups[2].Value).ps1" }
            } | Sort-Object -Unique
        $refs.Count | Should -BeGreaterThan 5
        foreach ($r in $refs) { $r | Should -Exist }
    }

    It 'every guest script parses' {
        $module = Join-Path (Split-Path $PSScriptRoot -Parent) 'Modules\AZ802Lab'
        foreach ($f in Get-ChildItem $module -Recurse -Filter *.ps1 | Where-Object { $_.FullName -match '\\Guest\\' }) {
            $errors = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
            $errors | Should -BeNullOrEmpty -Because $f.Name
        }
    }
}

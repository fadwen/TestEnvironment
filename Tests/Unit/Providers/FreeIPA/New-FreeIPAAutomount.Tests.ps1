#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Pinned: the location, its maps and its keys, with the NFS host substituted for the realm's
    domain and the session's prefix, in the map FreeIPA created with the location.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Calls'
        )
    }
}


Describe 'New-FreeIPAAutomount' -Tag 'Unit', 'Public' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-FreeIPAConnection { @{ BaseUrl = 'https://ipa.example.com'; Prefix = 'ZZ-TEST-'; SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'; Domain = 'ipa.example.com' } }
            Mock Get-FreeIPASeededObject { @() }
            $script:Calls = [System.Collections.Generic.List[object]]::new()
            Mock Invoke-FreeIPARequest {
                $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                if ($Method -like '*_show') { return $null }
                [PSCustomObject]@{ result = [PSCustomObject]@{} }
            }
        }
    }

    Context 'Core Functionality' {

        It 'creates the location, the maps and the keys, with the NFS host under the realm domain and the session prefix' {
            InModuleScope TestEnvironment {
                $r = New-FreeIPAAutomount -PassThru -Confirm:$false
                $r | Should-HaveType 'FreeIPAAutomountResult'
                $r.LocationsCreated | Should-Be 2
                $r.MapsCreated | Should-Be 3
                $r.KeysCreated | Should-Be 4
                @(($script:Calls | Where-Object { $_.Method -eq 'automountlocation_add' }).Arguments) | Should-BeCollection @('zz-test-lab', 'zz-test-branch')
                # The branch key points at a server the realm has no host for, in the seed zone.
                ($script:Calls | Where-Object { $_.Method -eq 'automountkey_add' -and $_.Arguments[0] -eq 'zz-test-branch' }).Options.automountinformation | Should-MatchString 'zz-test-nfs02\.zz-test-lab\.ipa\.example\.com:'
                $homeMap = ($script:Calls | Where-Object { $_.Method -eq 'automountmap_add_indirect' -and $_.Arguments[0] -eq 'zz-test-lab' -and $_.Arguments[1] -eq 'auto.home' })
                $homeMap.Arguments[0] | Should-Be 'zz-test-lab'
                # The API names the mount point 'key'; 'mount' is the CLI's word and is refused.
                $homeMap.Options.key | Should-Be '/home'
                $homeMap.Options.ContainsKey('mount') | Should-BeFalse
                $keys = @($script:Calls | Where-Object { $_.Method -eq 'automountkey_add' -and $_.Arguments[0] -eq 'zz-test-lab' })
                @($keys | ForEach-Object { $_.Arguments[1] }) | Should-BeCollection @('auto.home', 'auto.data', 'auto.direct')
                ($keys | Where-Object { $_.Arguments[1] -eq 'auto.home' }).Options.automountkey | Should-Be '*'
                ($keys | Where-Object { $_.Arguments[1] -eq 'auto.home' }).Options.automountinformation | Should-Be '-fstype=nfs4,rw zz-test-nfs01.zz-test-lab.ipa.example.com:/export/home/&'
                @($keys | Where-Object { $_.Options.automountinformation -match 'ipalab|\{prefix\}' }) | Should-BeCollection -Count 0
                # auto.direct is never created: FreeIPA made it with the location.
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -like 'automountmap_add*' -and $Arguments[1] -eq 'auto.direct' }
                @($script:Calls | Where-Object { @($_.Arguments) -contains 'default' }) | Should-BeCollection -Count 0
            }
        }

        It 'modifies what exists on a re-run' {
            InModuleScope TestEnvironment {
                Mock Get-FreeIPASeededObject { @([PSCustomObject]@{ cn = @('zz-test-lab') }, [PSCustomObject]@{ cn = @('zz-test-branch') }) }
                Mock Invoke-FreeIPARequest {
                    $script:Calls.Add(@{ Method = $Method; Arguments = @($Arguments); Options = $Options })
                    if ($Method -like '*_show') { return [PSCustomObject]@{ result = [PSCustomObject]@{} } }
                    [PSCustomObject]@{ result = [PSCustomObject]@{} }
                }
                $r = New-FreeIPAAutomount -PassThru -Confirm:$false
                $r.LocationsCreated | Should-Be 0
                $r.MapsUpdated | Should-Be 3
                $r.KeysUpdated | Should-Be 4
                Should-NotInvoke Invoke-FreeIPARequest -ParameterFilter { $Method -like '*_add*' }
            }
        }

        It 'creates nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $null = New-FreeIPAAutomount -WhatIf
                Should-NotInvoke Invoke-FreeIPARequest
            }
        }
    }
}

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A service account is kept when the domain refuses its constrained delegation, so the next run finds
    an account that exists. These cover the function that writes the delegation then: what it adds, that
    it takes nothing away, that it never writes an account the seed did not make, and that a failure
    comes back as data whatever the preference.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $moduleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'TestAccount', 'UpdateArgs', 'Written'
        )
    }
}


Describe 'Update-ADTestDelegation' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            $script:TestAccount = [PSCustomObject]@{
                DistinguishedName = 'CN=web,DC=contoso,DC=com'
                adminDescription = 'ZZ-TEST-seed'
                'msDS-AllowedToDelegateTo' = @()
            }
            Mock Get-ADUser { $script:TestAccount }
            $script:Written = [System.Collections.Generic.List[string]]::new()
            Mock Set-ADUser {
                foreach ($name in $Add['msDS-AllowedToDelegateTo']) { $script:Written.Add("$Identity|$name") }
            }
            $script:UpdateArgs = @{
                SamAccountName = 'svc-webapp'; Target = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433'; Confirm = $false
            }
        }
    }

    Context 'Core Functionality' {

        It 'adds what an account lacks that holds <Held>, and no more' -ForEach @(
            @{ Held = 'nothing'; Targets = $null; Added = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433' }
            @{
                Held = 'one target and another'
                Targets = 'mssqlsvc/ONE:1433', 'http/by-hand'
                Added = @('MSSQLSvc/two:1433')
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Targets = $Targets; Added = $Added } {
                param($Targets, $Added)
                $script:TestAccount.'msDS-AllowedToDelegateTo' = $Targets

                $r = Update-ADTestDelegation @UpdateArgs

                $r.Updated | Should-BeTrue
                $r.Failure | Should-BeNull
                $script:Written |
                    Should-BeCollection @($Added | ForEach-Object { "CN=web,DC=contoso,DC=com|$_" })
                Should-Invoke Get-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com'
                }
            }
        }

        It 'writes nothing for <Case>' -ForEach @(
            @{ Case = 'an account that holds every target'; Change = @{
                    'msDS-AllowedToDelegateTo' = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433'
                }
            }
            @{ Case = 'an account without the seed tag'; Change = @{ adminDescription = $null } }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Change = $Change } {
                param($Change)
                foreach ($name in $Change.Keys) { $script:TestAccount.$name = $Change[$name] }

                $r = Update-ADTestDelegation @UpdateArgs

                $r.Updated | Should-BeFalse
                $r.Failure | Should-BeNull
                Should-NotInvoke Set-ADUser
            }
        }

        It 'writes a new account without a lookup' {
            InModuleScope TestEnvironment {
                $r = Update-ADTestDelegation @UpdateArgs -NewAccount 'CN=new,DC=contoso,DC=com'

                $r.Updated | Should-BeTrue
                Should-NotInvoke Get-ADUser
                Should-Invoke Set-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $Identity -eq 'CN=new,DC=contoso,DC=com'
                }
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $r = Update-ADTestDelegation @UpdateArgs -WhatIf

                $r.Updated | Should-BeFalse
                Should-NotInvoke Set-ADUser
            }
        }
    }

    Context 'Error Handling' {

        It '<Outcome> when the domain says that the <Missing> does not exist' -ForEach @(
            @{ Missing = 'seed OU'; Command = 'Get-ADUser'; Outcome = 'says nothing'; Said = $null }
            @{
                Missing = 'account'; Command = 'Set-ADUser'; Outcome = 'gives back the message'
                Said = 'Could not set constrained delegation on svc-webapp: Directory object not found'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command; Said = $Said } {
                param($Command, $Said)
                Mock $Command {
                    throw [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new('Directory object not found'), 'NotThere',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                }

                $r = Update-ADTestDelegation @UpdateArgs -ErrorAction Stop

                $r.Updated | Should-BeFalse
                $r.Failure | Should-Be $Said
                $script:Written | Should-BeCollection -Count 0
            }
        }

        It 'gives back the message when <Command> is refused, and writes no error, under <Preference>' -ForEach @(
            @{ Command = 'Get-ADUser'; Preference = 'Stop' }
            @{ Command = 'Get-ADUser'; Preference = 'Continue' }
            @{ Command = 'Set-ADUser'; Preference = 'Stop' }
            @{ Command = 'Set-ADUser'; Preference = 'Continue' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command; Preference = $Preference } {
                param($Command, $Preference)
                Mock $Command { throw 'Access is denied' }

                $output = @(Update-ADTestDelegation @UpdateArgs -ErrorAction $Preference 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Updated | Should-BeFalse
                $output[0].Failure |
                    Should-Be 'Could not set constrained delegation on svc-webapp: Access is denied'
            }
        }
    }
}

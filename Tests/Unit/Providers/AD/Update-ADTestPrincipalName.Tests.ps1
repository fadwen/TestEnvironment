#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A service account can exist without its principal names or without its constrained delegation, which
    the domain can refuse. These cover the function that writes either then: what it adds, that it takes
    nothing away, that it never writes an account the seed did not make, and that a failure comes back
    as data whatever the preference.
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
            'TestAccount', 'TestAttribute', 'UpdateArgs', 'Written'
        )
    }
}


Describe 'Update-ADTestPrincipalName for <Attribute>' -Tag 'Unit', 'Private', 'Safety' -ForEach @(
    @{ Attribute = 'servicePrincipalName'; Failed = 'Could not add the service principal names of' }
    @{ Attribute = 'msDS-AllowedToDelegateTo'; Failed = 'Could not set constrained delegation on' }
) {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Attribute = $Attribute } {
            param($Attribute)
            $script:TestAttribute = $Attribute
            Mock Get-ADTestDomain { @{ DNSName = 'contoso.com'; DomainDN = 'DC=contoso,DC=com' } }
            $script:TestAccount = [PSCustomObject]@{
                DistinguishedName = 'CN=web,DC=contoso,DC=com'
                adminDescription = 'ZZ-TEST-seed'
                $Attribute = @()
            }
            Mock Get-ADUser { $script:TestAccount }
            $script:Written = [System.Collections.Generic.List[string]]::new()
            Mock Set-ADUser {
                foreach ($name in $Add[$script:TestAttribute]) { $script:Written.Add("$Identity|$name") }
            }
            $script:UpdateArgs = @{
                SamAccountName = 'svc-webapp'; Attribute = $Attribute; Confirm = $false
                PrincipalName = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433'
            }
        }
    }

    Context 'Core Functionality' {

        It 'adds what an account lacks that holds <Held>, and no more' -ForEach @(
            @{ Held = 'nothing'; Targets = $null; Added = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433' }
            @{
                Held = 'one of them and another'
                Targets = 'mssqlsvc/ONE:1433', 'http/by-hand'
                Added = @('MSSQLSvc/two:1433')
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Targets = $Targets; Added = $Added } {
                param($Targets, $Added)
                $script:TestAccount.$script:TestAttribute = $Targets

                $r = Update-ADTestPrincipalName @UpdateArgs

                $r.Updated | Should-BeTrue
                $r.Failure | Should-BeNull
                $script:Written |
                    Should-BeCollection @($Added | ForEach-Object { "CN=web,DC=contoso,DC=com|$_" })
                Should-Invoke Get-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $SearchBase -eq 'OU=ZZ-TEST-TestData,DC=contoso,DC=com' -and
                    $Properties -contains $script:TestAttribute
                }
            }
        }

        It 'writes nothing for <Case>' -ForEach @(
            @{
                Case = 'an account that holds every name'
                Held = 'MSSQLSvc/one:1433', 'MSSQLSvc/two:1433'; Tag = 'ZZ-TEST-seed'
            }
            @{ Case = 'an account without the seed tag'; Held = @(); Tag = $null }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Held = $Held; Tag = $Tag } {
                param($Held, $Tag)
                $script:TestAccount.$script:TestAttribute = $Held
                $script:TestAccount.adminDescription = $Tag

                $r = Update-ADTestPrincipalName @UpdateArgs

                $r.Updated | Should-BeFalse
                $r.Failure | Should-BeNull
                Should-NotInvoke Set-ADUser
            }
        }

        It 'writes a new account without a lookup' {
            InModuleScope TestEnvironment {
                $r = Update-ADTestPrincipalName @UpdateArgs -NewAccount 'CN=new,DC=contoso,DC=com'

                $r.Updated | Should-BeTrue
                Should-NotInvoke Get-ADUser
                Should-Invoke Set-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $Identity -eq 'CN=new,DC=contoso,DC=com'
                }
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $r = Update-ADTestPrincipalName @UpdateArgs -WhatIf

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
                Said = 'svc-webapp: Directory object not found'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Command = $Command; Said = $Said; Failed = $Failed } {
                param($Command, $Said, $Failed)
                Mock $Command {
                    throw [System.Management.Automation.ErrorRecord]::new(
                        [System.InvalidOperationException]::new('Directory object not found'), 'NotThere',
                        [System.Management.Automation.ErrorCategory]::ObjectNotFound, $null)
                }

                $r = Update-ADTestPrincipalName @UpdateArgs -ErrorAction Stop

                $r.Updated | Should-BeFalse
                $expected = if ($Said) { "$Failed $Said" }
                $r.Failure | Should-Be $expected
                $script:Written | Should-BeCollection -Count 0
            }
        }

        It 'gives back the message when <Command> is refused, and writes no error, under <Preference>' -ForEach @(
            @{ Command = 'Get-ADUser'; Preference = 'Stop' }
            @{ Command = 'Get-ADUser'; Preference = 'Continue' }
            @{ Command = 'Set-ADUser'; Preference = 'Stop' }
            @{ Command = 'Set-ADUser'; Preference = 'Continue' }
        ) {
            $case = @{ Command = $Command; Preference = $Preference; Failed = $Failed }
            InModuleScope TestEnvironment -Parameters $case {
                param($Command, $Preference, $Failed)
                Mock $Command { throw 'Access is denied' }

                $output = @(Update-ADTestPrincipalName @UpdateArgs -ErrorAction $Preference 2>&1)

                $output | Should-BeCollection -Count 1
                $output[0].Updated | Should-BeFalse
                $output[0].Failure | Should-Be "$Failed svc-webapp: Access is denied"
            }
        }
    }
}

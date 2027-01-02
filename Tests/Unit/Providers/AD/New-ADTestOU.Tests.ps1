#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    New-ADTestOU gained an -Unprotected switch and a DistinguishedName in its return value.
    Both are load-bearing:

    - accidental-deletion protection is ON by default in New-ADOrganizationalUnit, and a
      protected child blocks the recursive delete the edge case teardown depends on
    - the default must stay protected, because the main OU tree relies on it

    Every AD call is mocked. These are unit tests; nothing here touches a directory.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    # Pester can only mock a command it can resolve, and no CI runner has every module that these
    # suites mock. The stubs supply the commands it lacks. See Tests/Stubs/README.md.
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'New-ADTestOU' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        Context 'Creating an OU that does not exist' {

            It 'reports Created and returns the distinguished name' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { $null }
                    Mock New-ADOrganizationalUnit { }

                    $result = New-ADTestOU -Name 'Widgets' -Path 'OU=Test,DC=contoso,DC=com' -Description 'd'

                    $result.Action | Should-Be 'Created'
                    $result.Success | Should-BeTrue
                    $result.DistinguishedName | Should-Be 'OU=Widgets,OU=Test,DC=contoso,DC=com'
                }
            }

            It 'leaves accidental-deletion protection alone by default' {
                # The main OU tree depends on staying protected. Passing the parameter at all
                # would be a regression, so the assertion is that it is absent.
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { $null }
                    Mock New-ADOrganizationalUnit { }

                    $null = New-ADTestOU -Name 'Widgets' -Path 'OU=Test,DC=contoso,DC=com' -Description 'd'

                    Should-Invoke New-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        -not $PSBoundParameters.ContainsKey('ProtectedFromAccidentalDeletion')
                    }
                }
            }

            It 'disables protection when -Unprotected is passed' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { $null }
                    Mock New-ADOrganizationalUnit { }

                    $ouArgs = @{
                        Name = 'EdgeCases'
                        Path = 'OU=Test,DC=contoso,DC=com'
                        Description = 'd'
                        Unprotected = $true
                    }
                    $null = New-ADTestOU @ouArgs

                    Should-Invoke New-ADOrganizationalUnit -Times 1 -Exactly -ParameterFilter {
                        $ProtectedFromAccidentalDeletion -eq $false
                    }
                }
            }
        }

        Context 'Creating an OU that already exists' {

            It 'reports Skipped and creates nothing' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit {
                        [PSCustomObject]@{ DistinguishedName = 'OU=Widgets,OU=Test,DC=contoso,DC=com' }
                    }
                    Mock New-ADOrganizationalUnit { }

                    $result = New-ADTestOU -Name 'Widgets' -Path 'OU=Test,DC=contoso,DC=com' -Description 'd'

                    $result.Action | Should-Be 'Skipped'
                    Should-NotInvoke New-ADOrganizationalUnit
                }
            }

            It 'still returns the distinguished name, so callers need not rebuild it' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit {
                        [PSCustomObject]@{ DistinguishedName = 'OU=Widgets,OU=Test,DC=contoso,DC=com' }
                    }
                    Mock New-ADOrganizationalUnit { }

                    $result = New-ADTestOU -Name 'Widgets' -Path 'OU=Test,DC=contoso,DC=com' -Description 'd'
                    $result.DistinguishedName | Should-Be 'OU=Widgets,OU=Test,DC=contoso,DC=com'
                }
            }
        }

        Context 'WhatIf' {

            It 'creates nothing and reports WhatIf' {
                InModuleScope TestEnvironment {
                    Mock Get-ADOrganizationalUnit { $null }
                    Mock New-ADOrganizationalUnit { }

                    $result = New-ADTestOU -Name 'Widgets' -Path 'OU=Test,DC=contoso,DC=com' -Description 'd' -WhatIf

                    $result.Action | Should-Be 'WhatIf'
                    Should-NotInvoke New-ADOrganizationalUnit
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'reports Failed rather than throwing when the directory rejects the create' {
            InModuleScope TestEnvironment {
                Mock Get-ADOrganizationalUnit { $null }
                Mock New-ADOrganizationalUnit { throw 'Access is denied' }

                # Under both preferences the answer is the record and nothing else: its callers make
                # several units, and an error here would end them at the first.
                foreach ($preference in 'Stop', 'Continue') {
                    $ouArgs = @{
                        Name = 'Widgets'
                        Path = 'OU=Test,DC=contoso,DC=com'
                        Description = 'd'
                        ErrorAction = $preference
                    }
                    $result = @(New-ADTestOU @ouArgs 2>&1)

                    $result | Should-BeCollection -Count 1
                    $result[0].Success | Should-BeFalse
                    $result[0].Action | Should-Be 'Failed'
                    $result[0].Exception.Message | Should-Be 'Access is denied'
                }
            }
        }

        It 'quotes an error <Why> without a period, and names one that has no text by its type' -ForEach @(
            @{ Why = 'that ends in one'; Text = "Access is denied.`r`n"; Quoted = 'Access is denied' }
            @{ Why = 'with an empty message'; Text = ''; Quoted = 'System.TimeoutException' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text; Quoted = $Quoted } {
                param($Text, $Quoted)
                $ouArgs = @{ Name = 'Widgets'; Path = 'OU=Test,DC=contoso,DC=com'; Description = 'd' }
                $refusal = [System.TimeoutException]::new($Text)
                Mock New-ADOrganizationalUnit { throw $refusal }

                Mock Get-ADOrganizationalUnit { $null }
                (New-ADTestOU @ouArgs).Message | Should-Be "Failed to create OU 'Widgets': $Quoted"

                Mock Get-ADOrganizationalUnit { throw $refusal }
                (New-ADTestOU @ouArgs).Message | Should-Be (
                    "Could not look up OU 'Widgets', so it is not known whether it exists: $Quoted")
            }
        }

        It 'reports <Action> when <Command> writes its refusal without ending' -ForEach @(
            @{
                Command = 'Get-ADOrganizationalUnit'; Created = 0; Action = 'LookupFailed'
                Message = "Could not look up OU 'Widgets', so it is not known whether it exists: Access is denied"
            }
            @{
                Command = 'New-ADOrganizationalUnit'; Created = 1; Action = 'Failed'
                Message = "Failed to create OU 'Widgets': Access is denied"
            }
        ) {
            $case = @{ Command = $Command; Created = $Created; Action = $Action; Message = $Message }
            InModuleScope TestEnvironment -Parameters $case {
                param($Command, $Created, $Action, $Message)
                Mock Get-ADOrganizationalUnit { $null }
                Mock New-ADOrganizationalUnit { }
                Mock $Command { Write-Error 'Access is denied' }

                $ouArgs = @{
                    Name = 'Widgets'
                    Path = 'OU=Test,DC=contoso,DC=com'
                    Description = 'd'
                    ErrorAction = 'Continue'
                }
                $result = New-ADTestOU @ouArgs

                $result.Success | Should-BeFalse
                $result.Action | Should-Be $Action
                $result.Message | Should-Be $Message
                $result.Exception.Message | Should-Be 'Access is denied'
                Should-Invoke New-ADOrganizationalUnit -Times $Created -Exactly
            }
        }
    }
}

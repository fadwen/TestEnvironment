#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The password a user step generated opens every account of its run and exists nowhere else.
    Pinned: it reaches a file only when the caller asked, and a caller who has it neither in a
    file nor in the result is told so.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Save-TestUserPassword' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Export-TestPasswordDocumentation { 'C:\out\TestAccountPW.txt' }
        }
    }

    Context 'Core Functionality' {

        It 'writes the file when asked, gives back its path and warns where the plain text went' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $path = Save-TestUserPassword -Password $secret -ExportPasswordFile -WarningVariable warnings -WarningAction SilentlyContinue

                $path | Should-Be 'C:\out\TestAccountPW.txt'
                @($warnings) | Should-BeCollection -Count 1
                "$($warnings[0])" | Should-BeLikeString '*as plain text to: C:\out\TestAccountPW.txt'
                "$($warnings[0])".Contains('example-value') | Should-BeFalse
                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ExclusiveFilter {
                    @($PasswordData).Count -eq 1 -and $PasswordData[0].AccountName -and
                    (ConvertFrom-TestSecureString -SecureString $PasswordData[0].Password) -ceq 'example-value'
                }
            }
        }

        It 'writes to the file it is given' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $null = Save-TestUserPassword -Password $secret -ExportPasswordFile -FilePath 'C:\pw\run.txt' -WarningAction SilentlyContinue

                Should-Invoke Export-TestPasswordDocumentation -Times 1 -Exactly -ExclusiveFilter { $FilePath -eq 'C:\pw\run.txt' }
            }
        }

        It 'writes no file unless asked, and says the password is lost only when the result is not returned' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $lost = @(Save-TestUserPassword -Password $secret -WarningVariable lostWarning -WarningAction SilentlyContinue)
                $returned = @(Save-TestUserPassword -Password $secret -ResultReturned -WarningVariable keptWarning -WarningAction SilentlyContinue)

                $lost | Should-BeCollection -Count 0
                $returned | Should-BeCollection -Count 0
                Should-NotInvoke Export-TestPasswordDocumentation
                @($lostWarning) | Should-BeCollection -Count 1
                "$($lostWarning[0])" | Should-BeLikeString '*cannot be recovered*-ExportPasswordFile*-AccountPassword*'
                @($keptWarning) | Should-BeCollection -Count 0
            }
        }

        It 'writes nothing and warns of nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $null = Save-TestUserPassword -Password $secret -ExportPasswordFile -WhatIf -WarningVariable warnings -WarningAction SilentlyContinue

                Should-NotInvoke Export-TestPasswordDocumentation
                @($warnings) | Should-BeCollection -Count 0
            }
        }
    }

    Context 'Error Handling' {

        It 'reports a file that could not be written and then says that the password is lost' {
            InModuleScope TestEnvironment {
                Mock Export-TestPasswordDocumentation { throw 'the file could not be restricted.' }
                $secret = ConvertTo-TestSecureString -PlainText 'example-value'
                $path = Save-TestUserPassword -Password $secret -ExportPasswordFile -WarningVariable warnings -WarningAction SilentlyContinue

                $path | Should-BeNull
                @($warnings) | Should-BeCollection -Count 2
                "$($warnings[0])" | Should-BeLikeString 'The password file was not written: *could not be restricted.'
                "$($warnings[1])" | Should-BeLikeString '*cannot be recovered*'
            }
        }
    }
}

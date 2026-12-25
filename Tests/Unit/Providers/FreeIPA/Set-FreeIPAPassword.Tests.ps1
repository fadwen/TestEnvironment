#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The change-password call. Both passwords arrive as SecureString and the realm takes them as
    form fields, so this is the one function that reads them plain. What is pinned: the types at
    the boundary, that the form carries exactly the characters that were given, and that a refusal
    names the realm's reason and neither password.
#>

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent)
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Answer', 'ChangeArgs', 'New', 'Old', 'Sent'
        )
    }
}


Describe 'Set-FreeIPAPassword' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:Sent = [System.Collections.Generic.List[object]]::new()
            $script:Answer = @{ 'X-IPA-Pwchange-Result' = 'ok' }
            Mock Send-FreeIPAHttpRequest {
                $script:Sent.Add([PSCustomObject]@{ Path = $Path; Form = $Form })
                [PSCustomObject]@{ Headers = $script:Answer; Body = '' }
            }
            $script:Old = 'old-' + [string][char]0xE9 + '-pw'
            $script:New = 'new-' + [string][char]0x79D8 + '-pw'
            $script:ChangeArgs = @{
                Connection = @{ BaseUrl = 'https://ipa.example.com' }
                Username = 'zz-test-automation'
                OldPassword = ConvertTo-TestSecureString -PlainText $script:Old
                NewPassword = ConvertTo-TestSecureString -PlainText $script:New
                Confirm = $false
            }
        }
    }

    Context 'Parameter Validation' {

        It 'takes <ParameterName> as a SecureString' -ForEach @(
            @{ ParameterName = 'OldPassword' }
            @{ ParameterName = 'NewPassword' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ ParameterName = $ParameterName } {
                (Get-Command -Name Set-FreeIPAPassword).Parameters[$ParameterName].ParameterType |
                    Should-Be ([System.Security.SecureString])
            }
        }

        It 'refuses an empty password before anything is sent' {
            InModuleScope TestEnvironment {
                $changeArgs = $script:ChangeArgs.Clone()
                $changeArgs['NewPassword'] = [System.Security.SecureString]::new()

                { Set-FreeIPAPassword @changeArgs } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Set-FreeIPAPassword'
                Should-NotInvoke Send-FreeIPAHttpRequest
            }
        }
    }

    Context 'Core Functionality' {

        It 'sends the login and both passwords as form fields, character for character' {
            InModuleScope TestEnvironment {
                Set-FreeIPAPassword @script:ChangeArgs

                $script:Sent | Should-BeCollection -Count 1
                $script:Sent[0].Path | Should-Be '/ipa/session/change_password'
                $form = $script:Sent[0].Form
                $form['user'] | Should-Be 'zz-test-automation'
                [string]::Equals($form['old_password'], $script:Old, [StringComparison]::Ordinal) | Should-BeTrue
                [string]::Equals($form['new_password'], $script:New, [StringComparison]::Ordinal) | Should-BeTrue
            }
        }

        It 'sends nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $changeArgs = $script:ChangeArgs.Clone()
                $changeArgs.Remove('Confirm')

                Set-FreeIPAPassword @changeArgs -WhatIf

                Should-NotInvoke Send-FreeIPAHttpRequest
            }
        }
    }

    Context 'Error Handling' {

        It 'names the policy error when the realm refuses, and neither password' {
            InModuleScope TestEnvironment {
                $script:Answer = @{
                    'X-IPA-Pwchange-Result' = 'policy-error'
                    'X-IPA-Pwchange-Policy-Error' = 'Password is too short'
                }

                $failure = $null
                try {
                    Set-FreeIPAPassword @script:ChangeArgs
                } catch {
                    $failure = $_
                }

                $failure | Should-NotBeNull
                $failure.Exception.Message | Should-BeLikeString '*zz-test-automation*policy-error*Password is too short*'
                $failure.Exception.Message.Contains($script:Old) | Should-BeFalse
                $failure.Exception.Message.Contains($script:New) | Should-BeFalse
            }
        }
    }
}

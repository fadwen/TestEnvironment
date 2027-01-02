#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    One more attempt for a row that lost its directory connection, and for no other. A message that
    is dropped without its row having been done again is how a seed reports success over a failure.
#>

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent) -Parent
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
            'Ran', 'RetryArgs'
        )
    }
}

Describe 'Invoke-ADTestTransientRetry' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Write-TestMessage { }
            Mock Start-Sleep { }
            $script:Ran = [System.Collections.Generic.List[string]]::new()
            $script:RetryArgs = @{
                Kind = 'Device'
                Row = @([PSCustomObject]@{ DeviceName = 'WS-01' }, [PSCustomObject]@{ DeviceName = 'WS-02' })
                NameProperty = 'DeviceName'
                ArgumentList = @('extra')
                ScriptBlock = {
                    param($Batch, $Extra)
                    foreach ($item in $Batch) { $script:Ran.Add("$($item.DeviceName) $Extra") }
                    @{ Created = @($Batch).Count; Errors = @() }
                }
            }
        }
    }

    Context 'Core Functionality' {

        It 'runs the block again for the row that <Case>' -ForEach @(
            @{ Case = 'lost its owner'; Text = 'Managed by error for WS-02: This is likely a transient condition.' }
            @{ Case = 'was not created'; Text = 'Device creation error for WS-02: The server is not operational' }
            @{ Case = 'had an unreadable OU'; Text = 'OU check error for WS-02: OU=x - The RPC server is unavailable' }
            @{ Case = 'found no controller'; Text = 'Device creation error for WS-02: Unable to find a default server with Active Directory Web Services running.' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text } {
                param($Text)
                $r = Invoke-ADTestTransientRetry -Message $Text @script:RetryArgs

                $script:Ran | Should-BeCollection @('WS-02 extra')
                $r.Retried | Should-Be 1
                $r.Result.Created | Should-Be 1
                @($r.Errors) | Should-BeCollection -Count 0
            }
        }

        It 'does not pass a -Confirm of the caller on to the block, whose rows were approved before' {
            InModuleScope TestEnvironment {
                $ConfirmPreference = 'Low'
                $script:RetryArgs['ScriptBlock'] = { $script:Ran.Add("$ConfirmPreference") }

                $message = 'Device creation error for WS-01: Unable to contact the server.'
                $null = Invoke-ADTestTransientRetry @script:RetryArgs -Message $message

                $script:Ran | Should-BeCollection @('None')
                $ConfirmPreference | Should-Be 'Low'
            }
        }

        It 'runs a row once when two messages name it' {
            InModuleScope TestEnvironment {
                $messages = 'Managed by error for WS-01: transient condition', 'Device creation error for WS-01: transient condition'
                $null = Invoke-ADTestTransientRetry -Message $messages @script:RetryArgs

                $script:Ran | Should-BeCollection @('WS-01 extra')
            }
        }

        It 'runs nothing when no message is about a lost connection' {
            InModuleScope TestEnvironment {
                $r = Invoke-ADTestTransientRetry -Message @() @script:RetryArgs

                $script:Ran | Should-BeCollection -Count 0
                $r.Retried | Should-Be 0
                $r.Result | Should-BeNull
                @($r.Errors) | Should-BeCollection -Count 0
                Should-NotInvoke Start-Sleep
            }
        }
    }

    Context 'Error Handling' {

        It 'passes on the message when <Case>' -ForEach @(
            @{ Case = 'the directory refused the row'; Text = 'Device creation error for WS-01: The specified account already exists' }
            @{ Case = 'it names no row'; Text = 'Device batch DeviceBatch_3 ended in state Failed: transient condition' }
            @{ Case = 'it names a row the step does not have'; Text = 'Managed by error for WS-99: transient condition' }
            @{ Case = 'the block cannot do it again'; Text = 'Photo error for WS-01: transient condition' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Text = $Text } {
                param($Text)
                $r = Invoke-ADTestTransientRetry -Message $Text @script:RetryArgs

                @($r.Errors) | Should-BeCollection @($Text)
                $script:Ran | Should-BeCollection -Count 0
            }
        }

        It 'reports what the second attempt reports' {
            InModuleScope TestEnvironment {
                $script:RetryArgs.ScriptBlock = { @{ Created = 0; Errors = @('Managed by error for WS-01: lost again') } }
                $messages = 'Managed by error for WS-01: transient condition', 'another problem'

                $r = Invoke-ADTestTransientRetry -Message $messages @script:RetryArgs

                $r.Errors | Should-BeCollection @('another problem', 'Managed by error for WS-01: lost again')
            }
        }

        It 'reports a second attempt that returned nothing' {
            InModuleScope TestEnvironment {
                $script:RetryArgs.ScriptBlock = { }

                $r = Invoke-ADTestTransientRetry -Message 'Managed by error for WS-01: transient condition' @script:RetryArgs

                $r.Errors | Should-BeCollection @('Device batch retry completed but returned no result')
            }
        }
    }
}

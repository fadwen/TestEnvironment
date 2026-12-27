#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Write-TestUnreadWarning' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'says how many reads failed out of how many, and why the first one did' {
            InModuleScope TestEnvironment {
                $warningArgs = @{
                    What = 'members of {0} out of {1} group(s)'
                    UnreadCount = 2
                    RequestCount = 90
                    FirstError = 'HTTP 429'
                }
                $output = @(Write-TestUnreadWarning @warningArgs 3>&1)

                $output | Should-BeCollection -Count 1
                "$($output[0])" | Should-Be ('Could not read the members of 2 out of 90 group(s), ' +
                    'reported as unknown. First error: HTTP 429')
            }
        }

        It 'writes nothing when every read succeeded' {
            InModuleScope TestEnvironment {
                $warningArgs = @{ What = 'members of {0} out of {1} group(s)'; UnreadCount = 0; RequestCount = 90 }
                $output = @(Write-TestUnreadWarning @warningArgs 3>&1)

                $output | Should-BeCollection -Count 0
            }
        }
    }
}

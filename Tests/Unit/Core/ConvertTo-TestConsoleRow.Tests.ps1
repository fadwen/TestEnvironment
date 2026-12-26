#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'ConvertTo-TestConsoleRow' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'writes unknown for what the row names as unread, and leaves the row as it was' {
            InModuleScope TestEnvironment {
                $row = [PSCustomObject]@{
                    Name = 'a'; MemberCount = $null; Owner = $null; Unread = @('MemberCount')
                }

                $result = @($row | ConvertTo-TestConsoleRow)

                $result | Should-BeCollection -Count 1
                @($result[0].PSObject.Properties.Name) | Should-BeCollection @('Name', 'MemberCount', 'Owner')
                $result[0].MemberCount | Should-Be 'unknown'
                # A value that was read and is empty stays empty.
                $null -eq $result[0].Owner | Should-BeTrue
                $null -eq $row.MemberCount | Should-BeTrue
                @($row.Unread) | Should-BeCollection @('MemberCount')
            }
        }

        It 'keeps a value that was read, and passes on a row without the property' {
            InModuleScope TestEnvironment {
                $read = [PSCustomObject]@{ Name = 'a'; MemberCount = 0; Unread = @() }
                $plain = [PSCustomObject]@{ Name = 'b' }

                $piped = @($read, $plain | ConvertTo-TestConsoleRow)
                $byParameter = @(ConvertTo-TestConsoleRow -InputObject $read, $plain)

                foreach ($result in $piped, $byParameter) {
                    $result | Should-BeCollection -Count 2
                    $result[0].MemberCount | Should-Be 0
                    $result[1] | Should-BeSame $plain
                }
            }
        }
    }
}

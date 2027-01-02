#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Stubs/Add-ADTestStubPath.ps1')
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests/Helpers/AnsweringHost.ps1')
    $script:Manifest = Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1'
    if (-not (Get-Module TestEnvironment)) {
        Import-Module $script:Manifest
    }
}

AfterAll {
    # A variable these tests write into the module's scope, which every test file shares.
    InModuleScope TestEnvironment { Remove-Variable -Scope Script -Name Asked -ErrorAction SilentlyContinue }
}

Describe 'Request-ADTestNewRow' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'approves the users that are not there, by sAMAccountName in any letter case' {
            InModuleScope TestEnvironment {
                Mock Get-ADUser { [PSCustomObject]@{ SamAccountName = 'ABYRON' } }
                $rows = @(
                    [PSCustomObject]@{ Name = 'Ada Byron'; SamAccountName = 'abyron' }
                    [PSCustomObject]@{ Name = 'Grace Hopper'; SamAccountName = 'ghopper' }
                )

                $result = Request-ADTestNewRow -Row $rows -ObjectClass user -Confirm:$false

                $result | Should-HaveType 'ADTestNewRow'
                @($result.Existing.Name) | Should-BeCollection @('Ada Byron')
                @($result.Approved.Name) | Should-BeCollection @('Grace Hopper')
                @($result.Declined) | Should-BeCollection -Count 0
                Should-Invoke Get-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $LDAPFilter -eq '(|(SamAccountName=abyron)(SamAccountName=ghopper))'
                }
            }
        }

        It 'looks a computer up by the name that the seed gives it' {
            InModuleScope TestEnvironment {
                Mock Get-ADComputer { [PSCustomObject]@{ Name = 'ZZ-TEST-WS-01' } }
                $rows = @(foreach ($name in 'WS-01', 'WS-02') { [PSCustomObject]@{ DeviceName = $name } })

                $requestArgs = @{ Row = $rows; ObjectClass = 'computer'; Prefix = 'ZZ-TEST-'; Confirm = $false }
                $result = Request-ADTestNewRow @requestArgs

                @($result.Existing.DeviceName) | Should-BeCollection @('WS-01')
                @($result.Approved.DeviceName) | Should-BeCollection @('WS-02')
                Should-Invoke Get-ADComputer -Times 1 -Exactly -ExclusiveFilter {
                    $LDAPFilter -eq '(|(Name=ZZ-TEST-WS-01)(Name=ZZ-TEST-WS-02))'
                }
            }
        }

        It 'asks for a hundred rows at a time, and for each of them' {
            InModuleScope TestEnvironment {
                $script:Asked = [System.Collections.Generic.List[string]]::new()
                Mock Get-ADComputer {
                    $script:Asked.AddRange([string[]]@([regex]::Matches($LDAPFilter, 'Name=([^)]+)') |
                                ForEach-Object { $_.Groups[1].Value }))
                }
                $rows = @(foreach ($number in 1..201) { [PSCustomObject]@{ DeviceName = "WS-$number" } })

                $result = Request-ADTestNewRow -Row $rows -ObjectClass computer -Confirm:$false

                Should-Invoke Get-ADComputer -Times 3 -Exactly
                $script:Asked | Should-BeCollection @($rows.DeviceName)
                @($result.Approved) | Should-BeCollection -Count 201
            }
        }

        It 'writes a character that means something in a filter as its code' {
            InModuleScope TestEnvironment {
                Mock Get-ADUser { }

                $row = [PSCustomObject]@{ Name = 'x'; SamAccountName = 'a*(b)\c' }
                $null = Request-ADTestNewRow -Row $row -ObjectClass user -Confirm:$false

                Should-Invoke Get-ADUser -Times 1 -Exactly -ExclusiveFilter {
                    $LDAPFilter -eq '(|(SamAccountName=a\2a\28b\29\5cc))'
                }
            }
        }

        It 'searches for nothing when there is no row' {
            InModuleScope TestEnvironment {
                Mock Get-ADUser { }

                $result = Request-ADTestNewRow -Row @() -ObjectClass user -Confirm:$false

                @($result.Approved) | Should-BeCollection -Count 0
                Should-NotInvoke Get-ADUser
            }
        }

        It 'names each new row in a preview, and approves and declines none' {
            # What if lines go to the host itself, which a transcript records and no redirection does.
            $transcriptPath = Join-Path -Path $TestDrive -ChildPath 'preview.txt'
            InModuleScope TestEnvironment -Parameters @{ TranscriptPath = $transcriptPath } {
                param($TranscriptPath)
                Mock Get-ADComputer { [PSCustomObject]@{ Name = 'ZZ-TEST-WS-01' } }
                $rows = @(foreach ($name in 'WS-01', 'WS-02', 'WS-03') { [PSCustomObject]@{ DeviceName = $name } })

                $null = Start-Transcript -LiteralPath $TranscriptPath -Force
                try {
                    $result = Request-ADTestNewRow -Row $rows -ObjectClass computer -Prefix 'ZZ-TEST-' -WhatIf
                } finally {
                    $null = Stop-Transcript
                }

                @($result.Approved) | Should-BeCollection -Count 0
                @($result.Declined) | Should-BeCollection -Count 0
                @($result.Existing) | Should-BeCollection -Count 1
                # A transcript breaks a line at the width of the console.
                $text = [System.IO.File]::ReadAllText($TranscriptPath) -replace '\s+', ' '
                $named = @([regex]::Matches($text, '"Create AD Computer" on target "(ZZ-TEST-WS-\d+)"') |
                        ForEach-Object { $_.Groups[1].Value })
                $named | Should-BeCollection @('ZZ-TEST-WS-02', 'ZZ-TEST-WS-03')
            }
        }

        It 'asks about each new row under -Confirm, and takes a No for that row alone' {
            $run = Invoke-WithAnswer -Answer 'Yes', 'No', 'Yes' -Argument $script:Manifest -ScriptBlock {
                param($Manifest)
                Import-Module -Name $Manifest
                & (Get-Module -Name TestEnvironment) {
                    function script:Get-ADUser { }
                    $rows = @(foreach ($name in 'Ada', 'Grace', 'Alan') {
                            [PSCustomObject]@{ Name = $name; SamAccountName = $name }
                        })
                    Request-ADTestNewRow -Row $rows -ObjectClass user -Confirm
                }
            }

            $run.Question | Should-BeCollection -Count 3
            $run.Question[1] | Should-BeLikeString '*"Create AD User" on target "Grace"*'
            @($run.Output[0].Approved.Name) | Should-BeCollection @('Ada', 'Alan')
            @($run.Output[0].Declined.Name) | Should-BeCollection @('Grace')
        }
    }

    Context 'Error Handling' {

        It 'ends on a search that failed, and does not take its rows for new' {
            InModuleScope TestEnvironment {
                Mock Get-ADUser { throw 'Access is denied' }
                $row = [PSCustomObject]@{ Name = 'Ada Byron'; SamAccountName = 'abyron' }

                { Request-ADTestNewRow -Row $row -ObjectClass user -Confirm:$false -ErrorAction Continue } |
                    Should-Throw -FullyQualifiedErrorId 'ADTestExistingNotRead,*' -ExceptionMessage (
                        'Could not read which users are there already: Access is denied')
            }
        }
    }
}

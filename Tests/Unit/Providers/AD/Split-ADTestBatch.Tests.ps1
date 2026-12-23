#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    The AD user, manager and device steps hand one batch to each Start-Job. A batch that
    unrolled into its items would start one job per row, each with one object in its argument
    list, and nothing would fail, so these pin that every batch comes out whole, in order, and
    that the three steps split through this one function rather than a loop of their own.
#>

BeforeAll {
    # Tests\Unit\Providers\AD is four levels below the module root.
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    $script:ModuleRoot = $moduleRoot
}

Describe 'Split-ADTestBatch' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {
        It 'splits <Count> items into batches of <Size> holding <Expected>' -ForEach @(
            @{ Count = 1; Size = 5; Expected = @(1) }
            @{ Count = 5; Size = 5; Expected = @(5) }
            @{ Count = 6; Size = 5; Expected = @(5, 1) }
            @{ Count = 10; Size = 5; Expected = @(5, 5) }
            @{ Count = 7; Size = 3; Expected = @(3, 3, 1) }
            @{ Count = 3; Size = 1; Expected = @(1, 1, 1) }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Count = $Count; Size = $Size; Expected = $Expected } {
                param($Count, $Size, $Expected)
                $items = @(1..$Count | ForEach-Object { [PSCustomObject]@{ Row = $_ } })

                $batches = @(Split-ADTestBatch -InputObject $items -Size $Size)

                $batches | Should-BeCollection -Count $Expected.Count
                for ($index = 0; $index -lt $Expected.Count; $index++) {
                    @($batches[$index]).Count | Should-Be $Expected[$index]
                }
                # Every row comes out once, in the order it went in.
                $rows = @(foreach ($batch in $batches) { foreach ($item in $batch) { $item.Row } })
                ($rows -join ',') | Should-Be ((1..$Count) -join ',')
            }
        }

        It 'emits a batch of one as an array, not as the row itself' {
            InModuleScope TestEnvironment {
                $batches = @(Split-ADTestBatch -InputObject @([PSCustomObject]@{ Row = 1 }) -Size 5)

                $batches | Should-BeCollection -Count 1
                Should-HaveType -Actual $batches[0] -Expected ([object[]])
            }
        }

        It 'emits nothing for no rows' {
            InModuleScope TestEnvironment {
                $batches = @(Split-ADTestBatch -InputObject @() -Size 5)

                $batches | Should-BeCollection -Count 0
            }
        }

        Context 'Callers' {
            It 'is how <Name> builds its <Expected> batch lists, and no step splits with a loop of its own' -ForEach @(
                @{ Name = 'New-ADTestUser'; Expected = 2 }
                @{ Name = 'New-ADTestDevice'; Expected = 1 }
            ) {
                $path = Join-Path -Path $script:ModuleRoot -ChildPath "Providers\AD\Public\$Name.ps1"
                $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
                $calls = @($ast.FindAll({
                            param($node)
                            $node -is [System.Management.Automation.Language.CommandAst] -and
                            $node.GetCommandName() -eq 'Split-ADTestBatch'
                        }, $true))
                $calls | Should-BeCollection -Count $Expected
                ([System.IO.File]::ReadAllText($path)) | Should-NotMatchString '\$batchEnd'
            }
        }
    }

    Context 'Parameter Validation' {
        It 'refuses a size of <Size>' -ForEach @(@{ Size = 0 }, @{ Size = -1 }) {
            InModuleScope TestEnvironment -Parameters @{ Size = $Size } {
                param($Size)
                $call = @{ InputObject = @(1, 2); Size = $Size }
                { Split-ADTestBatch @call } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Split-ADTestBatch'
            }
        }
    }
}

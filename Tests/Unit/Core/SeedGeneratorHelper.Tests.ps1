#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Core/Tools/SeedGeneratorHelper.ps1 holds the one definition of the login key, the stable hash,
    the sampling rule and the file writer that every seed generator shares. A person keeps the
    same login in every lab, a row changed elsewhere moves no sampled membership, and a rebuild
    writes the same bytes on either edition, only while every generator uses that one copy; each
    provider samples its own pool under its own group names, so the labs' samples differ by
    design. These pin each helper's output for fixed inputs, so that a change to a rule fails
    here, refuse a generator that defines its own copy again or writes its files another way, and
    regenerate every provider's data to compare it byte for byte with the committed files. The
    suite runs on PowerShell 7 and on Windows PowerShell 5.1, so that comparison holds on both.
#>

BeforeDiscovery {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    $script:Generator = @(
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path -Path $moduleRoot -ChildPath 'Providers') -Filter 'New-*TestSeedData.ps1' -Recurse -File)) {
            @{ Name = $file.Name; LiteralPath = $file.FullName }
        }
    )
}

BeforeAll {
    $unitRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    . (Join-Path -Path $script:ModuleRoot -ChildPath 'Core\Tools\SeedGeneratorHelper.ps1')
}

Describe 'Get-StableHash' -Tag 'Unit', 'Core' {

    Context 'Core Functionality' {

        It 'returns <Expected> for <Label>' -ForEach @(
            @{ Label = 'a person and a group'; Text = 'awhitfield|Engineering'; Expected = 3201086302 }
            @{ Label = 'the empty string'; Text = ''; Expected = 1120186595 }
            # Built from a codepoint so the source stays ASCII: the bytes hashed are UTF-8.
            @{ Label = 'a name with a precomposed accent'; Text = "Jos$([char]0x00E9)"; Expected = 1705755172 }
        ) {
            $result = Get-StableHash -Text $Text

            $result | Should-HaveType ([uint32])
            $result | Should-Be ([uint32]$Expected)
        }
    }
}

Describe 'ConvertTo-Key' -Tag 'Unit', 'Core' {

    Context 'Core Functionality' {

        It 'reduces <Text> to <Expected>' -ForEach @(
            @{ Text = 'A.Whitfield'; Expected = 'awhitfield' }
            @{ Text = 'Mary-Jane O''Brien 2'; Expected = 'maryjaneobrien2' }
            @{ Text = ''; Expected = '' }
        ) {
            ConvertTo-Key -Text $Text | Should-Be $Expected
        }

        It 'drops a letter outside ASCII rather than transliterating it' {
            ConvertTo-Key -Text "Jos$([char]0x00E9) N$([char]0x00FA)$([char]0x00F1)ez" | Should-Be 'josnez'
        }

        It 'keeps at most 40 characters' {
            $result = ConvertTo-Key -Text ('Ab-' * 20)

            $result.Length | Should-Be 40
            $result | Should-Be ('ab' * 20)
        }
    }
}

Describe 'Select-StableSample' -Tag 'Unit', 'Core' {

    BeforeAll {
        $script:Pool = @(1..20 | ForEach-Object { 'person{0:d2}' -f $_ })
    }

    Context 'Core Functionality' {

        It 'samples <Group> from a fixed pool as <Expected>' -ForEach @(
            @{ Group = 'Project-Atlas'; Expected = 'person13,person18,person14,person08' }
            @{ Group = 'Sample-Group'; Expected = 'person20,person19,person17,person04,person07,person02,person03' }
            @{ Group = 'Ops'; Expected = 'person06,person01,person12' }
        ) {
            $members = @(Select-StableSample -GroupKey $Group -Pool $script:Pool)

            $members | Should-BeCollection -Count ($Expected.Split(',').Count)
            $members -join ',' | Should-Be $Expected
        }

        It 'takes three to eight members, as the hash of the group decides' {
            $sizes = @(foreach ($index in 1..60) {
                    $group = 'group{0}' -f $index
                    $members = @(Select-StableSample -GroupKey $group -Pool $script:Pool)
                    $members.Count | Should-Be (3 + ((Get-StableHash -Text $group) % 6))
                    $members.Count
                })

            ($sizes | Measure-Object -Minimum).Minimum | Should-Be 3
            ($sizes | Measure-Object -Maximum).Maximum | Should-Be 8
        }

        It 'moves at most one existing member when a person joins the pool' {
            # The property that replaced indexing by position: a new person enters a group only where
            # their own hash lands among its first few, and then only the last member leaves.
            $grown = $script:Pool + 'newcomer'
            $moved = 0
            foreach ($index in 1..60) {
                $group = 'group{0}' -f $index
                $before = @(Select-StableSample -GroupKey $group -Pool $script:Pool)
                $after = @(Select-StableSample -GroupKey $group -Pool $grown)
                $left = @($before | Where-Object { $after -notcontains $_ })
                $joined = @($after | Where-Object { $before -notcontains $_ })

                $left.Count | Should-BeLessThanOrEqual 1
                if ($left.Count -eq 1) {
                    $joined | Should-BeCollection -Count 1
                    $joined[0] | Should-Be 'newcomer'
                    $left[0] | Should-Be $before[-1]
                    $moved++
                } else {
                    $joined | Should-BeCollection -Count 0
                }
            }
            # Some group must take the newcomer, or this proved nothing about the case that matters.
            $moved | Should-BeGreaterThan 0
        }

        It 'returns the whole pool when it is smaller than the sample, and nothing for an empty pool' {
            @(Select-StableSample -GroupKey 'Sample-Group' -Pool 'a', 'b') | Should-BeCollection -Count 2
            @(Select-StableSample -GroupKey 'Sample-Group' -Pool @()) | Should-BeCollection -Count 0
        }
    }
}

Describe 'Write-SeedCsv' -Tag 'Unit', 'Core' {

    BeforeEach {
        $script:Target = Join-Path -Path $TestDrive -ChildPath 'Seed.csv'
        if (Test-Path -LiteralPath $script:Target) {
            Remove-Item -LiteralPath $script:Target
        }
    }

    Context 'Core Functionality' {

        It 'writes UTF-8 with a byte order mark, quoted fields and CRLF line endings' {
            $rows = @(
                [ordered]@{ Key = 'jose'; Name = "Jos$([char]0x00E9)" }
                [ordered]@{ Key = 'ann'; Name = 'Ann, "A."' }
            )

            Write-SeedCsv -LiteralPath $script:Target -Row $rows

            $bytes = [System.IO.File]::ReadAllBytes($script:Target)
            $bytes[0..2] -join ',' | Should-Be '239,187,191'
            $text = [System.Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3)
            $expected = "`"Key`",`"Name`"`r`n`"jose`",`"Jos$([char]0x00E9)`"`r`n`"ann`",`"Ann, `"`"A.`"`"`"`r`n"
            [string]::Equals($text, $expected, [System.StringComparison]::Ordinal) | Should-BeTrue
        }

        It 'writes the same bytes for hashtables and for objects' {
            $other = Join-Path -Path $TestDrive -ChildPath 'Other.csv'

            Write-SeedCsv -LiteralPath $script:Target -Row @([ordered]@{ Key = 'a'; Name = 'A' })
            Write-SeedCsv -LiteralPath $other -Row @([PSCustomObject]@{ Key = 'a'; Name = 'A' })

            $first = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:Target))
            $first | Should-Be ([Convert]::ToBase64String([System.IO.File]::ReadAllBytes($other)))
        }

        It 'writes nothing under -WhatIf' {
            Write-SeedCsv -LiteralPath $script:Target -Row @([ordered]@{ Key = 'a' }) -WhatIf

            Test-Path -LiteralPath $script:Target | Should-BeFalse
        }
    }
}

Describe 'Seed generator <Name>' -Tag 'Unit', 'Contract' -ForEach $script:Generator {

    BeforeAll {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($LiteralPath, [ref]$null, [ref]$null)
        $script:Defined = @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.FunctionDefinitionAst]
                }, $true) | ForEach-Object { $_.Name })
        $script:DotSourced = @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and
                    $node.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot
                }, $true) | ForEach-Object { $_.Extent.Text })
        $script:PairHashes = @($ast.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and
                    $node.GetCommandName() -eq 'Get-StableHash' -and
                    $node.Extent.Text -match '\|'
                }, $true) | ForEach-Object { '{0}: {1}' -f $_.Extent.StartLineNumber, $_.Extent.Text })
        $script:OtherWriters = @($ast.FindAll({
                    param($node)
                    ($node -is [System.Management.Automation.Language.CommandAst] -and
                        $node.GetCommandName() -in 'Export-Csv', 'Out-File', 'Set-Content', 'Add-Content') -or
                    ($node -is [System.Management.Automation.Language.InvokeMemberExpressionAst] -and
                        $node.Member.Extent.Text -match '^Write')
                }, $true) | ForEach-Object { '{0}: {1}' -f $_.Extent.StartLineNumber, $_.Extent.Text })
    }

    It 'dot-sources the shared helper file' {
        @($script:DotSourced | Where-Object { $_ -match 'Core\\Tools\\SeedGeneratorHelper\.ps1' }) |
            Should-BeCollection -Count 1
    }

    It 'defines no copy of <Helper> of its own' -ForEach @(
        @{ Helper = 'Get-StableHash' }
        @{ Helper = 'ConvertTo-Key' }
        @{ Helper = 'Select-StableSample' }
    ) {
        $script:Defined -contains $Helper | Should-BeFalse
    }

    It 'samples through Select-StableSample, never by sorting on a hash of its own' {
        # A hash of a pair, "<group>|<person>", is the sampling rule; outside the shared helper it
        # is a second copy of it.
        @($script:PairHashes) | Should-BeCollection -Count 0
    }

    It 'writes its files through Write-SeedCsv and no other way' {
        # Export-Csv -Encoding UTF8 writes a byte order mark on Windows PowerShell 5.1 and none on
        # PowerShell 7, so a generator that used it wrote different bytes on each.
        $script:OtherWriters | Should-BeCollection @()
    }

    It 'regenerates the committed data byte for byte' {
        # The bulk is generated, and a hand edit to it is lost the next time the tool runs.
        # Regenerating into a temporary folder catches both a hand edit and a tool change that was
        # not committed with its output, and, run on both editions, a file one of them writes
        # differently.
        $providerRoot = Split-Path -Path (Split-Path -Path $LiteralPath -Parent) -Parent
        $dataPath = Join-Path -Path $providerRoot -ChildPath 'Data'
        $temp = Join-Path -Path $TestDrive -ChildPath ([Guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $temp
        $null = & $LiteralPath -OutputPath $temp

        $written = @(Get-ChildItem -LiteralPath $temp -File)
        $written.Count | Should-BeGreaterThan 0
        $differing = @(foreach ($file in $written) {
                $regenerated = [System.IO.File]::ReadAllBytes($file.FullName)
                $committed = [System.IO.File]::ReadAllBytes((Join-Path -Path $dataPath -ChildPath $file.Name))
                if ([Convert]::ToBase64String($committed) -ne [Convert]::ToBase64String($regenerated)) {
                    $file.Name
                }
            })
        $differing | Should-BeCollection @()
    }
}

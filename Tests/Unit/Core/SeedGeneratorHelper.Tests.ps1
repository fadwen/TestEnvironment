#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Core/Tools/SeedGeneratorHelper.ps1 holds the one definition of the login key, the stable hash
    and the sampling rule that every seed generator shares. A person keeps the same login in every
    lab, and a row changed elsewhere moves no sampled membership, only while every generator uses
    that one copy; each provider samples its own pool under its own group names, so the labs'
    samples differ by design. These pin each helper's output for fixed inputs, so that a change to
    a rule fails here, and refuse a generator that defines its own copy again. The proof against
    the committed seed data is regenerating it and finding no diff.
#>

BeforeDiscovery {
    $moduleRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
    $script:Generator = @(
        foreach ($file in (Get-ChildItem -LiteralPath (Join-Path $moduleRoot 'Providers') -Filter 'New-*TestSeedData.ps1' -Recurse -File)) {
            @{ Name = $file.Name; LiteralPath = $file.FullName }
        }
    )
}

BeforeAll {
    $script:ModuleRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
    . (Join-Path $script:ModuleRoot 'Core\Tools\SeedGeneratorHelper.ps1')
}

Describe 'Get-StableHash' -Tag 'Unit', 'Core' {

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

Describe 'ConvertTo-Key' -Tag 'Unit', 'Core' {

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

Describe 'Select-StableSample' -Tag 'Unit', 'Core' {

    BeforeAll {
        $script:Pool = @(1..20 | ForEach-Object { 'person{0:d2}' -f $_ })
    }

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
}

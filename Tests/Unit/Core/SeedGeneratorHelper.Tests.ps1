#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.2.0' }

<#
    Core/Tools/SeedGeneratorHelper.ps1 holds the one definition of the key and hash helpers that
    every seed generator shares. A person keeps the same login in every lab, and the bulk
    memberships sample the same people in every provider, only while every generator derives them
    the same way, so these pin the values the committed seed data was built from and refuse a
    generator that defines its own copy again.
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

    It 'returns <Expected> for <Label>, the value the seed data was built from' -ForEach @(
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
    }

    It 'dot-sources the shared helper file' {
        @($script:DotSourced | Where-Object { $_ -match 'Core\\Tools\\SeedGeneratorHelper\.ps1' }) |
            Should-BeCollection -Count 1
    }

    It 'defines no copy of <Helper> of its own' -ForEach @(
        @{ Helper = 'Get-StableHash' }
        @{ Helper = 'ConvertTo-Key' }
    ) {
        $script:Defined -contains $Helper | Should-BeFalse
    }
}

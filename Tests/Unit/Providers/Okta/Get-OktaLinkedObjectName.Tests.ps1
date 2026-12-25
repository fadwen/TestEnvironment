#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A linked object's name must be an identifier, so the prefix is folded into it. The seed and
    the ownership proof both ask here, so a change in the rule would orphan every definition.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-OktaLinkedObjectName' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'gives <Expected> for <Name> under <Prefix>' -ForEach @(
            @{ Prefix = 'ZZ-TEST-'; Name = 'labMentor'; Expected = 'zztestLabMentor' }
            @{ Prefix = 'ZZ-TEST'; Name = 'labMentee'; Expected = 'zztestLabMentee' }
            @{ Prefix = 'OKTALAB'; Name = 'labMentor'; Expected = 'oktalabLabMentor' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Prefix = $Prefix; Name = $Name } {
                param($Prefix, $Name)
                Get-OktaLinkedObjectName -Prefix $Prefix -Name $Name
            } | Should-BeString $Expected -CaseSensitive
        }
    }
}

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'Write-TestPartialReadWarning' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'says that a part is <Consequence>' -ForEach @(
            @{
                NotFound = $false; Consequence = 'not judged after a refusal'
                Expected = "Could not read the members of 'a', so they are not judged: why"
            }
            @{
                NotFound = $true; Consequence = 'missing when it is not there'
                Expected = "Could not read the members of 'a' because it was not found, " +
                'so what the data puts there counts as missing: why'
            }
        ) {
            InModuleScope TestEnvironment -Parameters @{ NotFound = $NotFound; Expected = $Expected } {
                param($NotFound, $Expected)
                $warningArgs = @{ What = "the members of 'a'"; Reason = 'why'; NotFound = $NotFound }

                $output = @(Write-TestPartialReadWarning @warningArgs 3>&1)

                $output | Should-BeCollection -Count 1
                "$($output[0])" | Should-Be $Expected
            }
        }
    }
}

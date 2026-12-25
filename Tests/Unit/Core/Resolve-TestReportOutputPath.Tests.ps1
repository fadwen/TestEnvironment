#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

BeforeAll {
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Resolve-TestReportOutputPath' -Tag 'Unit', 'Core' {

    Context 'Parameter Validation' {

        It 'refuses a format the reports do not offer' {
            InModuleScope TestEnvironment {
                { Resolve-TestReportOutputPath -OutputFormat 'XML' -OutputPath './r.xml' } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,*'
            }
        }
    }

    Context 'Core Functionality' {

        It 'returns <Expected> for a <Format> report given <Given>' -ForEach @(
            @{ Format = 'JSON'; Given = './report.json'; Expected = './report.json' }
            @{ Format = 'CSV'; Given = '  ./csv  '; Expected = './csv' }
            @{ Format = 'HTML'; Given = "`t./r.html`n"; Expected = './r.html' }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Format = $Format; Given = $Given } {
                param($Format, $Given)
                Resolve-TestReportOutputPath -OutputFormat $Format -OutputPath $Given
            } | Should-Be $Expected
        }

        It 'returns an empty string for the console, whatever path it is given' {
            InModuleScope TestEnvironment {
                Resolve-TestReportOutputPath -OutputFormat 'Console' -OutputPath './ignored.json' | Should-Be ''
                Resolve-TestReportOutputPath -OutputFormat 'Console' | Should-Be ''
            }
        }
    }

    Context 'Error Handling' {

        It 'refuses a <Format> report whose path is <Kind>, naming -OutputPath and the format' -ForEach @(
            @{ Format = 'JSON'; Kind = 'missing'; Given = $null }
            @{ Format = 'CSV'; Kind = 'empty'; Given = '' }
            @{ Format = 'HTML'; Kind = 'only spaces'; Given = '   ' }
            @{ Format = 'JSON'; Kind = 'only a tab and a new line'; Given = "`t`n" }
        ) {
            InModuleScope TestEnvironment -Parameters @{ Format = $Format; Given = $Given } {
                param($Format, $Given)
                $resolveArgs = @{ OutputFormat = $Format; OutputPath = $Given }
                $failure = { Resolve-TestReportOutputPath @resolveArgs } |
                    Should-Throw -FullyQualifiedErrorId 'ReportOutputPathMissing,Resolve-TestReportOutputPath'
                $failure.Exception.Message | Should-Be "-OutputPath is required for the $Format format."
                $failure.CategoryInfo.Category | Should-Be 'InvalidArgument'
            }
        }
    }
}

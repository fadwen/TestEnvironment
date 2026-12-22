# The layout rules of the PowerShell standards (STY-02, STY-04 and indentation), with the settings
# the standards give for them. Tests/Invoke-ScriptAnalysis.ps1 applies them to the module's own
# code, everything outside Tests/, on top of the default rules it runs everywhere.
#
# This is not the standards' PSScriptAnalyzerSettings.psd1 at the root, for two reasons. That
# file also enables PSAvoidLongLines, which the module code does not meet yet (#78), and the
# analyzer applies a root file of that name by itself to a folder it is pointed at, so it would
# reach Tests/ as well, which has not been laid out yet (#100). When both are done, this file
# gives way to that one.
@{
    IncludeRules = @(
        'PSPlaceOpenBrace'
        'PSPlaceCloseBrace'
        'PSUseConsistentIndentation'
        'PSUseConsistentWhitespace'
    )

    Rules = @{
        PSPlaceOpenBrace = @{
            Enable = $true
            OnSameLine = $true
            NewLineAfter = $true
            IgnoreOneLineBlock = $true
        }

        PSPlaceCloseBrace = @{
            Enable = $true
            NewLineAfter = $false
            IgnoreOneLineBlock = $true
            NoEmptyLineBefore = $false
        }

        PSUseConsistentIndentation = @{
            Enable = $true
            Kind = 'space'
            IndentationSize = 4
            PipelineIndentation = 'IncreaseIndentationForFirstPipeline'
        }

        PSUseConsistentWhitespace = @{
            Enable = $true
            CheckInnerBrace = $true
            CheckOpenBrace = $true
            CheckOpenParen = $true
            CheckOperator = $true
            CheckPipe = $true
            CheckSeparator = $true
        }
    }
}

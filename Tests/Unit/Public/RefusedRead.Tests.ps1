#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A read that the service refused, in the commands that report on a seed. The provider commands behind
    them read without a try of their own, so the one in the command is what makes the refusal end them.

    The caller passes -ErrorAction SilentlyContinue and has no try, where PowerShell steps over a throw and
    goes on with the next statement. Pester runs every test inside a try, where that cannot show, so each
    call has a runspace of its own, and the provider's commands are replaced in its copy of the module.
#>

BeforeAll {
    $script:ModuleRoot = Split-Path -Path $PSScriptRoot -Parent
    foreach ($level in 1..2) { $script:ModuleRoot = Split-Path -Path $script:ModuleRoot -Parent }
}

Describe 'A refused read behind a command that reports' -Tag 'Unit', 'Safety' {

    It '<Command> with <Argument> ends on the refusal and gives no answer' -ForEach @(
        @{ Command = 'Test-TestEnvironment'; Argument = 'no argument'; Given = @{} }
        @{ Command = 'Test-TestEnvironment'; Argument = '-Wait'; Given = @{ Wait = $true } }
        @{ Command = 'Get-TestEnvironmentReport'; Argument = '-PassThru'; Given = @{ PassThru = $true } }
        @{ Command = 'Repair-TestEnvironment'; Argument = '-Confirm:$false'; Given = @{ Confirm = $false } }
    ) {
        $manifest = Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1'
        $runner = [powershell]::Create()
        try {
            $null = $runner.AddScript({
                    param($Manifest, $Command, $Given)
                    Import-Module -Name $Manifest
                    & (Get-Module -Name TestEnvironment) {
                        param($Command, $Given)
                        $script:ActiveProvider = 'Okta'
                        $script:SeedRuns = 0
                        # What a provider command does with a refused read that it does not catch itself.
                        function script:Test-OktaEnvironment {
                            [CmdletBinding()]
                            param([switch]$Quiet, [switch]$SkipMembership)
                            throw 'Okta refused the read: HTTP 503'
                            $check = New-TestEnvironmentCheck -Name 'Users' -Expected 1 -Found 0
                            $target = "org, memberships left out: $SkipMembership"
                            $answer = @{ Provider = 'Okta'; Target = $target; Check = $check; Quiet = $Quiet }
                            New-TestEnvironmentVerification @answer
                        }
                        function script:Get-OktaEnvironmentReport {
                            [CmdletBinding()]
                            param([switch]$PassThru)
                            throw 'Okta refused the read: HTTP 503'
                            if ($PassThru) { 'a report of nothing' }
                        }
                        function script:New-OktaEnvironment {
                            [CmdletBinding()]
                            param([ValidateSet('Users', 'Groups')][string[]]$Skip, [switch]$PassThru)
                            $script:SeedRuns++
                            if ($PassThru) { "a seed without $Skip" }
                        }
                        & $Command @Given -ErrorAction SilentlyContinue 6>$null
                        "seed runs: $script:SeedRuns"
                    } $Command $Given
                }).AddArgument($manifest).AddArgument($Command).AddArgument($Given)
            $output = @($runner.Invoke())

            $output | Should-BeCollection @('seed runs: 0')
            $runner.Streams.Error | Should-BeCollection -Count 1
            "$($runner.Streams.Error[0])" | Should-Be 'Okta refused the read: HTTP 503'
        } finally {
            $runner.Dispose()
        }
    }
}

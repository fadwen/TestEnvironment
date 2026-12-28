function Get-TestEnvironmentReport {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Reports what is currently seeded through the active provider
    #>

    [CmdletBinding()]
    [OutputType(
        'ADEnvironmentReport',
        'AuthentikEnvironmentReport',
        'EntraEnvironmentReport',
        'FreeIPAEnvironmentReport',
        'OktaEnvironmentReport',
        'OneLoginEnvironmentReport',
        'PingOneEnvironmentReport')]
    param()

    dynamicparam {
        return Get-TestProviderParameter -CommandName ('Get-{0}EnvironmentReport' -f $script:ActiveProvider)
    }

    begin {
        if (-not $script:ActiveProvider) {
            Write-Error 'Not connected. Run Connect-TestEnvironment -Provider <name> first.' -ErrorAction Stop
            return
        }
    }

    process {
        $target = 'Get-{0}EnvironmentReport' -f $script:ActiveProvider
        if (-not (Get-Command -Name $target -ErrorAction SilentlyContinue)) {
            Write-Error "The $($script:ActiveProvider) provider does not implement $target." -ErrorAction Stop
            return
        }

        # The try is what stops a read that is refused. Without one up the stack, a caller who passes
        # -ErrorAction SilentlyContinue has the provider command go on past it and report nothing there.
        try {
            $report = & $target @PSBoundParameters
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
        if ($null -ne $report) { $report }
    }
}

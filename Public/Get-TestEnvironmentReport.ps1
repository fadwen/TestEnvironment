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
        try {
            $target = Resolve-TestProviderCommand -NameFormat 'Get-{0}EnvironmentReport'
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    process {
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

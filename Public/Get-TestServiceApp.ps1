function Get-TestServiceApp {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Reports the bootstrapped credential and whether it still works
    #>

    [CmdletBinding()]
    [OutputType(
        'AuthentikServiceAppStatus',
        'EntraServiceAppStatus',
        'FreeIPAServiceAppStatus',
        'OktaServiceAppStatus')]
    param()

    dynamicparam {
        return Get-TestProviderParameter -CommandName ('Get-{0}ServiceApp' -f $script:ActiveProvider)
    }

    begin {
        try {
            $target = Resolve-TestProviderCommand -NameFormat 'Get-{0}ServiceApp'
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    process {
        & $target @PSBoundParameters
    }
}

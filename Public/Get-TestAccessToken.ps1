function Get-TestAccessToken {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Returns the active provider's access token and its expiry
    #>

    [CmdletBinding()]
    [OutputType(
        'AuthentikAccessToken',
        'EntraAccessToken',
        'FreeIPAAccessToken',
        'OktaAccessToken',
        'OneLoginAccessToken',
        'PingOneAccessToken',
        [string])]
    param()

    dynamicparam {
        return Get-TestProviderParameter -CommandName ('Get-{0}AccessToken' -f $script:ActiveProvider)
    }

    begin {
        try {
            $target = Resolve-TestProviderCommand -NameFormat 'Get-{0}AccessToken'
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    process {
        & $target @PSBoundParameters
    }
}

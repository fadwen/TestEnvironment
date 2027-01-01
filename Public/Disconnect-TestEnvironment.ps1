function Disconnect-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Clears the stored connection for the active provider
    #>

    # SupportsShouldProcess is declared but ShouldProcess is never called here. Both halves are
    # deliberate. Declaring it is what makes -WhatIf and -Confirm bind at all: they are optional
    # common parameters, so a wrapper that omits it rejects "-WhatIf" as an unknown parameter
    # rather than forwarding it - which is how a dispatch layer silently takes -WhatIf away from
    # every command behind it. Not calling it is what keeps the prompt in one place: the
    # provider function does the work, knows what it is about to touch, and carries its own
    # ConfirmImpact. A wrapper that prompted as well would ask twice for one action.
    [CmdletBinding(SupportsShouldProcess = $true)]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
        Justification = 'Forwards -WhatIf and -Confirm; the provider command it calls asks ShouldProcess.')]
    [OutputType(
        'ADEnvironmentDisconnectResult',
        'AuthentikDisconnectResult',
        'EntraDisconnectResult',
        'FreeIPADisconnectResult')]
    param()

    dynamicparam {
        return Get-TestProviderParameter -CommandName ('Disconnect-{0}Environment' -f $script:ActiveProvider)
    }

    begin {
        try {
            $target = Resolve-TestProviderCommand -NameFormat 'Disconnect-{0}Environment'
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    process {
        & $target @PSBoundParameters
    }
}

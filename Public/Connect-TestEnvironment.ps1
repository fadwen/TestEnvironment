function Connect-TestEnvironment {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Connects to an identity provider and makes it the one the session works against
    #>

    [CmdletBinding()]
    [OutputType('TestEnvironmentConnection')]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateSet('AD', 'Authentik', 'Entra', 'FreeIPA', 'Okta', 'OneLogin', 'PingOne')]
        [string]$Provider,

        [Parameter()]
        [switch]$PassThru
    )

    dynamicparam {
        # $Provider is not bound as a variable yet - dynamicparam runs during binding - so it is
        # read from the partially bound parameters. Before it is supplied there is nothing to
        # mirror, which is why -Provider is the parameter that has to come first.
        $chosen = $PSBoundParameters['Provider']
        if (-not $chosen) { return [System.Management.Automation.RuntimeDefinedParameterDictionary]::new() }

        # PassThru is declared statically above, and re-declaring a parameter is an error
        # rather than an override.
        return Get-TestProviderParameter -CommandName ('Connect-{0}Environment' -f $chosen) -Exclude 'PassThru'
    }

    begin {
        if (-not $script:TestEnvironmentProvider.ContainsKey($Provider)) {
            $loaded = ($script:TestEnvironmentProvider.Keys | Sort-Object) -join ', '
            $errorArgs = @{
                Message = "No provider called '$Provider' is loaded. Available: $loaded"
                ErrorId = 'TestEnvironmentProviderNotLoaded'
                Category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
                TargetObject = $Provider
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        try {
            $target = Resolve-TestProviderCommand -NameFormat 'Connect-{0}Environment' -Provider $Provider
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    process {
        # Set before connecting rather than after, because a provider's connect logic can call
        # back through the shared dispatchers and those refuse to run without it. Cleared again
        # on failure, so a half-connected session cannot masquerade as a good one and send the
        # next command somewhere unexpected.
        $script:ActiveProvider = $Provider

        # Forwarded as a splat rather than rebuilt parameter by parameter. Rebuilding means
        # every new provider parameter has to be added in two places, and the one that gets
        # forgotten fails silently by simply not being passed on.
        $forward = @{}
        foreach ($key in $PSBoundParameters.Keys) {
            if ($key -in 'Provider', 'PassThru') { continue }
            $forward[$key] = $PSBoundParameters[$key]
        }
        $forward['PassThru'] = $true

        $connection = $null
        try {
            $connection = & $target @forward
        } catch {
            $script:ActiveProvider = $null
            $PSCmdlet.ThrowTerminatingError($_)
        }

        if (-not $connection) {
            $script:ActiveProvider = $null
            $errorArgs = @{
                Message = "The $Provider provider did not return a connection."
                ErrorId = 'TestEnvironmentNoConnection'
                Category = [System.Management.Automation.ErrorCategory]::InvalidResult
                TargetObject = $Provider
            }
            $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
        }

        Write-Verbose "Connected through the $Provider provider"

        if ($PassThru) {
            $memberArguments = @{ NotePropertyName = 'Provider'; NotePropertyValue = $Provider; Force = $true }
            return ($connection | Add-Member @memberArguments -PassThru)
        }
    }
}

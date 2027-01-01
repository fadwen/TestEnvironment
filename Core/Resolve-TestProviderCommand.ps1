function Resolve-TestProviderCommand {
    <#
    .SYNOPSIS
    Finds the command of a provider that a shared command hands its work to.

    .DESCRIPTION
    Every shared command, such as New-TestEnvironment, runs the command of the same purpose of the
    provider that the session is connected to. This is the one place that says how it is found, and what
    the error is when there is no connection or the provider has no such command.

    .PARAMETER NameFormat
    The name of the command, with {0} where the name of the provider goes.

    .PARAMETER Provider
    The provider. Without it the one that the session is connected to is taken, and a session without a
    connection is an error.

    .EXAMPLE
    Resolve-TestProviderCommand -NameFormat 'New-{0}Environment'

    Returns New-OktaEnvironment in a session that is connected to Okta.

    .INPUTS
    None.

    .OUTPUTS
    System.String. The name of the command.

    .NOTES
    ERROR IDS:
    - TestEnvironmentNotConnected: the session is not connected to a provider.
    - TestEnvironmentCommandNotImplemented: the provider has no such command.

    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$NameFormat,

        [Parameter()]
        [string]$Provider
    )

    $owner = $Provider
    if (-not $owner) {
        $owner = $script:ActiveProvider
    }
    if (-not $owner) {
        $errorArgs = @{
            Message = 'Not connected. Run Connect-TestEnvironment -Provider <name> first.'
            ErrorId = 'TestEnvironmentNotConnected'
            Category = [System.Management.Automation.ErrorCategory]::ConnectionError
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }

    $commandName = $NameFormat -f $owner
    if (-not (Get-Command -Name $commandName -ErrorAction SilentlyContinue)) {
        $errorArgs = @{
            Message = "The $owner provider does not implement $commandName."
            ErrorId = 'TestEnvironmentCommandNotImplemented'
            Category = [System.Management.Automation.ErrorCategory]::NotImplemented
            TargetObject = $owner
        }
        $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord @errorArgs))
    }

    $commandName
}

function Get-TestVaultSecretName {
    <#
    .SYNOPSIS
        Gets the name under which the credential of an account is kept in a vault

    .DESCRIPTION
        The name carries the provider, the host and the account, so that the accounts of several services
        share a vault. The command that writes a record and the one that says beforehand which secret it
        will write over take the name from here.

    .PARAMETER Provider
        The provider, as Get-TestEnvironmentProvider names it

    .PARAMETER BaseUrl
        The address of the service

    .PARAMETER Account
        The user name or client ID of the account

    .INPUTS
        None.

    .OUTPUTS
        System.String.

    .EXAMPLE
        Get-TestVaultSecretName -Provider FreeIPA -BaseUrl 'https://ipa.example.com' -Account 'svc'

        Returns FreeIPAEnvironment-ipa.example.com-svc.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$Provider,

        [Parameter(Mandatory)]
        [string]$BaseUrl,

        [Parameter(Mandatory)]
        [string]$Account
    )

    '{0}Environment-{1}-{2}' -f $Provider, ([uri]$BaseUrl).Host, $Account
}

function Test-TestSecretStoreFile {
    <#
    .SYNOPSIS
    Reports whether this user's SecretStore has ever been set up

    .DESCRIPTION
    SecretStore keeps its secrets in one file per user and writes it when the store is set up,
    with a password or without one. Asking a store that was never set up for its configuration
    writes a configuration file and no store file, and then asks for a new password. So the file
    answers without that question whether there is a store.

    Only the presence of the file is read, never its content.

    .EXAMPLE
    Test-TestSecretStoreFile

    DESCRIPTION: Looks for the store file of the current user
    OUTPUT: True when the store was set up
    USE CASE: Get-TestSecretStoreState, before it asks the store for its configuration

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $path = Get-TestSecretStoreFilePath
    Write-Verbose "Looking for the SecretStore file at '$path'"
    [System.IO.File]::Exists($path)
}

function Test-TestSecretStoreFile {
    <#
    .SYNOPSIS
    Reports whether this user's SecretStore has ever been set up

    .DESCRIPTION
    SecretStore keeps its secrets in one file per user and writes it when the store is set up,
    with a password or without one. Asking a store that was never set up for its configuration
    writes a configuration file and no store file. So the file answers what the store's own
    error cannot: where nobody can be prompted, a store that was never set up and a locked one
    that is set to prompt give the same error.

    Only the presence of the file is read, never its content.

    .EXAMPLE
    Test-TestSecretStoreFile

    DESCRIPTION: Looks for the store file of the current user
    OUTPUT: True when the store was set up
    USE CASE: Get-TestSecretStoreState, when the store answered that it could not prompt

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

    $folders = if ((Get-TestRuntime).Platform -eq 'Windows') {
        [System.Environment]::GetFolderPath('LocalApplicationData')
        'Microsoft', 'PowerShell', 'secretmanagement', 'localstore'
    } else {
        $HOME
        '.secretmanagement', 'localstore'
    }
    $path = [System.IO.Path]::Combine([string[]](@($folders) + 'storefile'))
    Write-Verbose "Looking for the SecretStore file at '$path'"
    [System.IO.File]::Exists($path)
}

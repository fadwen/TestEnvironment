function Get-TestSecretStoreFilePath {
    <#
    .SYNOPSIS
    Gets the path of this user's SecretStore file

    .DESCRIPTION
    Builds the path of the file in which SecretStore keeps the secrets of the current user. The
    folder differs between Windows and the other platforms and is fixed by SecretStore, which has no
    command that reports it. The file exists only when the store was set up.

    .EXAMPLE
    Get-TestSecretStoreFilePath

    DESCRIPTION: Builds the path for the current user and platform
    OUTPUT: The full path of the file named storefile
    USE CASE: Test-TestSecretStoreFile, which looks whether the file exists

    .INPUTS
    None.

    .OUTPUTS
    System.String.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $folders = if ((Get-TestRuntime).Platform -eq 'Windows') {
        [System.Environment]::GetFolderPath('LocalApplicationData')
        'Microsoft', 'PowerShell', 'secretmanagement', 'localstore'
    } else {
        $HOME
        '.secretmanagement', 'localstore'
    }
    [System.IO.Path]::Combine([string[]](@($folders) + 'storefile'))
}

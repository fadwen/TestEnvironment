function Get-TestProfileFolder {
    <#
    .SYNOPSIS
        Returns the current user's profile folder

    .DESCRIPTION
        The folder the credential folder lives in. $HOME comes first, because $env:USERPROFILE
        does not exist off Windows and the module runs on both. Where $HOME is empty, as it can be
        in a service or a scheduled task, the profile folder .NET reports is used, and then
        $env:HOME. When none of the three names a folder, the function ends with an error that
        says to pass the credential path explicitly.

        It is a function of its own so that a test can give the module another profile folder
        without assigning $HOME, an automatic variable that every module in the session reads.

    .INPUTS
        None.

    .OUTPUTS
        System.String. The profile folder's path.

    .EXAMPLE
        Join-Path -Path (Get-TestProfileFolder) -ChildPath '.testenvironment'

        DESCRIPTION: Builds the path of the credential folder
        OUTPUT: The path under the user's profile
        USE CASE: Get-TestCredentialRoot

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param()

    $profileFolder = $HOME
    if ([string]::IsNullOrWhiteSpace($profileFolder)) {
        $profileFolder = [Environment]::GetFolderPath('UserProfile')
    }
    if ([string]::IsNullOrWhiteSpace($profileFolder)) {
        $profileFolder = $env:HOME
    }
    if ([string]::IsNullOrWhiteSpace($profileFolder)) {
        $exception = [System.InvalidOperationException]::new(
            'Could not determine the user profile folder. Pass -CredentialPath explicitly.')
        $category = [System.Management.Automation.ErrorCategory]::ObjectNotFound
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            $exception, 'TestProfileFolderNotFound', $category, $null)
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }

    $profileFolder
}

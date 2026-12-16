function Get-TestSecretStoreConfiguration {
    <#
    .SYNOPSIS
    Reads the configuration of the SecretStore without asking anyone for its password

    .DESCRIPTION
    Get-SecretStoreConfiguration asks for the password of a store that is locked and set to
    prompt, which is what a store is unless it is told otherwise. At a console the question
    stops the command, also when the caller passed the right password and it was about to be used.

    SecretStore asks through the host of the runspace it runs in. This function runs the cmdlet in
    a runspace of its own, whose host cannot ask, so the answer for a locked store is an error.
    Whether the store is open is kept for the process and not for the runspace, so a store this
    session opened is read as open there too.

    An error of the cmdlet ends the function and keeps its exception.

    .EXAMPLE
    Get-TestSecretStoreConfiguration

    DESCRIPTION: Reads the configuration of the store of the current user
    OUTPUT: What Get-SecretStoreConfiguration returns, with Authentication and Interaction
    USE CASE: Get-TestSecretStoreState, which decides from it whether the store is locked

    .INPUTS
    None.

    .OUTPUTS
    System.Object. The configuration object of SecretStore.

    .NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param()

    # The path of the loaded copy, because another one would be another assembly, and one that does
    # not know that this session opened the store.
    $module = 'Microsoft.PowerShell.SecretStore'
    $loaded = @(Get-Module -Name $module)
    if ($loaded.Count -gt 0) {
        $module = $loaded[0].Path
    }

    $failure = $null
    $configuration = $null
    $shell = [powershell]::Create()
    try {
        $null = $shell.AddCommand('Import-Module').AddParameter('Name', $module).AddParameter('ErrorAction', 'Stop')
        $null = $shell.AddStatement().AddCommand('Get-SecretStoreConfiguration').AddParameter('ErrorAction', 'Stop')
        $configuration = @($shell.Invoke())
        if ($shell.Streams.Error.Count -gt 0) {
            $failure = $shell.Streams.Error[0]
        }
    } catch {
        # An error that stopped the runspace arrives inside the exception of Invoke.
        $inner = $_.Exception.InnerException
        $failure = if ($inner -is [System.Management.Automation.RuntimeException]) { $inner.ErrorRecord } else { $_ }
    } finally {
        $shell.Dispose()
    }

    if ($null -ne $failure) {
        $PSCmdlet.ThrowTerminatingError($failure)
    }

    $configuration
}

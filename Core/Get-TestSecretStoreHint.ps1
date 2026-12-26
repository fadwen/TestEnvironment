function Get-TestSecretStoreHint {
    <#
    .SYNOPSIS
        Gets the sentence that tells a reader to add -UseSecretStore, where it is needed

    .DESCRIPTION
        A message about a credential record that is missing, unreadable or old ends with the command
        that writes it again. Off Windows that command is refused without -UseSecretStore, so the
        advice alone leads to a second error. This gives the sentence to put behind it there, with
        a space in front, and an empty string on Windows, where the command works as it is.

    .INPUTS
        None.

    .OUTPUTS
        System.String.

    .EXAMPLE
        Write-Warning ('Connect once with -SaveSecret to store it.' + (Get-TestSecretStoreHint))

        DESCRIPTION: Completes a piece of advice for the platform the reader is on
        OUTPUT: The advice on Windows, and the advice with -UseSecretStore anywhere else
        USE CASE: Every message that names a command which saves a secret

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param()

    if ((Get-TestRuntime).Platform -eq 'Windows') { return '' }

    # The command is named and not called "it": the advice in front can end with something else.
    $advice = ' Add -UseSecretStore to the command that saves the secret'
    "$advice, because this platform cannot encrypt a credential record."
}

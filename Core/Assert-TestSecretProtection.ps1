function Assert-TestSecretProtection {
    <#
    .SYNOPSIS
        Fails where a secret would have to be written to disk without encryption

    .DESCRIPTION
        A credential record holds its secret encrypted with DPAPI, which only Windows has, or
        points at a SecretStore vault that holds it. Off Windows the vault is therefore the only
        place a secret can go, and this ends with an error when -UseSecretStore was not asked for.

        Protect-TestSecret refuses such a secret as well, so nothing unencrypted is ever written.
        A command that is about to create an account, or to change a password, calls this before it
        changes anything: refused at the end, the account would exist and nobody would have its
        credential.

        The error ends this function alone. A caller without a try around the call goes on after it,
        so a command that has none catches the error and passes it on.

    .PARAMETER UseSecretStore
        The secret goes to a SecretStore vault, which encrypts it on every platform.

    .INPUTS
        None.

    .OUTPUTS
        None. The function either returns nothing or ends with an error.

    .EXAMPLE
        Assert-TestSecretProtection -UseSecretStore:$UseSecretStore

        DESCRIPTION: Checks that the secret of a new account can be stored
        OUTPUT: Nothing on Windows or with -UseSecretStore, and an error otherwise
        USE CASE: The first step of a bootstrap

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter()]
        [switch]$UseSecretStore
    )

    if ($UseSecretStore -or (Get-TestRuntime).Platform -eq 'Windows') { return }

    $message = ('A secret can be encrypted in a credential record on Windows only, so this one was not saved. ' +
        'Pass -UseSecretStore to keep it in a SecretStore vault, which works on every platform.')
    $errorArgs = @{ ErrorId = 'TestSecretNotEncryptable'; Category = 'NotImplemented' }
    $PSCmdlet.ThrowTerminatingError((New-TestErrorRecord -Message $message @errorArgs))
}

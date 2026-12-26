function Assert-TestSecretProtection {
    <#
    .SYNOPSIS
        Fails where a secret would have to be written to disk without encryption

    .DESCRIPTION
        A credential record holds its secret encrypted with DPAPI, which only Windows has, or
        points at a SecretStore vault that holds it. Off Windows the vault is therefore the only
        place a secret can go, and this ends with an error when -UseSecretStore was not asked for.
        It ends with one on Windows as well when DPAPI does not work there, for example in a
        session whose user profile is not loaded.

        The private key of the Entra service app is a secret of the same kind. It goes to the
        certificate store and not to the record, and Windows encrypts it there with DPAPI too. On
        Linux .NET keeps that store as files that hold the key unencrypted.

        The check is Protect-TestSecret itself, given a value that nobody needs. It is what the
        record is written with later, so a secret that passes here can be saved, and a second list
        of the places where it cannot is not needed.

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
        OUTPUT: Nothing where a secret can be encrypted or with -UseSecretStore, and an error otherwise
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

    if ($UseSecretStore) { return }

    $probe = [System.Security.SecureString]::new()
    try {
        $probe.AppendChar('x')
        $null = Protect-TestSecret -Secret $probe
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    } finally {
        $probe.Dispose()
    }
}

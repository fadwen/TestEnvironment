function Get-TestSecretStoreState {
    <#
    .SYNOPSIS
        Reports whether SecretStore is configured, and how, without changing it

    .DESCRIPTION
        Answering "is this store already set up" is harder than it looks, and getting it wrong
        is what makes three modules fight over one store.

        SecretStore configuration is per USER, not per vault. ADTestEnvironment,
        OktaTestEnvironment and this module all register vaults against the same physical
        store, so whatever one of them configures, the others inherit. Reconfiguring it is
        therefore never a local decision.

        The trap is that Get-SecretStoreConfiguration THROWS when the store is locked, with
        "A valid password is required to access the Microsoft.PowerShell.SecretStore vault".
        That error is itself proof a password is configured - but read as a plain failure it
        looks identical to "never configured", and the caller then tries to configure a store
        that already is one. Set-SecretStoreConfiguration answers that with a message about not
        being able to add a new password, which describes a different problem entirely and
        sends you looking in the wrong place.

        A store that was never set up is not asked at all. The question would create it: SecretStore
        asks for a new password, and gives the store the one that is typed. Test-TestSecretStoreFile
        says whether there is a store, so reading the state never prompts for a new one.

        A locked store that is set to prompt would ask for its password, also at a console.
        Get-TestSecretStoreConfiguration asks where no prompt can be shown, so the answer is the
        error of the prompt. It means locked, and the caller then opens the store with the password
        it was given or with a default one. Every other failure says nothing about
        whether the store was set up: it ends the function with SecretStore's own error, so that no
        caller configures or resets a store it could not read.

    .INPUTS
        None.

    .OUTPUTS
        TestSecretStoreState with Configured, Authentication and Locked.

    .EXAMPLE
        Get-TestSecretStoreState

        DESCRIPTION: Reports the shared store's current state
        OUTPUT: Configured=True Authentication=Password Locked=True
        USE CASE: Called by Initialize-TestSecretVault before it decides whether to configure

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType('TestSecretStoreState')]
    param()

    $state = [PSCustomObject]@{
        PSTypeName = 'TestSecretStoreState'
        Configured = $false
        Authentication = $null
        Locked = $false
    }

    if (-not (Test-TestSecretStoreFile)) {
        Write-Verbose 'SecretStore was never set up: it has no store file'
        return $state
    }

    try {
        $configuration = Get-TestSecretStoreConfiguration -ErrorAction Stop
        $state.Configured = $true
        $state.Authentication = [string]$configuration.Authentication
    } catch {
        # The two errors of a prompt that could not be shown: from a host that has no prompt, such as
        # the one of a runspace, and from a session started with -NonInteractive. SecretStore
        # raises the first type itself when it cannot read the file of a store without a password.
        # The assembly that raised it tells them apart: read as locked, that store would be reset.
        $fromSecretStore = $_.Exception.Source -eq 'Microsoft.PowerShell.SecretStore'
        $invalidOperation = $_.Exception -is [System.Management.Automation.PSInvalidOperationException]
        $couldNotPrompt = ($_.Exception -is [System.Management.Automation.Host.HostException] -or
            ($invalidOperation -and -not $fromSecretStore))
        $locked = $_.Exception.Message -match 'valid password is required'
        if (-not $locked -and -not $couldNotPrompt) {
            $PSCmdlet.ThrowTerminatingError($_)
        }

        # Locked, which can only be true of a store that has a password.
        $state.Configured = $true
        $state.Authentication = 'Password'
        $state.Locked = $true
        Write-Verbose 'SecretStore is configured with a password and is currently locked'
    }

    return $state
}

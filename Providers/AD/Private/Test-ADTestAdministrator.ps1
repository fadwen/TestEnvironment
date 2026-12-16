function Test-ADTestAdministrator {
    <#
    .SYNOPSIS
        Reports whether the current session is running elevated.

    .DESCRIPTION
        Wraps the WindowsPrincipal check. Connect-ADEnvironment asks it before it connects, because
        some seed steps need an elevated session.

        Returns $false rather than throwing when the identity cannot be read, so a caller
        on a non-Windows host degrades to the unelevated path instead of failing.

    .EXAMPLE
        if (-not (Test-ADTestAdministrator)) { Write-Warning 'This session is not elevated.' }

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param()

    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        $adminRole = [Security.Principal.WindowsBuiltInRole]::Administrator

        return $principal.IsInRole($adminRole)
    } catch {
        Write-Verbose "Could not determine admin status: $($_.Exception.Message)"
        return $false
    }
}

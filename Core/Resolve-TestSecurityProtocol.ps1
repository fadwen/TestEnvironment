function Resolve-TestSecurityProtocol {
    <#
    .SYNOPSIS
    Resolves the TLS protocols a Windows PowerShell session needs to reach the providers.

    .DESCRIPTION
    Takes the current value of [System.Net.ServicePointManager]::SecurityProtocol and returns
    the value the session should have. The caller assigns the result; this function changes
    nothing.

    SystemDefault is returned unchanged. It means the operating system chooses the protocols,
    which on a current Windows includes TLS 1.2 and TLS 1.3. Its numeric value is 0, so adding
    Tls12 to it with -bor gives Tls12 alone and restricts every later request in the session
    to TLS 1.2.

    A value that names specific protocols and does not include Tls12 is returned with Tls12
    added and nothing removed. That is the case of an older .NET Framework, whose default of
    Ssl3 and Tls cannot reach Entra, Okta or any other provider.

    A value that already includes Tls12 is returned unchanged.

    .PARAMETER Current
    The current value of [System.Net.ServicePointManager]::SecurityProtocol.

    .EXAMPLE
    Resolve-TestSecurityProtocol -Current ([System.Net.ServicePointManager]::SecurityProtocol)

    Returns the value the session should have: the current one, with Tls12 added only when
    specific protocols are named and Tls12 is not among them.

    .EXAMPLE
    Resolve-TestSecurityProtocol -Current ([System.Net.SecurityProtocolType]'Ssl3, Tls')

    Returns Ssl3, Tls, Tls12.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    System.Net.SecurityProtocolType. The value to assign to SecurityProtocol.
    #>
    [CmdletBinding()]
    [OutputType([System.Net.SecurityProtocolType])]
    param(
        [Parameter(Mandatory)]
        [System.Net.SecurityProtocolType]$Current
    )

    $tls12 = [System.Net.SecurityProtocolType]::Tls12

    if ($Current -eq [System.Net.SecurityProtocolType]::SystemDefault) {
        return $Current
    }

    if (($Current -band $tls12) -eq $tls12) {
        return $Current
    }

    $Current -bor $tls12
}

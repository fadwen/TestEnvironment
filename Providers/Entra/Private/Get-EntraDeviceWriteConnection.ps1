function Get-EntraDeviceWriteConnection {
    <#
    .SYNOPSIS
        Gets the connection that may create devices and set their owners, or nothing

    .DESCRIPTION
        Microsoft Graph creates a device and adds a registered owner to one only for a signed-in
        person: both requests support the delegated Directory.AccessAsUser.All and no application
        permission at all, and Device.ReadWrite.All granted to an application covers reading,
        updating and deleting a device but not creating one. So the service app cannot seed
        devices, whatever it is granted, and every create is refused with
        Authorization_RequestDenied.

        A connection made with -Interactive already acts as a person, and is returned when its
        token holds Directory.AccessAsUser.All, as one made with -FullAccess does. A token whose
        scopes could not be read is returned too, so an unknown answer attempts the step rather
        than skips it. One made as the service app with -DeviceSignIn carries a second,
        delegated session for these two requests only, and that is returned. Any other
        connection gets $null, and the caller skips the device writes rather than send requests
        Graph will refuse.

        Whether the signed-in person may do it is still theirs: Graph asks for Intune
        Administrator, Windows 365 Administrator or a role above them.

    .PARAMETER Connection
        The connection to look at. Defaults to the module's current one.

    .EXAMPLE
        Get-EntraDeviceWriteConnection -Connection $connection

        DESCRIPTION: Picks the connection the device step sends its creates with
        OUTPUT: The delegated connection, or $null when the session has none
        USE CASE: Called by New-EntraDevice and by New-EntraEnvironment before the Devices step

    .INPUTS
        None.

    .OUTPUTS
        System.Collections.Hashtable, or nothing.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [hashtable]$Connection
    )

    $activeConnection = $Connection
    if (-not $activeConnection) { $activeConnection = Get-EntraConnection }

    if ($activeConnection.ContainsKey('AuthMode') -and $activeConnection['AuthMode'] -eq 'DeviceCode') {
        $scopes = @()
        if ($activeConnection.ContainsKey('TokenRoles')) { $scopes = @($activeConnection['TokenRoles']) }
        if ($scopes.Count -eq 0 -or $scopes -contains 'Directory.AccessAsUser.All') {
            return $activeConnection
        }
        return $null
    }
    if ($activeConnection.ContainsKey('DeviceSession') -and $null -ne $activeConnection['DeviceSession']) {
        return $activeConnection['DeviceSession']
    }
    return $null
}

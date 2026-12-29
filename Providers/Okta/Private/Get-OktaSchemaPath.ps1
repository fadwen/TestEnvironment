function Get-OktaSchemaPath {
    <#
    .SYNOPSIS
        Resolves the schema path for a user type

    .DESCRIPTION
        Every Okta user type has its own schema, and the only reliable way to reach a non-default
        one is the link on the type object. The schema id is not derivable from the type id, so
        there is nothing to construct by hand - it has to be looked up.

        The default type is the exception: its schema really does live at a fixed path, which is
        why almost every script only ever touches that one and silently misses the rest.

        A type of the seed's name that is not proved to be the seed's is refused, because the
        caller writes attributes into the schema and teardown deletes them from it. The name is
        built from the prefix of the connection, the one the proof reads.

    .PARAMETER UserTypeKey
        The CSV user type key, for example Contractor. Empty or absent means the default type.

    .INPUTS
        None.

    .OUTPUTS
        String path to the schema

    .EXAMPLE
        Get-OktaSchemaPath

        Returns the default user schema path

    .EXAMPLE
        Get-OktaSchemaPath -UserTypeKey 'Contractor'

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$UserTypeKey
    )

    if ([string]::IsNullOrWhiteSpace($UserTypeKey)) {
        return '/api/v1/meta/schemas/user/default'
    }

    $connection = Get-OktaConnection
    $typeName = Get-OktaUserTypeName -Prefix $connection.Prefix -UserTypeKey $UserTypeKey
    $match = @(Get-OktaSeededObject -Type UserTypes -Connection $connection |
            Where-Object { $_.name -eq $typeName })

    if ($match.Count -eq 0) {
        $message = ("No user type '$typeName' is proved to be the seed's, so its schema is not written. " +
            'If none exists, run New-OktaUserType. If one does, it is somebody else''s: rename or ' +
            'delete it by hand.')
        # An id of its own, because a teardown takes this answer as done and no other failure.
        throw [System.Management.Automation.ErrorRecord]::new(
            [System.InvalidOperationException]::new($message), 'OktaUserTypeNotSeeded',
            [System.Management.Automation.ErrorCategory]::ObjectNotFound, $typeName)
    }

    if (-not $match[0]._links -or -not $match[0]._links.schema -or -not $match[0]._links.schema.href) {
        throw "User type '$typeName' exposes no schema link."
    }

    return ([uri]$match[0]._links.schema.href).AbsolutePath
}

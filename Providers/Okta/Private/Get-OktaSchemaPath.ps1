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
        caller writes attributes into the schema and teardown deletes them from it.

    .PARAMETER UserTypeKey
        The CSV user type key, for example Contractor. Empty or absent means the default type.

    .PARAMETER Prefix
        The connection prefix, used to build the type's API name

    .INPUTS
        None.

    .OUTPUTS
        String path to the schema

    .EXAMPLE
        Get-OktaSchemaPath -Prefix 'OKTALAB'

        Returns the default user schema path

    .EXAMPLE
        Get-OktaSchemaPath -UserTypeKey 'Contractor' -Prefix 'OKTALAB'

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string]$UserTypeKey,

        [Parameter(Mandatory = $true)]
        [string]$Prefix
    )

    if ([string]::IsNullOrWhiteSpace($UserTypeKey)) {
        return '/api/v1/meta/schemas/user/default'
    }

    $typeName = Get-OktaUserTypeName -Prefix $Prefix -UserTypeKey $UserTypeKey
    $match = @(Get-OktaSeededObject -Type UserTypes -Connection (Get-OktaConnection) |
            Where-Object { $_.name -eq $typeName })

    if ($match.Count -eq 0) {
        throw ("No seeded user type '$typeName' exists, so its schema cannot be reached. Run " +
            'New-OktaUserType first.')
    }

    if (-not $match[0]._links -or -not $match[0]._links.schema -or -not $match[0]._links.schema.href) {
        throw "User type '$typeName' exposes no schema link."
    }

    return ([uri]$match[0]._links.schema.href).AbsolutePath
}

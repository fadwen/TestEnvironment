function Select-OktaSeededObject {
    <#
    .SYNOPSIS
    Picks the seeded object a seed step may reuse, and refuses somebody else's.

    .DESCRIPTION
    A seed step that finds its name taken reuses the object, which makes it teardown's to delete.
    This returns the object when it is proved to be the seed's, returns nothing when the name is
    free, and fails when the name belongs to an object the proof does not cover, so the step
    reports it and leaves it as it is.

    .PARAMETER Type
    The kind of object.

    .PARAMETER Name
    The name the step is about to create.

    .PARAMETER Existing
    The objects of the type that Okta lists.

    .PARAMETER Connection
    The connection, for its Prefix and what else Test-OktaSeededObject reads from it.

    .PARAMETER SeededGroupId
    The ids of the groups proved to be the seed's, which a group rule is judged by. Looked up when
    it is not given.

    .EXAMPLE
    Select-OktaSeededObject -Type EventHooks -Name $name -Existing $hooks -Connection $connection

    Returns the seeded hook of that name, or nothing when there is none.

    .INPUTS
    None.

    .OUTPUTS
    System.Management.Automation.PSCustomObject. The object to reuse, or nothing.

    .NOTES
    AUTHOR:
    - Author: Jeffrey Stuhr
    - Blog: https://techbyjeff.net
    - LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    - Bluesky: https://bsky.app/profile/techbyjeff.net
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet(
            'EventHooks', 'TrustedOrigins', 'Policies', 'NetworkZones', 'GroupRules', 'UserTypes', 'Groups',
            'Apps')]
        [string]$Type,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [AllowNull()]
        [object[]]$Existing,

        [Parameter(Mandatory)]
        [hashtable]$Connection,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$SeededGroupId
    )

    $proofArgs = @{ Type = $Type; Connection = $Connection }
    if ($PSBoundParameters.ContainsKey('SeededGroupId')) {
        $proofArgs['SeededGroupId'] = $SeededGroupId
    }

    $namePath = if ($script:OktaNamePath.ContainsKey($Type)) { $script:OktaNamePath[$Type] } else { 'name' }
    $sameName = @($Existing | Where-Object {
            $null -ne $_ -and (Get-OktaObjectProperty -InputObject $_ -Path $namePath) -eq $Name
        })
    foreach ($item in $sameName) {
        if (Test-OktaSeededObject -InputObject $item @proofArgs) {
            return $item
        }
    }

    if ($sameName.Count -gt 0) {
        $message = ('an object of that name already exists and was not created by the seed. ' +
            'It was left as it is.')
        $exception = [System.InvalidOperationException]::new($message)
        $category = [System.Management.Automation.ErrorCategory]::ResourceExists
        $errorRecord = [System.Management.Automation.ErrorRecord]::new(
            $exception, 'OktaObjectNotSeeded', $category, $Name)
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }
}

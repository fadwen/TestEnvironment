function Get-TestReplacedSecret {
    <#
    .SYNOPSIS
        Gets the vault secret that only the credential record about to be replaced names

    .DESCRIPTION
        A record that keeps its secret in a vault is the only thing that names it. A new record written
        over it leaves the old secret in the vault, where nothing finds it again, unless the new secret
        went to the same place. This function reads the old record and says what is to happen to its
        secret:

        - Overwrite: the new secret is stored in its place, so there is nothing to remove.
        - Remove: it is another secret, and it is removed once the new record is written.
        - Leave: the record does not say that it belongs to this service, so its secret can be somebody
          else's. It is not removed.

        Nothing is returned when there is no record, when it is not JSON, and when it names no secret in a
        vault. A file that is there and cannot be read ends the function, and so does a vault that cannot
        be looked up: taken for another vault, the secret just stored would be removed as the old one. A
        command therefore calls this before it changes anything.

    .PARAMETER Path
        The record that is about to be replaced

    .PARAMETER ServiceField
        The field that names the service, such as baseUrl

    .PARAMETER ServiceValue
        What that field holds in a record of this service

    .PARAMETER VaultName
        The vault that the new secret goes to. Left out when it is not kept in a vault.

    .PARAMETER SecretName
        The name of the new secret in that vault. Left out when it is not known yet, because it holds the
        ID of an account that is not made: it is then a name of its own.

    .INPUTS
        None.

    .OUTPUTS
        TestReplacedSecret with VaultName, SecretName, Action and Consequence, which says what happens to
        the secret in words that can follow the question of ShouldProcess. Nothing when no secret is named.

    .EXAMPLE
        $service = @{ ServiceField = 'baseUrl'; ServiceValue = $connection.BaseUrl }
        Get-TestReplacedSecret -Path $recordPath @service

        Gets the secret that is left behind when the new credential is kept in the record itself.
    #>
    [CmdletBinding()]
    [OutputType('TestReplacedSecret')]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$ServiceField,

        [Parameter(Mandatory)]
        [string]$ServiceValue,

        [Parameter()]
        [AllowEmptyString()]
        [string]$VaultName,

        [Parameter()]
        [AllowEmptyString()]
        [string]$SecretName
    )

    try {
        $bytes = [System.IO.File]::ReadAllBytes($PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path))
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.IO.FileNotFoundException] -or $cause -is [System.IO.DirectoryNotFoundException]) {
            return
        }
        $PSCmdlet.ThrowTerminatingError($_)
    }

    $record = $null
    try {
        # A UTF-8 byte order mark is legal in a file and not in JSON, as Import-TestCredentialRecord says.
        $text = [System.Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
        $record = ConvertFrom-Json -InputObject $text -ErrorAction Stop
    } catch {
        # The caller has decided that such a file may be written over.
        Write-Verbose "The previous record '$Path' names no secret: $(Get-TestErrorMessage -ErrorRecord $_)"
    }

    $field = @{}
    foreach ($name in 'vaultName', 'secretName', $ServiceField) {
        $property = if ($null -ne $record) { $record.PSObject.Properties[$name] } else { $null }
        $field[$name] = if ($null -ne $property) { [string]$property.Value } else { '' }
    }
    if (-not ($field['vaultName'] -and $field['secretName'])) { return }

    $isOverwritten = $false
    if ($VaultName -and $SecretName) {
        $sameArgs = @{
            VaultName = $VaultName
            SecretName = $SecretName
            OtherVaultName = $field['vaultName']
            OtherSecretName = $field['secretName']
        }
        try {
            $isOverwritten = Test-TestSameVaultSecret @sameArgs
        } catch {
            $PSCmdlet.ThrowTerminatingError($_)
        }
    }

    $isSameService = [string]::Equals($field[$ServiceField].TrimEnd('/'), $ServiceValue.TrimEnd('/'),
        [System.StringComparison]::OrdinalIgnoreCase)
    $secretText = "the secret '$($field['secretName'])' of the previous record in vault '$($field['vaultName'])'"
    $action = 'Leave'
    $consequence = "and leave $secretText, which no record names any more"
    if ($isOverwritten) {
        $action = 'Overwrite'
        $consequence = "and write over $secretText"
    } elseif ($isSameService) {
        $action = 'Remove'
        $consequence = "and remove $secretText"
    }

    [PSCustomObject]@{
        PSTypeName = 'TestReplacedSecret'
        VaultName = $field['vaultName']
        SecretName = $field['secretName']
        Action = $action
        Consequence = $consequence
    }
}

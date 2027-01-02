function New-ADTestOU {
    <#
    .SYNOPSIS
        Creates an Active Directory OU with WhatIf support

    .DESCRIPTION
        Helper function to create OUs with consistent error handling and WhatIf support. A unit that
        could not be created is answered with a record whose Action is Failed, and one that could not
        be looked up with LookupFailed, because it may be there. Neither is an error: the caller
        decides when it is reported, so a caller that makes several units tries them all.

    .PARAMETER Name
        Name of the OU to create

    .PARAMETER Path
        Parent path where the OU should be created

    .PARAMETER Description
        Description for the OU

    .PARAMETER Unprotected
        Creates the OU without accidental deletion protection.

        New-ADOrganizationalUnit turns that protection on by default, and a protected child
        blocks a recursive delete of its parent. Pass this for OUs that a teardown is
        expected to remove as part of a subtree - the edge case tree is the case that needs
        it. Left off, the behaviour is unchanged: the OU is protected.

    .EXAMPLE
        New-ADTestOU -Name "TestUsers" -Path "DC=contoso,DC=com" -Description "Test user accounts"

        DESCRIPTION: Creates a protected OU
        OUTPUT: Hashtable with Success, Action, Message and DistinguishedName

    .EXAMPLE
        New-ADTestOU -Name "EdgeCases" -Path $testDataOU -Description "Disposable" -Unprotected

        DESCRIPTION: Creates an OU a recursive teardown can remove
        OUTPUT: Hashtable with Success, Action, Message and DistinguishedName

    .INPUTS
        None.

    .OUTPUTS
        System.Collections.Hashtable

        Success, Action ('Created', 'Skipped', 'WhatIf', 'Failed' or 'LookupFailed'), Message, and
        DistinguishedName. Message has no period at its end, so a caller can add a sentence to it.
        DistinguishedName is returned whatever the action, so a caller that needs the path does not
        have to rebuild it. Exception is there as well when Success is false. WhatIf is also the
        answer for a unit that the caller declined under -Confirm.

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding(SupportsShouldProcess = $true)]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Description,

        [Parameter()]
        [switch]$Unprotected
    )

    $fullPath = "OU=$Name,$Path"

    try {
        $adOrganizationalUnitArgs = @{
            Filter = "DistinguishedName -eq '$fullPath'"
            ErrorAction = 'Stop'
        }
        $existingUnit = Get-ADOrganizationalUnit @adOrganizationalUnitArgs
    } catch {
        return @{
            Success = $false; Action = 'LookupFailed'
            Message = ("Could not look up OU '$Name', so it is not known whether it exists: " +
                (Get-TestErrorMessage -ErrorRecord $_))
            DistinguishedName = $fullPath; Exception = $_.Exception
        }
    }

    try {
        if (-not $existingUnit) {
            if ($PSCmdlet.ShouldProcess($fullPath, "Create OU")) {
                $ouParam = @{
                    Name = $Name
                    Path = $Path
                    Description = $Description

                    # Every object this module creates carries the seed tag here, including the
                    # containers. adminDescription is base schema and on top, so one attribute
                    # covers organisational units, users, computers and groups alike.
                    OtherAttributes = @{ adminDescription = (Get-ADTestSeedMarker).Tag }
                    ErrorAction = 'Stop'
                }

                if ($Unprotected) {
                    $ouParam['ProtectedFromAccidentalDeletion'] = $false
                }

                New-ADOrganizationalUnit @ouParam
                Write-Verbose "Created OU: $Name"
                return @{
                    Success = $true; Action = 'Created'
                    Message = "OU created: $Name"; DistinguishedName = $fullPath
                }
            } else {
                return @{
                    Success = $true; Action = 'WhatIf'
                    Message = "Would create OU: $Name"; DistinguishedName = $fullPath
                }
            }
        } else {
            Write-Verbose "OU already exists: $Name"
            return @{
                Success = $true; Action = 'Skipped'
                Message = "OU already exists: $Name"; DistinguishedName = $fullPath
            }
        }
    } catch {
        return @{
            Success = $false; Action = 'Failed'
            Message = "Failed to create OU '$Name': $(Get-TestErrorMessage -ErrorRecord $_)"
            DistinguishedName = $fullPath; Exception = $_.Exception
        }
    }
}

function Test-ADTestPrerequisite {
    <#
    .SYNOPSIS
        Tests prerequisites for AD test data operations

    .DESCRIPTION
        Verifies that required modules are available, domain connectivity exists,
        and data files are present

    .PARAMETER CheckDataFiles
        Also verify that required CSV data files exist

    .INPUTS
        None.

    .OUTPUTS
        System.Boolean. $true when every check passed. Otherwise one error is written for each
        check that failed, then $false is returned; under ErrorAction Stop the first failed check
        ends the call with its error and nothing is returned.

    .EXAMPLE
        if (-not (Test-ADTestPrerequisite)) {
            throw "Prerequisites not met"
        }

        Stops a script when the ActiveDirectory module or the domain is not available.

    .NOTES
        Author: Jeffrey Stuhr
    #>

    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [switch]$CheckDataFiles
    )

    $issues = [System.Collections.Generic.List[string]]::new()

    # Check AD module
    try {
        Import-Module ActiveDirectory -ErrorAction Stop -Verbose:$false
        Write-Verbose "Active Directory module loaded successfully"
    } catch {
        $issues.Add("Active Directory PowerShell module not available: $($_.Exception.Message)")
    }

    # Check domain connectivity
    try {
        $domain = Get-ADTestDomain
        Write-Verbose "Domain connectivity verified: $($domain.DNSName)"
    } catch {
        $issues.Add("Domain connectivity failed: $($_.Exception.Message)")
    }

    # Check data files if requested
    if ($CheckDataFiles) {
        try {
            $dataPath = Get-ADTestDataPath
            $requiredFiles = @("ADUsers.csv", "ADDevices.csv", "ADSecurityGroups.csv")

            foreach ($file in $requiredFiles) {
                $filePath = Join-Path -Path $dataPath -ChildPath $file
                if (-not (Test-Path -LiteralPath $filePath)) {
                    $issues.Add("Required data file missing: $filePath")
                }
            }
        } catch {
            $issues.Add("Data path validation failed: $($_.Exception.Message)")
        }
    }

    if ($issues.Count -gt 0) {
        foreach ($issue in $issues) {
            Write-Error $issue
        }
        return $false
    }

    return $true
}

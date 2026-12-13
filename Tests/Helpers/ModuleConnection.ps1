function Save-TestModuleConnection {
    <#
    .SYNOPSIS
    Saves every provider connection held in the module's scope.

    .DESCRIPTION
    A suite that sets $script:EntraConnection or any other provider connection inside
    InModuleScope changes the one module the whole run shares. The run is shuffled, so whatever
    the suite leaves there is met by a random suite after it. This reads every module-scope
    variable whose name ends in Connection, so that Restore-TestModuleConnection can put back
    exactly what was there, including a variable that did not exist yet.

    .EXAMPLE
    $script:SavedModuleConnection = Save-TestModuleConnection

    Saves the connections in a test file's top-level BeforeAll.

    .INPUTS
    None.

    .OUTPUTS
    System.Collections.Hashtable. The value of each connection variable, by name.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $module = Get-Module -Name TestEnvironment
    & $module {
        $saved = @{}
        foreach ($variable in Get-Variable -Scope Script -Name '*Connection') {
            $saved[$variable.Name] = $variable.Value
        }
        $saved
    }
}


function Restore-TestModuleConnection {
    <#
    .SYNOPSIS
    Puts back the provider connections Save-TestModuleConnection saved.

    .DESCRIPTION
    Sets each saved connection variable in the module's scope to its saved value, and removes a
    connection variable the tests created that did not exist when the connections were saved.

    .PARAMETER Saved
    The hashtable Save-TestModuleConnection returned.

    .EXAMPLE
    Restore-TestModuleConnection -Saved $script:SavedModuleConnection

    Restores the connections in a test file's top-level AfterAll.

    .INPUTS
    None.

    .OUTPUTS
    None.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable]$Saved
    )

    $module = Get-Module -Name TestEnvironment
    & $module {
        param($Saved)
        foreach ($variable in @(Get-Variable -Scope Script -Name '*Connection')) {
            if (-not $Saved.ContainsKey($variable.Name)) {
                Remove-Variable -Name $variable.Name -Scope Script
            }
        }
        foreach ($name in $Saved.Keys) {
            Set-Variable -Name $name -Scope Script -Value $Saved[$name]
        }
    } $Saved
}

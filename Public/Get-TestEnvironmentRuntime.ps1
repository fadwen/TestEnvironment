function Get-TestEnvironmentRuntime {
    <#
    .EXTERNALHELP TestEnvironment-Help.xml
    .SYNOPSIS
        Reports the PowerShell the module runs on and the methods it uses because of it
    #>
    [CmdletBinding()]
    [OutputType('TestEnvironmentRuntime')]
    param()

    Get-TestRuntime
}

<#
.SYNOPSIS
    Makes the stub modules discoverable so the suites can run without RSAT.

.DESCRIPTION
    Pester cannot mock a command that does not exist. The AD provider calls the
    ActiveDirectory, GroupPolicy and DnsServer cmdlets of RSAT, and the credential code calls
    SecretManagement and SecretStore, so on a host without those modules every mock of them
    fails. This appends the Stubs directory to PSModulePath, so a stub module of the same name
    supplies each command for the mock to attach to.

    Appending rather than prepending is deliberate: a host that has the real module keeps
    using it and the suite exercises the true binding surface, while a host without it falls
    back to the stub. The Windows runners of GitHub have none of these modules and take the stub
    path for all of them. The Linux job installs the real SecretManagement and SecretStore and takes
    it for the rest. A directory already on PSModulePath is not added twice.

    The stubs themselves are generated from the real cmdlets - see README.md beside this
    file. Nothing here weakens the mocks: the suites still mock every command they use.

.EXAMPLE
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')

    Run from a test file's BeforeAll, where $moduleRoot is the module's root folder. The
    stubs are found by the module and by Pester from then on, in this session only.

.INPUTS
    None.

.OUTPUTS
    None. The script changes $env:PSModulePath for the current process and writes nothing to
    the pipeline.

.NOTES
    Author: Jeffrey Stuhr
    Blog: https://www.techbyjeff.net
    LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
#>

[CmdletBinding()]
param()

$stubRoot = $PSScriptRoot
$separator = [System.IO.Path]::PathSeparator
$current = @($env:PSModulePath -split $separator | Where-Object { $_ })

if ($current -notcontains $stubRoot) {
    $env:PSModulePath = (@($current) + $stubRoot) -join $separator
    Write-Verbose "Appended stub module path: $stubRoot"
}

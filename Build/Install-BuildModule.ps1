#Requires -Version 5.1

<#
.SYNOPSIS
Installs one module at an exact version for a workflow, and tries again

.DESCRIPTION
The PowerShell Gallery now and then answers a request with an error such as 502, and a job whose
module could not be installed fails before any of its checks has run. This script installs the
module, waits after a failure and tries again. The wait doubles each time. When the last attempt
fails, its error ends the script, so the step fails as before.

It does not tell a passing failure from a lasting one: a version that does not exist is asked for
as often, and costs the waits.

The install is that of Core/Install-TestRequiredModule.ps1, which takes Install-PSResource where the
host has it and Install-Module otherwise, and only from the repository registered as PSGallery. A
module that is not there in the exact version afterwards counts as a failure.

The workflows call it for every module. It is for them and not for a workstation, and it does not
ship.

.PARAMETER Name
Name of the module.

.PARAMETER Version
The exact version, such as 1.0.4.

.PARAMETER MaximumAttempt
How often the install is tried in all. The default is 4.

.PARAMETER PauseSeconds
The wait after the first failure, in seconds. It doubles after each further one. The default is 10,
so four attempts wait for 70 seconds in all.

.EXAMPLE
./Build/Install-BuildModule.ps1 -Name Pester -Version '6.3.0'

Installs Pester 6.3.0 for the current user.

.INPUTS
None.

.OUTPUTS
None.
#>
[CmdletBinding()]
[OutputType([void])]
param(
    [Parameter(Mandatory)]
    [string]$Name,

    [Parameter(Mandatory)]
    [ValidatePattern('^\d+(\.\d+){1,3}$')]
    [string]$Version,

    [ValidateRange(1, 10)]
    [int]$MaximumAttempt = 4,

    [ValidateRange(0, 300)]
    [int]$PauseSeconds = 10
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$corePath = Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'Core'
. (Join-Path -Path $corePath -ChildPath 'Install-TestRequiredModule.ps1')

$wanted = @{ ModuleName = $Name; RequiredVersion = $Version }
$pause = $PauseSeconds
for ($attempt = 1; $attempt -le $MaximumAttempt; $attempt++) {
    try {
        # Windows ships an older Pester that another publisher signed.
        Install-TestRequiredModule -Name $Name -RequiredVersion $Version -SkipPublisherCheck
        if (@(Get-Module -FullyQualifiedName $wanted -ListAvailable).Count -eq 0) {
            throw "$Name $Version is not there after the install."
        }

        Write-Information "Installed $Name $Version." -InformationAction Continue
        break
    } catch {
        if ($attempt -eq $MaximumAttempt) {
            throw
        }

        Write-Warning ("Attempt $attempt of $MaximumAttempt to install $Name $Version failed: " +
            "$($_.Exception.Message) The next one is in $pause seconds.")
        Start-Sleep -Seconds $pause
        $pause *= 2
    }
}

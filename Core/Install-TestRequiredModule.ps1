function Install-TestRequiredModule {
    <#
    .SYNOPSIS
    Installs a module from the PowerShell Gallery with the installer the host has

    .DESCRIPTION
    Installs one module with Install-PSResource where that command exists, and with
    Install-Module where it does not. Microsoft.PowerShell.PSResourceGet ships with PowerShell 7.4
    and later; a Windows PowerShell 5.1 host has it only when somebody installed it, and
    otherwise has PowerShellGet's Install-Module.

    The installer is detected on the command, not from the version of PowerShell, so a 5.1
    host with PSResourceGet installed uses it.

    The module is taken from the repository registered as PSGallery, and from no other, on
    both paths: a feed registered ahead of it is not asked. It is installed without a prompt.
    Install-PSResource is called with -TrustRepository and Install-Module with -Force, and an
    existing command of the same name is replaced on both paths.

    A failure of either installer is a terminating error of this function. It is tried once:
    Build/Install-BuildModule.ps1 tries again for the workflows, where nobody is there to do it.

    .PARAMETER Name
    Name of the module to install.

    .PARAMETER RequiredVersion
    The exact version to install, such as 1.0.4. Without it the newest release is installed.

    .PARAMETER Scope
    Where the module is installed: CurrentUser, the default, or AllUsers, which needs an
    elevated session.

    .PARAMETER SkipPublisherCheck
    Passes -SkipPublisherCheck to Install-Module, for a module whose installed version was
    signed by another publisher. Install-PSResource has no such check, so the switch does
    nothing on that path.

    .EXAMPLE
    Install-TestRequiredModule -Name 'Microsoft.PowerShell.SecretStore'

    Installs the module for the current user.

    .EXAMPLE
    Install-TestRequiredModule -Name 'Microsoft.PowerShell.SecretStore' -Scope AllUsers -WhatIf

    Shows which module would be installed, and installs nothing.

    .INPUTS
    None. This function does not accept pipeline input.

    .OUTPUTS
    None. This function writes nothing to the pipeline.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [ValidatePattern('^\d+(\.\d+){1,3}$')]
        [string]$RequiredVersion,

        [Parameter()]
        [ValidateSet('CurrentUser', 'AllUsers')]
        [string]$Scope = 'CurrentUser',

        [Parameter()]
        [switch]$SkipPublisherCheck
    )

    $usePSResourceGet = $null -ne (Get-Command -Name 'Install-PSResource' -ErrorAction SilentlyContinue)

    if (-not $PSCmdlet.ShouldProcess($Name, "Install module from the PowerShell Gallery for $Scope")) {
        return
    }

    try {
        if ($usePSResourceGet) {
            Write-Verbose "Installing $Name with Install-PSResource"
            # The repository is named: -TrustRepository alone trusts every registered feed, and
            # the first one that has a package of this name would supply it.
            $installArguments = @{
                Name = $Name
                Repository = 'PSGallery'
                Scope = $Scope
                TrustRepository = $true
            }
            if ($RequiredVersion) {
                $installArguments['Version'] = $RequiredVersion
            }
            $null = Install-PSResource @installArguments -ErrorAction Stop
        } else {
            Write-Verbose "Installing $Name with Install-Module"
            $arguments = @{
                Name = $Name
                Repository = 'PSGallery'
                Scope = $Scope
                Force = $true
                AllowClobber = $true
                ErrorAction = 'Stop'
            }
            if ($RequiredVersion) {
                $arguments['RequiredVersion'] = $RequiredVersion
            }
            if ($SkipPublisherCheck) {
                $arguments['SkipPublisherCheck'] = $true
            }
            $null = Install-Module @arguments
        }
    } catch {
        $PSCmdlet.ThrowTerminatingError($_)
    }
}

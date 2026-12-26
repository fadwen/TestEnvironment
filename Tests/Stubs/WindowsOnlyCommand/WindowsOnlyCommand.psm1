# GENERATED FILE - do not edit by hand. See Tests/Stubs/README.md.
#
# A stand-in for commands that a host running the suites may not have, so they can run
# there and Pester can mock commands that would otherwise not exist.
# Every function is empty: it exists only to reproduce the real binding surface,
# so a call the real cmdlet would reject fails here too. Parameter types are
# carried over wherever the type ships with PowerShell itself.
#
# The suppressions below are the point of the file, not an oversight. The
# parameters are deliberately unused, and a body-less function can neither
# handle a password nor call ShouldProcess.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '',
    Justification = 'Stub parameters reproduce real cmdlet binding surfaces.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '',
    Justification = 'Stubs have no body to guard; the attribute mirrors the real cmdlet.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingUsernameAndPasswordParams', '',
    Justification = 'Mirrors the real cmdlet parameter set; the stub stores nothing.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '',
    Justification = 'Mirrors the real cmdlet parameter set; the stub stores nothing.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '',
    Justification = 'A stub has the name of the cmdlet that it stands in for.')]
param()

function Get-Acl {
    [CmdletBinding()]
    param(
        [System.Management.Automation.SwitchParameter]$AllCentralAccessPolicies,
        [System.Management.Automation.SwitchParameter]$Audit,
        [System.String[]]$Exclude,
        [System.String]$Filter,
        [System.String[]]$Include,
        $InputObject,
        [System.String[]]$LiteralPath,
        [System.String[]]$Path
    )
}

function Resolve-DnsName {
    [CmdletBinding()]
    param(
        [System.Management.Automation.SwitchParameter]$CacheOnly,
        [System.Management.Automation.SwitchParameter]$DnsOnly,
        [System.Management.Automation.SwitchParameter]$DnssecCd,
        [System.Management.Automation.SwitchParameter]$DnssecOk,
        [System.Management.Automation.SwitchParameter]$LlmnrFallback,
        [System.Management.Automation.SwitchParameter]$LlmnrNetbiosOnly,
        [System.Management.Automation.SwitchParameter]$LlmnrOnly,
        [System.String]$Name,
        [System.Management.Automation.SwitchParameter]$NetbiosFallback,
        [System.Management.Automation.SwitchParameter]$NoHostsFile,
        [System.Management.Automation.SwitchParameter]$NoIdn,
        [System.Management.Automation.SwitchParameter]$NoRecursion,
        [System.Management.Automation.SwitchParameter]$QuickTimeout,
        [System.String[]]$Server,
        [System.Management.Automation.SwitchParameter]$TcpOnly,
        $Type
    )
}

function Set-Acl {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        $AclObject,
        [System.String]$CentralAccessPolicy,
        [System.Management.Automation.SwitchParameter]$ClearCentralAccessPolicy,
        [System.String[]]$Exclude,
        [System.String]$Filter,
        [System.String[]]$Include,
        $InputObject,
        [System.String[]]$LiteralPath,
        [System.Management.Automation.SwitchParameter]$Passthru,
        [System.String[]]$Path
    )
}

Export-ModuleMember -Function @(
    'Get-Acl',
    'Resolve-DnsName',
    'Set-Acl'
)

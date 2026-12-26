function Test-TestWindowsHost {
    <#
    .SYNOPSIS
    Tells whether the tests run on Windows.

    .DESCRIPTION
    Answers for the computer, not for the module: Get-TestRuntime says what the module takes the
    platform for, and a suite may have replaced that answer.

    .EXAMPLE
    It 'reads the access list' -Skip:(-not (Test-TestWindowsHost)) { }

    Leaves a test out where files have no access list.

    .INPUTS
    None.

    .OUTPUTS
    System.Boolean. $true on Windows.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    $PSVersionTable.PSVersion.Major -lt 6 -or $IsWindows
}


function Set-TestStandInEncryption {
    <#
    .SYNOPSIS
    Lets a suite save a credential record where DPAPI does not exist.

    .DESCRIPTION
    The module encrypts a secret outside a vault with DPAPI, which only Windows has, and refuses to
    save it anywhere else. A suite whose subject is the record, the account or the order of the
    requests, and not the encryption, calls this in a BeforeEach. Off Windows it replaces
    Protect-TestSecret in the module with one that returns what ConvertFrom-SecureString gives there:
    a value that is encoded and not encrypted, which Unprotect-TestSecret reads back. On Windows it
    does nothing, so the real encryption runs there.

    A test of the refusal itself, or of the encryption, must not call it.

    .EXAMPLE
    BeforeEach { Set-TestStandInEncryption }

    Every test of the block can write a record on every platform.

    .INPUTS
    None.

    .OUTPUTS
    None.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([void])]
    param()

    if (Test-TestWindowsHost) {
        return
    }

    if (-not $PSCmdlet.ShouldProcess('Protect-TestSecret', 'Replace with a stand-in')) {
        return
    }

    Mock -CommandName Protect-TestSecret -ModuleName TestEnvironment -MockWith {
        [PSCustomObject]@{
            PSTypeName = 'TestProtectedSecret'
            Method = 'DPAPI'
            Value = ConvertFrom-SecureString -SecureString $Secret
        }
    }
}

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The certificate commands write dates in the asctime form, which no other FreeIPA command
    uses and which pads a single-digit day with a space.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }
}


Describe 'ConvertFrom-FreeIPACertificateDate' -Tag 'Unit', 'Private' {

    Context 'Core Functionality' {

        It 'reads the asctime form the certificate commands return, padded day included, as UTC' {
            InModuleScope TestEnvironment {
                $when = ConvertFrom-FreeIPACertificateDate -Value 'Mon Sep 11 22:16:42 2028 UTC'
                $when | Should-Be ([DateTime]::new(2028, 9, 11, 22, 16, 42, [DateTimeKind]::Utc))
                $when.Kind | Should-Be ([DateTimeKind]::Utc)
                (ConvertFrom-FreeIPACertificateDate -Value 'Sun Sep  6 20:59:01 2026 UTC') | Should-Be ([DateTime]::new(2026, 9, 6, 20, 59, 1, [DateTimeKind]::Utc))
                (ConvertFrom-FreeIPACertificateDate -Value @('Sun Sep  6 20:59:01 2026 UTC')) | Should-Be ([DateTime]::new(2026, 9, 6, 20, 59, 1, [DateTimeKind]::Utc))
                # The day name is checked against the date, as the CA writes it.
                ConvertFrom-FreeIPACertificateDate -Value 'Sat Sep  6 20:59:01 2026 UTC' | Should-BeNull
            }
        }

        It 'returns nothing for anything else rather than failing a report' {
            InModuleScope TestEnvironment {
                ConvertFrom-FreeIPACertificateDate -Value $null | Should-BeNull
                ConvertFrom-FreeIPACertificateDate -Value @() | Should-BeNull
                ConvertFrom-FreeIPACertificateDate -Value '20280911221642Z' | Should-BeNull
                ConvertFrom-FreeIPACertificateDate -Value 'not a date' | Should-BeNull
            }
        }
    }
}

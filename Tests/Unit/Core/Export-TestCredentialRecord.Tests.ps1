#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The one credential record every provider writes and reads. Pinned here once, so the
    per-provider suites can be about their own fields: the secret is never on disk readable, and is
    refused where the platform cannot protect it, a vault pointer is written only after the vault is
    proven usable, the record is UTF-8 without a byte order mark, and the folder and file are
    restricted to the current user. What is refused on reading is in
    Import-TestCredentialRecord.Tests.ps1.
#>

BeforeDiscovery {
    # Read here, because -Skip is decided before any BeforeAll runs.
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
    $script:OnWindows = Test-TestWindowsHost
}

BeforeAll {
    $moduleRoot = (Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent)
    . (Join-Path -Path $moduleRoot -ChildPath 'Tests\Stubs\Add-ADTestStubPath.ps1')
    # Imported once per run, not once per file: a warm forced import costs about 190 ms, and 111
    # files paid it. CI runs the suite shuffled, so state one file leaves behind for another
    # fails there rather than hiding in file order.
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
    . (Join-Path -Path $PSScriptRoot -ChildPath '../../Helpers/StandInEncryption.ps1')
}

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Fields', 'OwnPassword', 'RecordAtRemoval', 'Removed', 'StandInProfile', 'TestRecord', 'TestVault'
        )
    }
}


Describe 'Export-TestCredentialRecord' -Tag 'Unit', 'Private', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment -Parameters @{ Drive = $TestDrive } {
            param($Drive)
            # Every test starts from a profile with no record folder, whichever ran before it.
            $script:TestRecord = Join-Path -Path (Join-Path -Path $Drive -ChildPath 'creds') -ChildPath 'example.record.json'
            Remove-Item -LiteralPath (Split-Path -Path $script:TestRecord -Parent) -Recurse -Force -ErrorAction SilentlyContinue
            $script:Fields = [ordered]@{ schemaVersion = 1; baseUrl = 'https://x.example.com'; username = 'svc' }
            $script:TestVault = @{}
            Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $true } }
            Mock Set-TestVaultSecret { $script:TestVault[$SecretName] = ConvertFrom-TestSecureString -SecureString $Secret }
            Mock Get-TestVaultSecret { $script:TestVault[$SecretName] }
            Mock Get-TestSecretVault {
                $extension = 'Microsoft.PowerShell.SecretStore'
                if ($VaultName -eq 'CloudVault') { $extension = 'Example.CloudVault' }
                [PSCustomObject]@{ Name = $VaultName; ModuleName = $extension }
            }
            Mock Remove-TestVaultSecret { $script:Removed.Add("$VaultName/$SecretName"); $true }
            $script:Removed = [System.Collections.Generic.List[string]]::new()
        }
    }

    Context 'Parameter Validation' {

        It 'takes the secret as a SecureString on the way in and on the way to the vault, and refuses an empty one' {
            InModuleScope TestEnvironment {
                foreach ($command in 'Export-TestCredentialRecord', 'Set-TestVaultSecret') {
                    (Get-Command -Name $command).Parameters['Secret'].ParameterType |
                        Should-Be ([System.Security.SecureString])
                }

                $exportArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    Secret = [System.Security.SecureString]::new()
                    ServiceField = 'baseUrl'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                    Confirm = $false
                }
                { Export-TestCredentialRecord @exportArgs } |
                    Should-Throw -FullyQualifiedErrorId 'ParameterArgumentValidationError,Export-TestCredentialRecord'
                Test-Path -LiteralPath $script:TestRecord | Should-BeFalse
            }
        }
    }

    Context 'Core Functionality' {

        BeforeEach {
            Set-TestStandInEncryption
        }

        It 'writes the public fields in order, never the secret as plaintext, and reads it back unchanged' {
            InModuleScope TestEnvironment {
                $recordArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    Secret = ConvertTo-TestSecureString -PlainText 'tok-Zoë-秘密'
                    ServiceField = 'baseUrl'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                    Confirm = $false
                    WarningAction = 'SilentlyContinue'
                }
                $written = Export-TestCredentialRecord @recordArgs
                $written | Should-HaveType 'TestCredentialRecordFile'

                $bytes = [System.IO.File]::ReadAllBytes($script:TestRecord)
                ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should-BeFalse
                $json = [System.Text.Encoding]::UTF8.GetString($bytes)
                $stored = $json | ConvertFrom-Json
                @($stored.PSObject.Properties.Name)[0..2] | Should-BeCollection @('schemaVersion', 'baseUrl', 'username')
                $written.Protection | Should-Be 'DPAPI'
                $json | Should-NotMatchString 'tok-Zo'

                $read = Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -Required baseUrl, username -SecretField tokenProtected -WarningAction SilentlyContinue
                $read.Secret | Should-Be 'tok-Zoë-秘密'
                $read.Record.username | Should-Be 'svc'
                $read.Protection | Should-Be $written.Protection
            }
        }

        It 'stores only a vault pointer under -UseSecretStore and reads the secret from the vault' {
            InModuleScope TestEnvironment {
                $recordArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    Secret = ConvertTo-TestSecureString -PlainText 'tok'
                    ServiceField = 'baseUrl'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    Confirm = $false
                }
                $written = Export-TestCredentialRecord @recordArgs

                # The file is the fields and the vault pointer serialised and nothing else: the type
                # name the function gives its answer never reaches the record on disk.
                $pointer = [ordered]@{}
                foreach ($key in $script:Fields.Keys) { $pointer[$key] = $script:Fields[$key] }
                $pointer['protection'] = 'SecretStore'
                $pointer['vaultName'] = 'LabVault'
                $pointer['secretName'] = 'Lab-x'
                $expected = [System.Text.Encoding]::UTF8.GetBytes(($pointer | ConvertTo-Json -Depth 10))
                $actual = [System.IO.File]::ReadAllBytes($script:TestRecord)
                [System.Convert]::ToBase64String($actual) | Should-Be ([System.Convert]::ToBase64String($expected))

                $stored = [System.IO.File]::ReadAllText($script:TestRecord) | ConvertFrom-Json
                $stored.protection | Should-Be 'SecretStore'
                $stored.vaultName | Should-Be 'LabVault'
                $stored.secretName | Should-Be 'Lab-x'
                $stored.PSObject.Properties.Name | Should-NotContainCollection 'tokenProtected'
                $script:TestVault['Lab-x'] | Should-Be 'tok'
                $written.SecretName | Should-Be 'Lab-x'

                (Import-TestCredentialRecord -MissingRecordMessage 'Run New-TestServiceApp first.' -RewriteHint 'Re-run New-TestServiceApp -Force.' -Path $script:TestRecord -SecretField tokenProtected).Secret | Should-Be 'tok'
                Should-Invoke Get-TestVaultSecret -Times 1 -Exactly -ParameterFilter { $VaultName -eq 'LabVault' -and $SecretName -eq 'Lab-x' }
            }
        }

        It 'writes nothing under -WhatIf' {
            InModuleScope TestEnvironment {
                $exportArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    ServiceField = 'baseUrl'
                    Secret = ConvertTo-TestSecureString -PlainText 'tok'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                }
                $null = Export-TestCredentialRecord @exportArgs -WhatIf
                Test-Path -LiteralPath $script:TestRecord | Should-BeFalse
            }
        }

        It 'restricts the record and its folder to the current user' -Skip:(-not $script:OnWindows) {
            InModuleScope TestEnvironment {
                $exportArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    ServiceField = 'baseUrl'
                    Secret = ConvertTo-TestSecureString -PlainText 'tok'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                }
                $null = Export-TestCredentialRecord @exportArgs -Confirm:$false

                $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
                foreach ($target in $script:TestRecord, (Split-Path -Path $script:TestRecord -Parent)) {
                    $acl = Get-Acl -LiteralPath $target
                    $acl.AreAccessRulesProtected | Should-BeTrue
                    $rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
                    @($rules | ForEach-Object { $_.IdentityReference.Value } | Sort-Object -Unique) | Should-BeCollection @($me.Value)
                }
            }
        }

        Context 'The vault secret that only the replaced record names' {

            BeforeEach {
                Set-TestStandInEncryption
                InModuleScope TestEnvironment {
                    $folder = Split-Path -Path $script:TestRecord -Parent
                    $null = New-Item -Path $folder -ItemType Directory -Force
                    $old = @{
                        baseUrl = 'https://x.example.com/'; protection = 'SecretStore'
                        vaultName = 'LabVault'; secretName = 'Lab-x'
                    }
                    [System.IO.File]::WriteAllText($script:TestRecord, ($old | ConvertTo-Json))
                    $script:OwnPassword = ConvertTo-TestSecureString -PlainText 'example-vault-value'
                }
            }

            It 'is <Expected> when the new secret goes to <Case>' -ForEach @(
                @{ Case = 'another name'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'LabVault'; SecretName = 'Lab-y' }
                    Expected = 'removed'
                }
                @{ Case = 'the same name in a vault of another extension'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'CloudVault'; SecretName = 'Lab-x' }
                    Expected = 'removed'
                }
                @{ Case = 'the record itself'; Arguments = @{ VaultName = 'LabVault'; SecretName = 'Lab-x' }
                    Expected = 'removed'
                }
                @{ Case = 'the same vault and name'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'LabVault'; SecretName = 'Lab-x' }
                    Expected = 'kept'
                }
                @{ Case = 'the same name under another name of the one store'
                    Arguments = @{ UseSecretStore = $true; VaultName = 'OtherVault'; SecretName = 'Lab-x' }
                    Expected = 'kept'
                }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Arguments = $Arguments; Expected = $Expected } {
                    param($Arguments, $Expected)
                    Mock Remove-TestVaultSecret {
                        $script:Removed.Add("$VaultName/$SecretName")
                        $script:RecordAtRemoval = [System.IO.File]::ReadAllText($script:TestRecord)
                        $true
                    }
                    $recordArgs = @{
                        Path = $script:TestRecord
                        Record = $script:Fields
                        ServiceField = 'baseUrl'
                        Secret = ConvertTo-TestSecureString -PlainText 'tok'
                        SecretField = 'tokenProtected'
                        VaultPassword = $script:OwnPassword
                        Confirm = $false
                    }

                    $null = Export-TestCredentialRecord @recordArgs @Arguments

                    if ($Expected -eq 'kept') {
                        $script:Removed | Should-BeCollection -Count 0
                        return
                    }
                    $script:Removed | Should-BeCollection @('LabVault/Lab-x')
                    Should-Invoke Remove-TestVaultSecret -Times 1 -Exactly -ExclusiveFilter {
                        [object]::ReferenceEquals($VaultPassword, $script:OwnPassword) -and $Confirm -eq $false
                    }
                    # The new record was there first: a failed write must not cost the old secret.
                    ($script:RecordAtRemoval | ConvertFrom-Json).username | Should-Be 'svc'
                }
            }

            It 'is in a warning when it cannot be removed, and the record stands, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Remove-TestVaultSecret { throw 'A valid password is required.' }
                    $recordArgs = @{
                        Path = $script:TestRecord
                        Record = $script:Fields
                        ServiceField = 'baseUrl'
                        Secret = ConvertTo-TestSecureString -PlainText 'tok'
                        SecretField = 'tokenProtected'
                        SecretName = 'Lab-x'
                        Confirm = $false
                        ErrorAction = $Preference
                        WarningVariable = 'warnings'
                        WarningAction = 'SilentlyContinue'
                    }

                    $written = Export-TestCredentialRecord @recordArgs

                    $written.Protection | Should-Be 'DPAPI'
                    $stored = [System.IO.File]::ReadAllText($script:TestRecord) | ConvertFrom-Json
                    $stored.username | Should-Be 'svc'
                    @($warnings) | Should-BeCollection -Count 1
                    "$($warnings[0])" | Should-BeLikeString "*vault 'LabVault'*'Lab-x'*valid password is required"
                }
            }

            It 'ends before anything is stored when the vault cannot be looked up, under <Preference>' -ForEach @(
                @{ Preference = 'Stop' }
                @{ Preference = 'Continue' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Preference = $Preference } {
                    param($Preference)
                    Mock Get-TestSecretVault { throw 'The registry cannot be read.' }
                    $before = [System.IO.File]::ReadAllText($script:TestRecord)
                    $recordArgs = @{
                        Path = $script:TestRecord
                        Record = $script:Fields
                        ServiceField = 'baseUrl'
                        Secret = ConvertTo-TestSecureString -PlainText 'tok'
                        SecretField = 'tokenProtected'
                        SecretName = 'Lab-x'
                        UseSecretStore = $true
                        VaultName = 'OtherVault'
                        Confirm = $false
                        ErrorAction = $Preference
                    }

                    { Export-TestCredentialRecord @recordArgs } |
                        Should-Throw -ExceptionMessage 'The registry cannot be read.'

                    [System.IO.File]::ReadAllText($script:TestRecord) | Should-Be $before
                    Should-NotInvoke Set-TestVaultSecret
                    $script:Removed | Should-BeCollection -Count 0
                }
            }
        }
    }

    Context 'Error Handling' {

        It 'makes no folder and no file where the platform cannot encrypt the secret' {
            InModuleScope TestEnvironment {
                Mock Get-TestRuntime { [PSCustomObject]@{ Platform = 'Linux' } }
                $folder = Join-Path -Path (Split-Path -Path $script:TestRecord -Parent) -ChildPath 'never-made'
                $exportArgs = @{
                    Path = Join-Path -Path $folder -ChildPath 'record.json'
                    Record = $script:Fields
                    Secret = ConvertTo-TestSecureString -PlainText 'tok'
                    ServiceField = 'baseUrl'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                    Confirm = $false
                }

                { Export-TestCredentialRecord @exportArgs } |
                    Should-Throw -FullyQualifiedErrorId 'TestSecretNotEncryptable,*'

                Test-Path -LiteralPath $folder | Should-BeFalse
            }
        }

        It 'refuses to write anything when the vault is not usable, so no record ever names a secret that was not stored' {
            InModuleScope TestEnvironment {
                Mock Initialize-TestSecretVault { [PSCustomObject]@{ Available = $false } }

                $exportArgs = @{
                    Path = $script:TestRecord
                    Record = $script:Fields
                    ServiceField = 'baseUrl'
                    Secret = ConvertTo-TestSecureString -PlainText 'tok'
                    SecretField = 'tokenProtected'
                    SecretName = 'Lab-x'
                    UseSecretStore = $true
                    VaultName = 'LabVault'
                    Confirm = $false
                }
                { Export-TestCredentialRecord @exportArgs } |
                    Should-Throw -ExceptionMessage '*not usable*'
                Test-Path -LiteralPath $script:TestRecord | Should-BeFalse
                Should-NotInvoke Set-TestVaultSecret
            }
        }
    }
}

Describe 'Get-TestProfileFolder' -Tag 'Unit', 'Private', 'Safety' {

    Context 'Core Functionality' {

        It 'returns $HOME where it is set' {
            InModuleScope TestEnvironment {
                Get-TestProfileFolder | Should-Be $HOME
            }
        }
    }
}

Describe 'Get-TestCredentialRoot' -Tag 'Unit', 'Private', 'Safety' {

    # Every test starts from an empty profile under TestDrive, as a fresh CI runner has, and none
    # reads or creates the folder of the person who runs the suite.
    Context 'Core Functionality' {

        BeforeEach {
            $script:EmptyProfile = Join-Path -Path $TestDrive -ChildPath ([guid]::NewGuid().ToString('N'))
            $null = New-Item -Path $script:EmptyProfile -ItemType Directory
            InModuleScope TestEnvironment -Parameters @{ EmptyProfile = $script:EmptyProfile } {
                param($EmptyProfile)
                $script:StandInProfile = $EmptyProfile
                Mock Get-TestProfileFolder { $script:StandInProfile }
                Mock Protect-TestFile { $true }
            }
        }

        It 'names the folder under the user profile, and every provider path helper builds on it' {
            InModuleScope TestEnvironment {
                $root = Get-TestCredentialRoot
                $root | Should-Be (Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment')

                Get-AuthentikCredentialPath -BaseUrl 'https://auth.example.com' | Should-Be (Join-Path -Path $root -ChildPath 'auth.example.com.serviceaccount.json')
                Get-FreeIPACredentialPath -BaseUrl 'https://ipa.example.com' | Should-Be (Join-Path -Path $root -ChildPath 'ipa.example.com.freeipa.json')
                Get-PingOneCredentialPath -EnvironmentId 'env-1' | Should-Be (Join-Path -Path $root -ChildPath 'env-1.pingone.json')
                Get-PingOneCredentialPath -EnvironmentId 'env-1' -Legacy |
                    Should-Be (Join-Path -Path $root -ChildPath 'env-1.pingone.secret')
                Get-TestCredentialPath -TenantId 'tenant-1' | Should-Be (Join-Path -Path $root -ChildPath 'tenant-1.serviceapp.json')
            }
        }

        It 'creates a missing folder and restricts it' {
            InModuleScope TestEnvironment {
                $expected = Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment'

                Get-TestCredentialRoot | Should-Be $expected

                Test-Path -LiteralPath $expected -PathType Container | Should-BeTrue
                Should-Invoke Protect-TestFile -Times 1 -Exactly -ParameterFilter { $Path -eq $expected }
            }
        }

        It 'leaves a folder that is already there as it is' {
            InModuleScope TestEnvironment {
                $null = New-Item -Path (Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment') -ItemType Directory

                $null = Get-TestCredentialRoot

                Should-NotInvoke Protect-TestFile
            }
        }

        It 'returns the path under -WhatIf for a missing folder, and creates nothing and warns about nothing' {
            InModuleScope TestEnvironment {
                # A command with -WhatIf, as a teardown is, which asks for a path on the way.
                function Invoke-ZzCredentialPathLookup {
                    [CmdletBinding(SupportsShouldProcess)]
                    param()
                    if ($PSCmdlet.ShouldProcess('record', 'Delete')) { throw 'not under -WhatIf' }
                    Get-AuthentikCredentialPath -BaseUrl 'https://auth.example.com'
                }
                $root = Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment'

                $output = @(Invoke-ZzCredentialPathLookup -WhatIf 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-Be (Join-Path -Path $root -ChildPath 'auth.example.com.serviceaccount.json')
                Test-Path -LiteralPath $root | Should-BeFalse
                Should-NotInvoke Protect-TestFile
            }
        }

        It 'creates a missing folder without asking when the calling command was given -Confirm' {
            InModuleScope TestEnvironment {
                # Without -Confirm:$false the creation asks, and a host that cannot answer fails the
                # lookup; one that is answered No leaves no folder behind a claim that there is one.
                Mock New-Item {
                    if ($ConfirmPreference -ne 'None' -and -not $PSBoundParameters.ContainsKey('Confirm')) {
                        throw 'New-Item would ask before creating the folder.'
                    }
                    [System.IO.Directory]::CreateDirectory($Path)
                }
                # What -Confirm on the calling command sets, and this function inherits.
                $ConfirmPreference = 'Low'
                $root = Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment'

                $output = @(Get-TestCredentialRoot -ErrorAction Stop 3>&1)

                $output | Should-BeCollection -Count 1
                $output[0] | Should-Be $root
                Test-Path -LiteralPath $root -PathType Container | Should-BeTrue
                Should-Invoke New-Item -Times 1 -Exactly -ParameterFilter { $Confirm -eq $false }
            }
        }

        It 'ends with an error naming the folder when it cannot be created, and claims no creation' {
            InModuleScope TestEnvironment {
                # A file where the profile folder should be, so nothing can be created under it.
                $script:StandInProfile = Join-Path -Path $script:StandInProfile -ChildPath 'not-a-folder'
                $null = New-Item -Path $script:StandInProfile -ItemType File
                $root = Join-Path -Path $script:StandInProfile -ChildPath '.testenvironment'

                { Get-TestCredentialRoot -ErrorAction Stop -WarningVariable warnings -WarningAction SilentlyContinue } |
                    Should-Throw -FullyQualifiedErrorId 'TestCredentialRootNotCreated,Get-TestCredentialRoot' -ExceptionMessage "*$root*"

                Should-NotInvoke Protect-TestFile
            }
        }

        It 'ends with an error naming the folder when it cannot be created, under Continue as well' {
            InModuleScope TestEnvironment {
                $script:StandInProfile = Join-Path -Path $script:StandInProfile -ChildPath 'not-a-folder'
                $null = New-Item -Path $script:StandInProfile -ItemType File
                $warnings = $null

                $output = @(try {
                        Get-TestCredentialRoot -ErrorAction Continue -WarningVariable warnings -WarningAction SilentlyContinue
                    } catch {
                        $_.FullyQualifiedErrorId
                    })

                $output | Should-BeCollection -Count 1
                $output[0] | Should-Be 'TestCredentialRootNotCreated,Get-TestCredentialRoot'
                @($warnings) | Should-BeCollection -Count 0
                Should-NotInvoke Protect-TestFile
            }
        }
    }
}

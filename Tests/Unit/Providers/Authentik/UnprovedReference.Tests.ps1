#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A reference to an object that is there and that the seed cannot prove. The steps look up what a row
    names through Get-AuthentikSeededObject, which leaves out an object without the tag or the marker, and
    said that such an object does not exist. That sent a person to create what was already there.

    The instance is a stand-in that answers the listings with every object that the seed data names. The
    proof is taken off one type at a time, and the listing that proves the objects is the real one.
#>

BeforeDiscovery {
    $script:UnprovedCases = @(
        @{
            Step = 'New-AuthentikBinding'; Selection = @{}; Type = 'Applications'
            Said = ("Binding '*' names target 'app:*', which does not exist, or is not one the seed may use. " +
                'Skipped.')
        }
        @{
            Step = 'New-AuthentikBinding'; Selection = @{}; Type = 'Groups'
            Said = ("Binding '*' names subject 'group:*', which does not exist, or is not one the seed may use. " +
                'Skipped.')
        }
        @{
            Step = 'New-AuthentikEntitlement'; Selection = @{}; Type = 'Applications'
            Said = ("Entitlement '*' belongs to application 'zz-test-*', which does not exist, or is not one " +
                'the seed may use. Skipped.')
        }
        @{
            Step = 'New-AuthentikFlow'; Selection = @{}; Type = 'Applications'
            Said = ("Flow '*' names application 'zz-test-*', which does not exist, is not one the seed may use, " +
                'or has no provider the seed can edit. Skipped.')
        }
        @{
            # The parent is not selected, so the step cannot have made one of its own.
            Step = 'New-AuthentikGroup'; Selection = @{ GroupName = 'Dept-Engineering' }; Type = 'Groups'
            Said = ("Group '*' names parent 'All-Staff', which does not exist, or is not one the seed may use. " +
                'Left without it.')
        }
        @{
            Step = 'New-AuthentikOutpost'; Selection = @{}; Type = 'Applications'
            Said = ("Outpost '*' names application 'zz-test-*', which does not exist, is not one the seed may " +
                'use, or has no provider. Skipped.')
        }
        @{
            Step = 'New-AuthentikPolicy'; Selection = @{}; Type = 'Applications'
            Said = ("Policy '*' targets application 'zz-test-*', which does not exist, or is not one the seed " +
                'may use. It is not bound to anything.')
        }
        @{
            Step = 'New-AuthentikRole'; Selection = @{}; Type = 'Groups'
            Said = "Role '*' names group '*', which does not exist, or is not one the seed may use. Skipped."
        }
        @{
            Step = 'New-AuthentikScopeMapping'; Selection = @{}; Type = 'Applications'
            Said = ("Scope mapping '*' names application 'zz-test-*', which does not exist, is not one the seed " +
                'may use, or has no provider. Skipped.')
        }
        @{
            Step = 'New-AuthentikToken'; Selection = @{}; Type = 'Users'
            Said = "Token '*' belongs to user '*', which does not exist, or is not one the seed may use. Skipped."
        }
        @{
            Step = 'New-AuthentikUser'; Selection = @{ Username = 'awhitfield' }; Type = 'Groups'
            Said = "User '*' lists group '*', which does not exist, or is not one the seed may use. Skipped."
        }
    )
}

BeforeAll {
    $moduleRoot = $PSScriptRoot
    foreach ($level in 1..4) { $moduleRoot = Split-Path -Path $moduleRoot -Parent }
    if (-not (Get-Module TestEnvironment)) {
        Import-Module (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

AfterAll {
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name 'ListedObject', 'UnprovedType'
    }
}


Describe 'A reference to an object that the seed cannot prove' -Tag 'Unit', 'Safety' {

    BeforeEach {
        InModuleScope TestEnvironment {
            Mock Get-AuthentikConnection {
                @{
                    BaseUrl = 'https://auth.example.com'; AuthorizationHeader = 'Bearer t'; AuthType = 'ApiToken'
                    Prefix = 'ZZ-TEST-'; EmailDomain = 'lab.example.com'
                    SeedTag = 'ZZ-TEST-seed'; SeedMarker = '[ZZ-TEST-seed]'
                }
            }
            Mock Get-AuthentikFlow { 'flow-default' }
            $script:UnprovedType = $null

            $data = @{}
            foreach ($file in 'Applications', 'Groups', 'Users') {
                $path = Join-Path -Path (Get-AuthentikDataPath) -ChildPath "Authentik$file.csv"
                $data[$file] = @(Import-Csv -LiteralPath $path -Encoding UTF8)
            }
            # What the instance holds, each object with the name that the seed gives it.
            $script:ListedObject = @{
                Applications = @($data.Applications | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "app-$($_.Slug)"; slug = "zz-test-$($_.Slug)"; pbm_uuid = "pbm-$($_.Slug)"
                            provider = 7
                            provider_obj = [PSCustomObject]@{ component = 'ak-provider-oauth2-form' }
                        }
                    })
                Groups = @($data.Groups | ForEach-Object {
                        [PSCustomObject]@{ pk = "group-$($_.Name)"; name = "ZZ-TEST-$($_.Name)"; roles = @() }
                    })
                Users = @(foreach ($index in 1..$data.Users.Count) {
                        [PSCustomObject]@{
                            pk = $index; username = $data.Users[$index - 1].Username; path = 'zz-test'
                        }
                    })
            }
            Mock Invoke-AuthentikRequest {
                if ($Method -ne 'GET') {
                    return [PSCustomObject]@{
                        pk = 900; pbm_uuid = 'pbm-new'; identifier = 'token-new'; slug = 'slug-new'
                    }
                }
                if ($Path -like '/providers/*/*/') { return [PSCustomObject]@{ property_mappings = @() } }
                $listed = switch ($Path) {
                    '/core/applications/' { 'Applications' }
                    '/core/groups/' { 'Groups' }
                    '/core/users/' { 'Users' }
                }
                if (-not $listed) { return }

                $isProved = $listed -ne $script:UnprovedType
                foreach ($object in $script:ListedObject[$listed]) {
                    # A person who edited the description or the attributes took the proof off with it.
                    $attributes = [ordered]@{ labKey = ([string]$object.pk) -replace '^group-' }
                    if ($isProved) { $attributes['labSeedTag'] = 'ZZ-TEST-seed' }
                    $description = if ($isProved) { 'An application [ZZ-TEST-seed]' } else { 'An application' }
                    $object | Select-Object -Property *,
                    @{ Name = 'attributes'; Expression = { [PSCustomObject]$attributes } },
                    @{ Name = 'meta_description'; Expression = { $description } }
                }
            }
            # As the pool answers, but in this runspace, where the mocks are.
            Mock Invoke-TestParallel {
                foreach ($item in $InputObject) {
                    $output = $null
                    $failure = $null
                    try { $output = & $ScriptBlock $item $Parameter } catch { $failure = $_.Exception.Message }
                    [PSCustomObject]@{
                        Input = $item; Output = $output; Error = $failure; Success = $null -eq $failure
                    }
                }
            }
        }
    }

    It 'is not said to be missing by <Step> when the proof is off the <Type>' -ForEach $script:UnprovedCases {
        $parameters = @{ Step = $Step; Selection = $Selection; Type = $Type; Said = $Said }
        InModuleScope TestEnvironment -Parameters $parameters {
            param($Step, $Selection, $Type, $Said)
            $runArgs = @{ PassThru = $true; Confirm = $false; WarningAction = 'SilentlyContinue' }

            # With the proof on, the same row finds the same object.
            $proved = & $Step @Selection @runArgs -ErrorAction Stop
            @($proved.Errors | Where-Object { $_ -like $Said }) | Should-BeCollection -Count 0

            $script:UnprovedType = $Type
            $unproved = & $Step @Selection @runArgs -ErrorAction Stop

            @($unproved.Errors | Where-Object { $_ -like $Said }).Count | Should-BeGreaterThan 0
            $missingOnly = 'does not exist(?!, (or )?is not one the seed may use)'
            @($unproved.Errors | Where-Object { $_ -match $missingOnly }) | Should-BeCollection -Count 0
        }
    }
}

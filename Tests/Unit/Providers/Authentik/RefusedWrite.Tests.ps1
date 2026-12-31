#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The first write of each seed step refused, under both error preferences. Each step wrote its error where
    the object failed, so under -ErrorAction Stop it ended there: the objects after it were not made, and
    there was no result. A caller that asked to stop gets the same work and the same result as one that did
    not, and the error after them.

    The instance is a stand-in that holds what the seed data names, apart from what the step itself makes.
#>

BeforeDiscovery {
    $providerPath = $PSScriptRoot
    foreach ($level in 1..4) { $providerPath = Split-Path -Path $providerPath -Parent }
    foreach ($child in 'Providers', 'Authentik', 'Public') {
        $providerPath = Join-Path -Path $providerPath -ChildPath $child
    }
    $steps = @(Get-ChildItem -LiteralPath $providerPath -File | ForEach-Object { $_.BaseName } |
            Where-Object { $_ -match '^New-Authentik(?!Environment$|ServiceApp$)' })
    $script:StepCases = foreach ($step in $steps) {
        foreach ($preference in 'Stop', 'Continue') { @{ Step = $step; Preference = $preference } }
    }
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
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'LabObject', 'LabRefuse', 'LabWrite'
        )
    }
}

Describe 'A write that Authentik refused' -Tag 'Unit', 'Safety' {
    BeforeAll {
        InModuleScope TestEnvironment {
            $data = @{}
            foreach ($file in 'Applications', 'Entitlements', 'Flows', 'Groups', 'NotificationRules', 'Policies',
                'Users') {
                $path = Join-Path -Path (Get-AuthentikDataPath) -ChildPath "Authentik$file.csv"
                $data[$file] = @(Import-Csv -LiteralPath $path -Encoding UTF8)
            }
            $component = @{
                OAuth2 = 'oauth2'; Proxy = 'proxy'; LDAP = 'ldap'; Radius = 'radius'; SAML = 'saml'
            }
            $script:LabObject = @{
                Applications = @($data.Applications | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "app-$($_.Slug)"; slug = "zz-test-$($_.Slug)"; pbm_uuid = "pbm-$($_.Slug)"
                            provider = 7
                            provider_obj = [PSCustomObject]@{
                                component = "ak-provider-$($component[$_.ProviderType])-form"
                            }
                        }
                    })
                Entitlements = @($data.Entitlements | ForEach-Object {
                        $key = "$($_.Application)/$($_.Name)"
                        [PSCustomObject]@{
                            pbm_uuid = "pbm-$key"; attributes = [PSCustomObject]@{ labKey = $key }
                        }
                    })
                Flows = @($data.Flows | ForEach-Object {
                        [PSCustomObject]@{ pk = "flow-$($_.Slug)"; slug = "zz-test-$($_.Slug)" }
                    })
                Groups = @($data.Groups | ForEach-Object {
                        [PSCustomObject]@{
                            pk = "group-$($_.Name)"; roles = @()
                            attributes = [PSCustomObject]@{ labKey = $_.Name }
                        }
                    })
                NotificationRules = @($data.NotificationRules | ForEach-Object {
                        [PSCustomObject]@{ pk = "rule-$($_.Name)"; name = "ZZ-TEST-$($_.Name)" }
                    })
                Policies = @($data.Policies | ForEach-Object {
                        [PSCustomObject]@{ pk = "policy-$($_.Name)"; name = "ZZ-TEST-$($_.Name)" }
                    })
                Users = @(foreach ($index in 1..$data.Users.Count) {
                        [PSCustomObject]@{ pk = $index; username = $data.Users[$index - 1].Username }
                    })
            }
        }
    }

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
            $script:LabWrite = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-AuthentikRequest {
                if ($Method -eq 'GET') { return }
                $script:LabWrite.Add("$Method $Path")
                if ($script:LabRefuse -and $script:LabWrite.Count -eq 1) { throw 'HTTP 403 from Authentik' }
                $answer = $script:LabWrite.Count
                [PSCustomObject]@{
                    pk = $answer; pbm_uuid = "pbm-$answer"; identifier = "token-$answer"; slug = "slug-$answer"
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

    It 'costs <Step> only the object it was for, and is written after the result, under <Preference>' -ForEach (
        $script:StepCases
    ) {
        InModuleScope TestEnvironment -Parameters @{ Step = $Step; Preference = $Preference } {
            param($Step, $Preference)
            # What the step itself makes is not there yet.
            $own = ($Step -replace '^New-Authentik') -replace 'y$', 'ie' -replace '$', 's'
            Mock Get-AuthentikSeededObject { @($script:LabObject[$Type]) } -ParameterFilter {
                $Type -ne $own -and $script:LabObject.ContainsKey($Type)
            }
            Mock Get-AuthentikSeededObject { }
            $quiet = @{ Confirm = $false; WarningAction = 'SilentlyContinue' }

            $script:LabRefuse = $false
            $whole = & $Step -PassThru @quiet -ErrorAction Stop
            $whole.Errors | Should-BeCollection -Count 0

            $script:LabRefuse = $true
            $script:LabWrite.Clear()
            $received = [System.Collections.Generic.List[object]]::new()
            $ended = $false
            try {
                & $Step -PassThru @quiet -ErrorAction $Preference 2>&1 | ForEach-Object { $received.Add($_) }
            } catch {
                $ended = $true
                $received.Add($_)
            }

            $ended | Should-Be ($Preference -eq 'Stop')
            $received | Should-BeCollection -Count 2
            $result = $received[0]
            # The first write of the flow step is a stage, and the flow that wanted it says that it lacks it.
            $said = if ($Step -eq 'New-AuthentikFlow') { 2 } else { 1 }
            $result.Errors | Should-BeCollection -Count $said
            $result.Errors[0] | Should-BeLikeString 'Failed to create * HTTP 403 from Authentik'

            $received[1] | Should-HaveType ([System.Management.Automation.ErrorRecord])
            "$($received[1])" | Should-Be $result.Errors[0]
            $received[1].FullyQualifiedErrorId | Should-BeLikeString "Authentik*NotCreated,$Step"
            $received[1].TargetObject | Should-NotBeNull

            # One object is missing and the rest are there.
            $script:LabWrite.Count | Should-BeGreaterThan 1
            $made = { param($of) @($of.PSObject.Properties | Where-Object { $_.Value -is [array] })[0].Value }
            if ($Step -ne 'New-AuthentikFlow') {
                @(& $made $result).Count | Should-Be (@(& $made $whole).Count - 1)
            } else {
                $result.StagesCreated | Should-Be ($whole.StagesCreated - 1)
                $result.CreatedFlows | Should-Be $whole.CreatedFlows
            }
        }
    }
}

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    A realm refuses a new host when a record already holds its address, and a deleted host leaves its
    records. Pinned: what is sent for each combination of the records that stayed, and that a record
    which says something else keeps the host from being created.
#>

BeforeAll {
    $testsRoot = Split-Path -Path (Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        $moduleRoot = Split-Path -Path $testsRoot -Parent
        Import-Module -Name (Join-Path -Path $moduleRoot -ChildPath 'TestEnvironment.psd1')
    }
}

Describe 'Get-FreeIPAHostAddressPlan' -Tag 'Unit', 'Private' {

    BeforeAll {
        function Get-TestAddressPlan {
            param($Address = '10.213.1.20', $Record = @{}, $HasReverseZone = $true)
            $values = @{ Address = $Address; Record = $Record; HasReverseZone = $HasReverseZone }
            InModuleScope TestEnvironment -Parameters $values {
                param($Address, $Record, $HasReverseZone)
                $planArgs = @{
                    Fqdn = 'zz-test-web01.zz-test-lab.ipa.example.com'
                    IPAddress = $Address
                    Zone = [PSCustomObject]@{
                        Forward = 'zz-test-lab.ipa.example.com'; Reverse = '213.10.in-addr.arpa.'
                    }
                    RecordByName = $Record
                    HasReverseZone = $HasReverseZone
                }
                Get-FreeIPAHostAddressPlan @planArgs
            }
        }

        $script:OwnPointer = [PSCustomObject]@{ ptrrecord = @('ZZ-test-web01.zz-test-lab.ipa.example.com.') }
        $script:OwnAddress = [PSCustomObject]@{ arecord = @('10.213.1.20') }
    }

    Context 'Core Functionality' {

        It 'sends the address when no record is there, or when the one of that name is of another type' {
            foreach ($record in @{}, @{ 'Forward/zz-test-web01' = [PSCustomObject]@{ txtrecord = @('x') } }) {
                $plan = Get-TestAddressPlan -Record $record

                $plan | Should-HaveType 'FreeIPAHostAddressPlan'
                $plan.Options.Keys | Should-BeCollection @('ip_address')
                $plan.Options['ip_address'] | Should-Be '10.213.1.20'
                $plan.Pointer | Should-BeNull
                $plan.Problem | Should-BeNull
            }
        }

        It 'sends nothing when both records are there and right' {
            $plan = Get-TestAddressPlan -Record @{
                'Forward/zz-test-web01' = $script:OwnAddress
                'Reverse/20.1' = $script:OwnPointer
            }

            $plan.Options.Count | Should-Be 0
            $plan.Pointer | Should-BeNull
            $plan.Problem | Should-BeNull
        }

        It 'sends the address without the reverse record when only that one is there' {
            $plan = Get-TestAddressPlan -Record @{ 'Reverse/20.1' = $script:OwnPointer }

            $plan.Options['ip_address'] | Should-Be '10.213.1.20'
            $plan.Options['no_reverse'] | Should-BeTrue
            $plan.Pointer | Should-BeNull
        }

        It 'names the reverse record to write when only the address record is there' {
            $plan = Get-TestAddressPlan -Record @{ 'Forward/zz-test-web01' = $script:OwnAddress }

            $plan.Options.Count | Should-Be 0
            $plan.Pointer.Zone | Should-Be '213.10.in-addr.arpa.'
            $plan.Pointer.Name | Should-Be '20.1'
            $plan.Pointer.Target | Should-Be 'zz-test-web01.zz-test-lab.ipa.example.com.'
        }

        It 'names no reverse record <Case>' -ForEach @(
            @{ Case = 'without the reverse zone of the seed'; Address = '10.213.1.20'; Zone = $false }
            @{ Case = 'for an address outside it'; Address = '10.21.31.20'; Zone = $true }
        ) {
            $record = @{ 'Forward/zz-test-web01' = [PSCustomObject]@{ arecord = @($Address) } }

            $plan = Get-TestAddressPlan -Address $Address -Record $record -HasReverseZone $Zone

            $plan.Pointer | Should-BeNull
            $plan.Problem | Should-BeNull

            # A new address goes without one too, or FreeIPA writes it into a zone it finds itself.
            $new = Get-TestAddressPlan -Address $Address -Record @{} -HasReverseZone $Zone

            $new.Options['ip_address'] | Should-Be $Address
            $new.Options['no_reverse'] | Should-BeTrue
            $new.Pointer | Should-BeNull
        }
    }

    Context 'Error Handling' {

        It 'has a problem and nothing to send when <Case>' -ForEach @(
            @{ Case = 'the name has another address'; Key = 'Forward/zz-test-web01'
                Record = [PSCustomObject]@{ arecord = @('10.213.1.21') }; Named = '10.213.1.21'
            }
            @{ Case = 'the name has another address as well'; Key = 'Forward/zz-test-web01'
                Record = [PSCustomObject]@{ arecord = @('10.213.1.20', '10.213.1.21') }; Named = '10.213.1.21'
            }
            @{ Case = 'the reverse record names another host'; Key = 'Reverse/20.1'
                Record = [PSCustomObject]@{ ptrrecord = @('other.example.com.') }; Named = 'other.example.com'
            }
        ) {
            $plan = Get-TestAddressPlan -Record @{ $Key = $Record }

            $plan.Problem | Should-BeLikeString "*$Named*Delete the record that is wrong*"
            $plan.Options.Count | Should-Be 0
            $plan.Pointer | Should-BeNull
        }
    }
}

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    The request engine is the only Authentik code that touches the network, so these tests
    mock Invoke-WebRequest itself. What they pin is the Django REST Framework contract the
    rest of the provider relies on: page-number pagination with a 'next' that reaches zero,
    an error body that is either 'detail' or a map of field errors, and Retry-After on a 429.
    A regression in any of these shows up elsewhere as a seed that stops after the first
    hundred users, or an error that says 'Bad Request' where it should name the field.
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

AfterAll {
    # The variables these tests write into the module's scope, which every test file shares,
    # so that the file the shuffle runs next does not meet them.
    InModuleScope TestEnvironment {
        Remove-Variable -Scope Script -ErrorAction SilentlyContinue -Name @(
            'Attempts', 'Fail', 'TestConnection'
        )
    }
}


Describe 'Invoke-AuthentikRequest' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestConnection = @{
                BaseUrl = 'https://auth.example.com'
                AuthorizationHeader = 'Bearer test-token'
            }
            Mock Start-Sleep { }
        }
    }

    Context 'Core Functionality' {

        Context 'Request construction' {

            It 'sends the bearer token and prefixes the path with /api/v3' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null } }

                    $null = Invoke-AuthentikRequest -Method GET -Path '/core/users/me/' -Connection $script:TestConnection

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Uri -eq 'https://auth.example.com/api/v3/core/users/me/' -and
                        $Headers['Authorization'] -eq 'Bearer test-token'
                    }
                }
            }

            It 'drops empty query values and escapes the rest' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null } }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/core/groups/'
                        Connection = $script:TestConnection
                        Query = @{ search = 'ZZ TEST'; path = $null; empty = '' }
                    }
                    $null = Invoke-AuthentikRequest @requestArgs

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Uri -eq 'https://auth.example.com/api/v3/core/groups/?search=ZZ%20TEST'
                    }
                }
            }

            It 'sends the body as UTF-8 bytes so accented data survives' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null } }

                    $accented = 'Z' + [string][char]0xFC + 'rich'
                    $null = Invoke-AuthentikRequest -Method POST -Path '/core/groups/' -Connection $script:TestConnection -Body @{ name = $accented }

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Body -is [byte[]] -and ([System.Text.Encoding]::UTF8.GetString($Body)).Contains($accented)
                    }
                }
            }

            It 'decodes the response from raw UTF-8 bytes rather than trusting the charset' {
                InModuleScope TestEnvironment {
                    $accented = 'Jos' + [string][char]0xE9
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes('{"name":"' + $accented + '"}')
                    Mock Invoke-WebRequest {
                        $stream = [System.IO.MemoryStream]::new($bytes)
                        # 28591 is ISO-8859-1, spelled by number because .NET Framework has no Latin1 property.
                        [PSCustomObject]@{ Content = [System.Text.Encoding]::GetEncoding(28591).GetString($bytes); Headers = @{}; RawContentStream = $stream }
                    }

                    $result = Invoke-AuthentikRequest -Method GET -Path '/core/users/1/' -Connection $script:TestConnection
                    $result.name | Should-Be $accented
                }
            }
        }

        Context 'Pagination' {

            It 'follows the page numbers until next is zero and flattens the results' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        $page = 1
                        if ($Uri -match 'page=(\d+)') { $page = [int]$Matches[1] }
                        $next = if ($page -lt 3) { $page + 1 } else { 0 }
                        $json = '{"pagination":{"next":' + $next + ',"current":' + $page + '},"results":[{"id":' + $page + '}]}'
                        [PSCustomObject]@{ Content = $json; Headers = @{}; RawContentStream = $null }
                    }

                    $result = @(Invoke-AuthentikRequest -Method GET -Path '/core/users/' -Connection $script:TestConnection -Paginate)

                    $result.id | Should-BeCollection @(1, 2, 3)
                    Should-Invoke Invoke-WebRequest -Times 3 -Exactly
                    Should-Invoke Invoke-WebRequest -Times 3 -Exactly -ParameterFilter { $Uri -match 'page_size=100' }
                }
            }

            It 'stops when the server hands back the current page as the next one' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ Content = '{"pagination":{"next":1,"current":1},"results":[{"id":1}]}'; Headers = @{}; RawContentStream = $null }
                    }

                    $result = @(Invoke-AuthentikRequest -Method GET -Path '/core/users/' -Connection $script:TestConnection -Paginate)

                    $result.Count | Should-Be 1
                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                }
            }

            It 'gives a caller that wraps the call in @() an empty array for an empty listing' {
                # The idiom every caller uses. A single item that is itself an empty array would
                # count as one here, which is how the bootstrap once refused to create an account
                # that did not exist.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { [PSCustomObject]@{ Content = '{"pagination":{"next":0},"results":[]}'; Headers = @{}; RawContentStream = $null } }

                    $result = @(Invoke-AuthentikRequest -Method GET -Path '/core/users/' -Connection $script:TestConnection -Paginate)
                    $result.Count | Should-Be 0
                }
            }
        }
    }

    Context 'Error Handling' {

        BeforeEach {
            InModuleScope TestEnvironment {
                $script:Fail = {
                    param($status, $body)
                    $response = [PSCustomObject]@{ StatusCode = $status; Headers = @{} }
                    $exception = [System.Exception]::new('The remote server returned an error.')
                    $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Failed', 'InvalidOperation', $null)
                    $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($body)
                    $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                    throw $record
                }
            }
        }

        Context 'Pagination' {

            It 'refuses -Paginate against an endpoint that is not a listing' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest { [PSCustomObject]@{ Content = '{"pk":1}'; Headers = @{}; RawContentStream = $null } }

                    { Invoke-AuthentikRequest -Method GET -Path '/core/users/1/' -Connection $script:TestConnection -Paginate } |
                        Should-Throw -ExceptionMessage '*paginated listing*'
                }
            }
        }

        It 'surfaces the detail message with the method, path and status' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { & $script:Fail 403 '{"detail":"You do not have permission to perform this action."}' }

                $thrown = $null
                try { $null = Invoke-AuthentikRequest -Method DELETE -Path '/core/users/7/' -Connection $script:TestConnection -MaxRetry 1 } catch { $thrown = $_ }

                $thrown.Exception.Message | Should-Be 'Authentik DELETE /core/users/7/ failed with HTTP 403: You do not have permission to perform this action.'
                $thrown.Exception.InnerException | Should-NotBeNull
            }
        }

        It 'names the field in a validation error' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { & $script:Fail 400 '{"slug":["application with this slug already exists."],"non_field_errors":["Bad combination."]}' }

                $thrown = $null
                try { $null = Invoke-AuthentikRequest -Method POST -Path '/core/applications/' -Connection $script:TestConnection -Body @{ x = 1 } -MaxRetry 1 } catch { $thrown = $_ }

                $thrown.Exception.Message | Should-MatchString 'slug: application with this slug already exists\.'
                $thrown.Exception.Message | Should-MatchString 'Bad combination\.'
            }
        }

        It 'retries a 429 honouring Retry-After and then succeeds' {
            InModuleScope TestEnvironment {
                $script:Attempts = 0
                Mock Invoke-WebRequest {
                    $script:Attempts++
                    if ($script:Attempts -eq 1) {
                        $response = [PSCustomObject]@{ StatusCode = 429; Headers = @{ 'Retry-After' = '3' } }
                        $exception = [System.Exception]::new('Too many requests.')
                        $record = [System.Management.Automation.ErrorRecord]::new($exception, 'Throttled', 'InvalidOperation', $null)
                        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"detail":"Request was throttled."}')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                        throw $record
                    }
                    [PSCustomObject]@{ Content = '{"ok":true}'; Headers = @{}; RawContentStream = $null }
                }

                $result = Invoke-AuthentikRequest -Method GET -Path '/core/users/me/' -Connection $script:TestConnection -WarningAction SilentlyContinue

                $result.ok | Should-BeTrue
                Should-Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 3 }
            }
        }

        It 'does not retry a 4xx that is not a throttle' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { & $script:Fail 404 '{"detail":"Not found."}' }

                try { $null = Invoke-AuthentikRequest -Method GET -Path '/core/users/9/' -Connection $script:TestConnection } catch { $null = $_ }

                Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                Should-NotInvoke Start-Sleep
            }
        }

        It 'returns nothing for a status the caller ignores, and still fails on another' {
            InModuleScope TestEnvironment {
                $requestArgs = @{ Method = 'DELETE'; Path = '/core/users/9/'; Connection = $script:TestConnection }
                Mock Invoke-WebRequest { & $script:Fail 404 '{"detail":"Not found."}' }
                Invoke-AuthentikRequest @requestArgs -IgnoreStatus 404 | Should-BeNull

                Mock Invoke-WebRequest { & $script:Fail 403 '{"detail":"No."}' }
                { Invoke-AuthentikRequest @requestArgs -IgnoreStatus 404 } | Should-Throw -ExceptionMessage '*HTTP 403*'
            }
        }

        It 'retries a transport failure with no status for a GET, and then succeeds' {
            # A dropped connection through a tunnel once aborted a whole teardown sweep. A
            # read is safe to repeat, so it is.
            InModuleScope TestEnvironment {
                $script:Attempts = 0
                Mock Invoke-WebRequest {
                    $script:Attempts++
                    if ($script:Attempts -eq 1) { throw ([System.IO.IOException]::new('Unable to read data from the transport connection.')) }
                    [PSCustomObject]@{ Content = '{"ok":true}'; Headers = @{}; RawContentStream = $null }
                }

                $result = Invoke-AuthentikRequest -Method GET -Path '/events/rules/' -Connection $script:TestConnection -WarningAction SilentlyContinue

                $result.ok | Should-BeTrue
                Should-Invoke Invoke-WebRequest -Times 2 -Exactly
                Should-Invoke Start-Sleep -Times 1 -Exactly
            }
        }

        It 'does not retry a refused redirect, which has no status and is not a transport failure' {
            InModuleScope TestEnvironment {
                # What Invoke-WebRequest raises for a 3xx under -MaximumRedirection 0.
                Mock Invoke-WebRequest {
                    $exception = [System.InvalidOperationException]::new('Operation is not valid due to the current state of the object.')
                    throw [System.Management.Automation.ErrorRecord]::new(
                        $exception, 'MaximumRedirectExceeded', [System.Management.Automation.ErrorCategory]::InvalidOperation, $null)
                }

                { Invoke-AuthentikRequest -Method GET -Path '/core/users' -Connection $script:TestConnection } |
                    Should-Throw -ExceptionMessage '*answered with a redirect*'

                Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                Should-Invoke Start-Sleep -Times 0 -Exactly
            }
        }

        It 'never retries a POST that failed without a status, because the object may exist' {
            InModuleScope TestEnvironment {
                Mock Invoke-WebRequest { throw ([System.IO.IOException]::new('Unable to read data from the transport connection.')) }

                try { $null = Invoke-AuthentikRequest -Method POST -Path '/core/users/' -Body @{ username = 'x' } -Connection $script:TestConnection } catch { $null = $_ }

                Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                Should-NotInvoke Start-Sleep
            }
        }
    }
}

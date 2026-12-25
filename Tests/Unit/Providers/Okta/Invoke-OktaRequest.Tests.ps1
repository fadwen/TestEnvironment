#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    Invoke-WebRequest is mocked throughout, so nothing here reaches a network.

    Two of these are regression tests for defects found while building the module.

    1. The failure message swallowed the inner exception and inlined its stack trace.

       "New-Object System.Exception($a + $b, $inner)" does not call the (message, inner)
       constructor. PowerShell binds the whole parenthesised list as ONE array argument, joins
       it to a string, and matches Exception(string) - so the message came out with twenty
       lines of System.Net internals appended and InnerException was never set. The symptom is
       cosmetic until you try to inspect the inner exception and find there isn't one.

    2. Pagination could loop forever.

       Okta will return a Link rel="next" pointing at the page you just fetched. Without a
       comparison against the current URL, -Paginate spins on it until the agent count runs
       out.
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
            'Answers', 'Calls', 'DropId', 'PageCount', 'TestConnection'
        )
    }
}


Describe 'Invoke-OktaRequest' -Tag 'Unit', 'Private' {

    BeforeEach {
        InModuleScope TestEnvironment {
            $script:TestConnection = @{
                OrgUrl = 'https://trial-123456.okta.com'
                AuthorizationHeader = 'SSWS test'
            }
        }
    }

    Context 'Core Functionality' {

        Context 'Request construction' {

            It 'sends the body as UTF-8 bytes so accented data survives' {
                # Handing Invoke-WebRequest a string lets Windows PowerShell pick the encoding,
                # and it picks one that turns every accented character into a question mark.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null }
                    }

                    $accented = [string][char]0x5A + [string][char]0xFC + 'rich'
                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/api/v1/groups'
                        Connection = $script:TestConnection
                        Body = @{ name = $accented }
                    }
                    $null = Invoke-OktaRequest @requestArgs

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Body -is [byte[]] -and
                        ([System.Text.Encoding]::UTF8.GetString($Body)).Contains($accented)
                    }
                }
            }

            It 'appends and URL-encodes query parameters' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/api/v1/users'
                        Connection = $script:TestConnection
                        Query = @{ filter = 'status eq "ACTIVE"' }
                    }
                    $null = Invoke-OktaRequest @requestArgs

                    # AbsoluteUri, not ToString(). Invoke-WebRequest types -Uri as [uri], and
                    # Uri.ToString() UNESCAPES the string it returns, so interpolating the object
                    # hands back the decoded form and the assertion tests nothing.
                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        $Uri.AbsoluteUri.EndsWith('?filter=status%20eq%20%22ACTIVE%22')
                    }
                }
            }

            It 'omits the Authorization header when the connection carries none' -Tag 'Safety' {
                # The token endpoint rejects a request that presents both a client assertion and an
                # Authorization header.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ Content = '{}'; Headers = @{}; RawContentStream = $null }
                    }

                    $requestArgs = @{
                        Method = 'POST'
                        Path = '/oauth2/v1/token'
                        Connection = @{ OrgUrl = 'https://trial-123456.okta.com'; AuthorizationHeader = $null }
                        Body = 'grant_type=client_credentials'
                        ContentType = 'application/x-www-form-urlencoded'
                    }
                    $null = Invoke-OktaRequest @requestArgs

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter {
                        -not $Headers.ContainsKey('Authorization')
                    }
                }
            }

            It 'decodes the response from the raw bytes rather than the parsed content' {
                # Okta sends application/json with no charset, and Windows PowerShell then decodes
                # it as Latin-1. Reading RawContentStream is what keeps accents intact.
                InModuleScope TestEnvironment {
                    $accented = 'Ni' + [string][char]0xF1 + 'o'
                    $json = '{"name":"' + $accented + '"}'
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)

                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{
                            # Deliberately wrong, to prove it is not the source that is used.
                            Content = '{"name":"mojibake"}'
                            Headers = @{}
                            RawContentStream = [System.IO.MemoryStream]::new($bytes)
                        }
                    }

                    $result = Invoke-OktaRequest -Method GET -Path '/api/v1/groups/x' -Connection $script:TestConnection

                    $result.name | Should-Be $accented
                }
            }
        }

        Context 'Pagination' {

            It 'follows the Link rel="next" header across pages' {
                InModuleScope TestEnvironment {
                    $script:PageCount = 0

                    Mock Invoke-WebRequest {
                        $script:PageCount++
                        if ($script:PageCount -eq 1) {
                            $next = '<https://trial-123456.okta.com/api/v1/users?after=a>; rel="next"'
                            return [PSCustomObject]@{
                                Content = '[{"id":"a"}]'
                                Headers = @{ Link = $next }
                                RawContentStream = $null
                            }
                        }
                        return [PSCustomObject]@{ Content = '[{"id":"b"}]'; Headers = @{}; RawContentStream = $null }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/api/v1/users'
                        Connection = $script:TestConnection
                        Paginate = $true
                    }
                    $result = @(Invoke-OktaRequest @requestArgs)

                    $result.Count | Should-Be 2
                    @($result.id) | Should-BeCollection @('a', 'b')
                }
            }

            It 'stops when the next link points at the page it just fetched' {
                # Okta really does do this. Without the guard the loop never ends.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{
                            Content = '[{"id":"a"}]'
                            Headers = @{ Link = '<https://trial-123456.okta.com/api/v1/users>; rel="next"' }
                            RawContentStream = $null
                        }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/api/v1/users'
                        Connection = $script:TestConnection
                        Paginate = $true
                    }
                    $result = @(Invoke-OktaRequest @requestArgs)

                    $result.Count | Should-Be 1
                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                }
            }

            It 'returns an empty array rather than null when there is nothing to page' {
                # @() and $null behave differently under .Count on Windows PowerShell, and every
                # caller of this treats the result as a collection.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{ Content = '[]'; Headers = @{}; RawContentStream = $null }
                    }

                    $requestArgs = @{
                        Method = 'GET'
                        Path = '/api/v1/users'
                        Connection = $script:TestConnection
                        Paginate = $true
                    }
                    $result = Invoke-OktaRequest @requestArgs

                    @($result).Count | Should-Be 0
                }
            }
        }
    }

    Context 'Error Handling' {

        Context 'Error reporting' {

            It 'surfaces the Okta errorSummary rather than the generic HTTP message' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        $response = [PSCustomObject]@{ StatusCode = 400 }
                        $exception = [System.Exception]::new('The remote server returned an error.')
                        $record = [System.Management.Automation.ErrorRecord]::new(
                            $exception, 'BadRequest', 'InvalidOperation', $null)
                        $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new(
                            '{"errorCode":"E0000001","errorSummary":"Api validation failed","errorCauses":' +
                            '[{"errorSummary":"login: An object with this field already exists"}]}')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                        throw $record
                    }

                    $thrown = $null
                    try {
                        $requestArgs = @{
                            Method = 'POST'
                            Path = '/api/v1/users'
                            Connection = $script:TestConnection
                            Body = @{ x = 1 }
                            MaxRetry = 1
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch { $thrown = $_ }

                    $thrown.Exception.Message | Should-MatchString 'An object with this field already exists'
                }
            }

            It 'keeps the failure message to one line and preserves the inner exception' {
                # The regression. A concatenation inside New-Object's argument list is bound as one
                # array, so the message absorbed the inner exception's whole ToString and
                # InnerException was left null.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        throw ([System.Exception]::new("Something failed.`nStack line one`nStack line two"))
                    }

                    $thrown = $null
                    try {
                        $requestArgs = @{
                            Method = 'GET'
                            Path = '/api/v1/users'
                            Connection = $script:TestConnection
                            MaxRetry = 1
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch { $thrown = $_ }

                    @($thrown.Exception.Message -split "`n").Count | Should-Be 1
                    $thrown.Exception.InnerException | Should-NotBeNull
                }
            }

            It 'takes a 404 as done for a DELETE that was carried out and then repeated' {
                # A gateway answers 502 after the object has gone, so the second DELETE finds nothing.
                InModuleScope TestEnvironment {
                    $script:Answers = [System.Collections.Generic.Queue[int]]::new([int[]](502, 404, 502, 404, 403))
                    Mock Start-Sleep { }
                    Mock Invoke-WebRequest {
                        $status = $script:Answers.Dequeue()
                        $exception = [System.Exception]::new("status $status")
                        $response = [PSCustomObject]@{ StatusCode = $status; Headers = @{} }
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                        throw [System.Management.Automation.ErrorRecord]::new(
                            $exception, 'Refused', 'InvalidOperation', $null)
                    }
                    $requestArgs = @{
                        Method = 'DELETE'
                        Path = '/api/v1/groups/g1'
                        Connection = $script:TestConnection
                        WarningAction = 'SilentlyContinue'
                    }

                    Invoke-OktaRequest @requestArgs -IgnoreStatus 404 | Should-BeNull
                    Should-Invoke Invoke-WebRequest -Times 2 -Exactly

                    # Without the parameter it is still a failure, and so is any other status.
                    { Invoke-OktaRequest @requestArgs } | Should-Throw -ExceptionMessage '*HTTP 404*'
                    { Invoke-OktaRequest @requestArgs -IgnoreStatus 404 } |
                        Should-Throw -ExceptionMessage '*HTTP 403*'
                }
            }

            It 'sends a DELETE again after a dropped connection, and takes the 404 that answers it' {
                InModuleScope TestEnvironment {
                    $script:Calls = 0
                    Mock Invoke-WebRequest {
                        $script:Calls++
                        if ($script:Calls -eq 1) { throw 'The connection was closed.' }
                        $exception = [System.Exception]::new('Not found')
                        $response = [PSCustomObject]@{ StatusCode = 404 }
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                        throw $exception
                    }
                    Mock Start-Sleep { }
                    $requestArgs = @{
                        Method = 'DELETE'
                        Path = '/api/v1/groups/g1'
                        IgnoreStatus = 404
                        Connection = $script:TestConnection
                        WarningVariable = 'warned'
                        WarningAction = 'SilentlyContinue'
                    }

                    Invoke-OktaRequest @requestArgs | Should-BeNull

                    $script:Calls | Should-Be 2
                    "$($warned[0])" | Should-BeLikeString 'Okta could not be reached (*closed*) for DELETE*'
                }
            }

            It 'sends <Method> once after <Case>' -ForEach @(
                @{ Method = 'POST'; Case = 'a dropped connection'; ErrorId = 'Dropped' }
                @{ Method = 'PUT'; Case = 'a dropped connection'; ErrorId = 'Dropped' }
                @{ Method = 'GET'; Case = 'a refused redirect'; ErrorId = 'TestWebRequestRedirectRefused' }
                @{ Method = 'DELETE'; Case = 'a refused redirect'; ErrorId = 'TestWebRequestRedirectRefused' }
            ) {
                InModuleScope TestEnvironment -Parameters @{ Method = $Method; ErrorId = $ErrorId } {
                    param($Method, $ErrorId)
                    $script:DropId = $ErrorId
                    Mock Invoke-TestWebRequest {
                        throw [System.Management.Automation.ErrorRecord]::new(
                            [System.Exception]::new('No status'), $script:DropId, 'ConnectionError', $null)
                    }
                    Mock Start-Sleep { }

                    { Invoke-OktaRequest -Method $Method -Path '/api/v1/users' -Connection $script:TestConnection } |
                        Should-Throw -ExceptionMessage "Okta $Method /api/v1/users failed: *"

                    Should-Invoke Invoke-TestWebRequest -Times 1 -Exactly
                }
            }

            It 'does not retry a client error' {
                # Retrying a 400 five times turns one clear failure into five identical ones and
                # multiplies the rate limit cost of a bad request by five.
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        $response = [PSCustomObject]@{ StatusCode = 400 }
                        $exception = [System.Exception]::new('Bad request')
                        $exception | Add-Member -NotePropertyName Response -NotePropertyValue $response
                        throw $exception
                    }

                    try {
                        $requestArgs = @{
                            Method = 'GET'
                            Path = '/api/v1/users'
                            Connection = $script:TestConnection
                            MaxRetry = 5
                        }
                        $null = Invoke-OktaRequest @requestArgs
                    } catch { $null = $_ }

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                }
            }
        }

        Context 'Pagination' {

            It 'refuses a next link to another origin before the credential is sent there' -Tag 'Safety' {
                InModuleScope TestEnvironment {
                    Mock Invoke-WebRequest {
                        [PSCustomObject]@{
                            Content = '[{"id":"a"}]'
                            Headers = @{ Link = '<https://elsewhere.example/api/v1/users?after=a>; rel="next"' }
                            RawContentStream = $null
                        }
                    }

                    { Invoke-OktaRequest -Method GET -Path '/api/v1/users' -Connection $script:TestConnection -Paginate } |
                        Should-Throw -ExceptionMessage '*next-page link that is not an absolute address on the origin that was asked*'

                    Should-Invoke Invoke-WebRequest -Times 1 -Exactly
                    Should-Invoke Invoke-WebRequest -Times 0 -Exactly -ParameterFilter { $Uri -like '*elsewhere.example*' }
                }
            }
        }
    }
}

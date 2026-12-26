#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '6.3.0' }

<#
    No request leaves the process here. The real function runs against an HttpClient built over
    a compiled stub handler, which records the request it was handed and answers with the bytes
    the test gave it. Every other FreeIPA suite mocks this function away, so this file is the
    one place its result and its text encoding are pinned.

    The handler is compiled, not a script block or a PowerShell class: HttpClient may call it on
    a thread that has no runspace.
#>

BeforeAll {
    $unitRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
    $script:ModuleRoot = Split-Path -Path (Split-Path -Path $unitRoot -Parent) -Parent
    if (-not (Get-Module -Name TestEnvironment)) {
        Import-Module -Name (Join-Path -Path $script:ModuleRoot -ChildPath 'TestEnvironment.psd1')
    }

    if (-not ('TestEnvironment.Tests.FreeIPAStubHandler' -as [type])) {
        $source = @'
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

namespace TestEnvironment.Tests
{
    public sealed class FreeIPAStubHandler : HttpMessageHandler
    {
        private readonly List<KeyValuePair<string, string>> responseHeaders =
            new List<KeyValuePair<string, string>>();

        public int StatusCode = 200;
        public byte[] ResponseBytes = new byte[0];
        public string ResponseContentType = "application/json";

        public int Calls;
        public string RequestMethod;
        public string RequestUri;
        public string RequestAccept;
        public string RequestContentType;
        public byte[] RequestBytes;

        public void AddResponseHeader(string name, string value)
        {
            responseHeaders.Add(new KeyValuePair<string, string>(name, value));
        }

        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            RequestMethod = request.Method.Method;
            RequestUri = request.RequestUri.AbsoluteUri;
            RequestAccept = request.Headers.Accept.ToString();
            if (request.Content != null)
            {
                RequestBytes = request.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult();
                RequestContentType = request.Content.Headers.ContentType.ToString();
            }

            HttpResponseMessage response = new HttpResponseMessage((HttpStatusCode)StatusCode);
            ByteArrayContent content = new ByteArrayContent(ResponseBytes);
            if (!String.IsNullOrEmpty(ResponseContentType))
            {
                content.Headers.TryAddWithoutValidation("Content-Type", ResponseContentType);
            }
            response.Content = content;
            foreach (KeyValuePair<string, string> header in responseHeaders)
            {
                response.Headers.TryAddWithoutValidation(header.Key, header.Value);
            }
            return Task.FromResult(response);
        }
    }
}
'@
        # Windows PowerShell does not load or reference System.Net.Http by itself.
        $addTypeArgs = @{ TypeDefinition = $source; ErrorAction = 'Stop' }
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
            $addTypeArgs['ReferencedAssemblies'] = @('System.Net.Http')
        }
        Add-Type @addTypeArgs
    }

    # Built from code points so that this file stays ASCII: a precomposed e-acute, an e with a
    # combining acute, a Han character and a character above the basic plane.
    $script:AccentedText = -join @(
        'Jos', [string][char]0xE9, ' Jose', [string][char]0x301, ' ', [string][char]0x6F22, ' ',
        [char]::ConvertFromUtf32(0x1F600)
    )
}


Describe 'Send-FreeIPAHttpRequest' -Tag 'Unit', 'Private' {

    BeforeEach {
        $script:Handler = [TestEnvironment.Tests.FreeIPAStubHandler]::new()
        $script:Client = [System.Net.Http.HttpClient]::new($script:Handler)
        $script:Connection = @{ BaseUrl = 'https://ipa.example.com/'; Client = $script:Client }
    }

    AfterEach {
        $script:Client.Dispose()
    }

    Context 'Core Functionality' {

        It 'returns a FreeIPAHttpResponse with an integer status, the headers and the body' {
            $script:Handler.ResponseBytes = [System.Text.Encoding]::UTF8.GetBytes('{"result": 1}')
            $script:Handler.AddResponseHeader('X-IPA-Pwchange-Result', 'ok')
            $script:Handler.AddResponseHeader('X-Test-Many', 'one')
            $script:Handler.AddResponseHeader('X-Test-Many', 'two')
            $connection = $script:Connection

            $reply = InModuleScope TestEnvironment -Parameters @{ Connection = $connection } {
                Send-FreeIPAHttpRequest -Connection $Connection -Path '/ipa/session/json' -Json '{}'
            }

            $reply | Should-HaveType 'FreeIPAHttpResponse'
            $reply.StatusCode | Should-HaveType ([int])
            $reply.StatusCode | Should-Be 200
            $reply.Body | Should-Be '{"result": 1}'
            Should-HaveType -Actual $reply.Headers -Expected ([hashtable])
            $reply.Headers['X-IPA-Pwchange-Result'] | Should-Be 'ok'
            # A header sent twice is one string, so a caller never meets an array.
            $reply.Headers['X-Test-Many'] | Should-HaveType ([string])
            $reply.Headers['X-Test-Many'] | Should-Be 'one, two'
            $script:Handler.Calls | Should-Be 1
        }

        It 'posts a JSON body as UTF-8 bytes to the path under the server' {
            $json = '{"name": "' + $script:AccentedText + '"}'
            $connection = $script:Connection

            $null = InModuleScope TestEnvironment -Parameters @{ Connection = $connection; Json = $json } {
                Send-FreeIPAHttpRequest -Connection $Connection -Path '/ipa/session/json' -Json $Json
            }

            $script:Handler.RequestMethod | Should-Be 'POST'
            $script:Handler.RequestUri | Should-Be 'https://ipa.example.com/ipa/session/json'
            $script:Handler.RequestAccept | Should-Be 'application/json'
            $script:Handler.RequestContentType | Should-Be 'application/json; charset=utf-8'
            $expected = [System.BitConverter]::ToString([System.Text.Encoding]::UTF8.GetBytes($json))
            [System.BitConverter]::ToString($script:Handler.RequestBytes) | Should-Be $expected
        }

        It 'posts a form URL-encoded, with the Accept header it was given' {
            $connection = $script:Connection

            $null = InModuleScope TestEnvironment -Parameters @{ Connection = $connection } {
                $requestArgs = @{
                    Connection = $Connection
                    Path = '/ipa/session/login_password'
                    Form = @{ user = 'svc seed' }
                    Accept = 'text/plain'
                }
                Send-FreeIPAHttpRequest @requestArgs
            }

            $script:Handler.RequestUri | Should-Be 'https://ipa.example.com/ipa/session/login_password'
            $script:Handler.RequestAccept | Should-Be 'text/plain'
            $script:Handler.RequestContentType | Should-Be 'application/x-www-form-urlencoded'
            [System.Text.Encoding]::ASCII.GetString($script:Handler.RequestBytes) | Should-Be 'user=svc+seed'
        }

        It 'reads the body as UTF-8 when the reply declares <Declared>' -ForEach @(
            @{ Declared = 'no charset'; ContentType = 'application/json' }
            @{ Declared = 'ISO-8859-1'; ContentType = 'application/json; charset=iso-8859-1' }
            @{ Declared = 'no content type'; ContentType = '' }
        ) {
            $script:Handler.ResponseContentType = $ContentType
            $script:Handler.ResponseBytes = [System.Text.Encoding]::UTF8.GetBytes($script:AccentedText)
            $connection = $script:Connection

            $reply = InModuleScope TestEnvironment -Parameters @{ Connection = $connection } {
                Send-FreeIPAHttpRequest -Connection $Connection -Path '/ipa/session/json' -Json '{}'
            }

            # Ordinal, because -eq calls a decomposed and a precomposed name equal.
            $isSame = [string]::Equals($reply.Body, $script:AccentedText, [System.StringComparison]::Ordinal)
            $isSame | Should-BeTrue
        }

        It 'returns an empty string for a reply with no body' {
            $connection = $script:Connection

            $reply = InModuleScope TestEnvironment -Parameters @{ Connection = $connection } {
                Send-FreeIPAHttpRequest -Connection $Connection -Path '/ipa/session/json' -Json '{}'
            }

            $reply.Body | Should-HaveType ([string])
            $reply.Body | Should-Be ''
        }

        It 'returns a refusal as a reply and does not throw' {
            $script:Handler.StatusCode = 401
            $script:Handler.AddResponseHeader('X-IPA-Rejection-Reason', 'password-expired')
            $connection = $script:Connection

            $reply = InModuleScope TestEnvironment -Parameters @{ Connection = $connection } {
                Send-FreeIPAHttpRequest -Connection $Connection -Path '/ipa/session/json' -Json '{}'
            }

            $reply | Should-HaveType 'FreeIPAHttpResponse'
            $reply.StatusCode | Should-Be 401
            $reply.Headers['X-IPA-Rejection-Reason'] | Should-Be 'password-expired'
        }
    }

    Context 'Error Handling' {

        It 'throws when the connection holds no client' {
            {
                InModuleScope TestEnvironment {
                    $connection = @{ BaseUrl = 'https://ipa.example.com'; Client = $null }
                    Send-FreeIPAHttpRequest -Connection $connection -Path '/ipa/session/json' -Json '{}'
                }
            } | Should-Throw -ExceptionMessage '*holds no HTTP client*'
            $script:Handler.Calls | Should-Be 0
        }
    }
}

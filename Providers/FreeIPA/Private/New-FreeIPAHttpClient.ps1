function New-FreeIPAHttpClient {
    <#
    .SYNOPSIS
        Builds the HTTP client a FreeIPA connection sends every request through

    .DESCRIPTION
        FreeIPA authenticates a browser-style session: a form login sets a cookie, and every
        JSON-RPC call after it carries that cookie and a Referer header naming the server. One
        HttpClient per connection holds both, in both PowerShell editions, which is why this is
        not Invoke-WebRequest: a session variable would do the cookie, but nothing in
        Invoke-WebRequest pins a certificate authority on Windows PowerShell.

        A FreeIPA server almost always presents a certificate from the realm's own CA, which
        the machine running this module does not trust. Rather than turning certificate
        validation off, the CA is pinned: given its PEM, the handler accepts a server
        certificate only if it chains to exactly that CA, and refuses anything else including
        a certificate the operating system would have trusted. The validation runs inside a
        small compiled class, because a PowerShell script block handed to HttpClient as a
        callback runs on a thread with no runspace and fails there. Without a PEM the operating
        system's trust store decides, as it would for any other HTTPS call.

    .PARAMETER BaseUrl
        The server URL, for the Referer header.

    .PARAMETER CaCertificate
        The PEM text of the certificate authority to pin, or nothing to use the OS trust store.

    .INPUTS
        None.

    .OUTPUTS
        FreeIPAHttpClient with Client, the HttpClient with cookies enabled and the Referer header
        set, and Cookies, the container the session cookie lands in.

    .EXAMPLE
        $http = New-FreeIPAHttpClient -BaseUrl https://ipa.example.com -CaCertificate $pem

        DESCRIPTION: Builds a client that trusts only the realm's CA
        OUTPUT: The client and its cookie container
        USE CASE: Connect-FreeIPAEnvironment, and the bootstrap's handover check

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '',
        Justification = 'Builds an in-memory client and changes nothing outside the process.')]
    [CmdletBinding()]
    [OutputType('FreeIPAHttpClient')]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter()]
        [string]$CaCertificate
    )

    # An older Windows PowerShell names Ssl3 and Tls and nothing newer. TLS 1.2 is added to such
    # a set and nothing is removed, and SystemDefault is left for the operating system: either
    # change would alter behaviour for everything else in the session.
    $runtime = Get-TestRuntime
    if ($runtime.Edition -eq 'Desktop') {
        $enabledProtocol = [System.Net.ServicePointManager]::SecurityProtocol
        $neededProtocol = Resolve-TestSecurityProtocol -Current $enabledProtocol
        if ($neededProtocol -ne $enabledProtocol) {
            [System.Net.ServicePointManager]::SecurityProtocol = $neededProtocol
        }
        Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
    }

    $handler = $null
    if (-not [string]::IsNullOrWhiteSpace($CaCertificate)) {
        if (-not ('TestEnvironment.FreeIPA.PinnedCaHandler' -as [type])) {
            # Compiled once per session. The chain is built with the pinned CA offered as an
            # extra store and unknown authorities allowed, and then the root the chain ended
            # on has to be the pinned CA itself; that is the check, not the chain status.
            $source = @'
using System;
using System.Net.Http;
using System.Security.Cryptography.X509Certificates;

namespace TestEnvironment.FreeIPA
{
    public static class PinnedCaHandler
    {
        public static HttpClientHandler Create(X509Certificate2 ca)
        {
            var handler = new HttpClientHandler();
            handler.UseCookies = true;
            handler.AllowAutoRedirect = false;
            handler.CookieContainer = new System.Net.CookieContainer();
            handler.ServerCertificateCustomValidationCallback = (request, cert, chain, errors) =>
            {
                if (cert == null) { return false; }
                var check = new X509Chain();
                check.ChainPolicy.ExtraStore.Add(ca);
                check.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
                check.ChainPolicy.VerificationFlags = X509VerificationFlags.AllowUnknownCertificateAuthority;
                if (!check.Build(cert)) { return false; }
                var root = check.ChainElements[check.ChainElements.Count - 1].Certificate;
                return string.Equals(root.Thumbprint, ca.Thumbprint, StringComparison.OrdinalIgnoreCase);
            };
            return handler;
        }
    }
}
'@
            # One literal per edition rather than a key added afterwards, so every key the call
            # is given is written where a reader of the source, or the contract tests, can see it.
            if ($runtime.Edition -eq 'Desktop') {
                $addTypeArgs = @{
                    TypeDefinition = $source
                    ReferencedAssemblies = @('System.Net.Http')
                    ErrorAction = 'Stop'
                }
            } else {
                $addTypeArgs = @{ TypeDefinition = $source; ErrorAction = 'Stop' }
            }
            Add-Type @addTypeArgs
        }

        $certificate = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new(
            [System.Text.Encoding]::ASCII.GetBytes($CaCertificate))
        $handler = [TestEnvironment.FreeIPA.PinnedCaHandler]::Create($certificate)
    } else {
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.UseCookies = $true
        # A redirect is not followed: the session cookie would go to wherever it pointed.
        $handler.AllowAutoRedirect = $false
        $handler.CookieContainer = [System.Net.CookieContainer]::new()
    }

    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(5)
    $client.DefaultRequestHeaders.Referrer = [uri]('{0}/ipa' -f $BaseUrl.TrimEnd('/'))

    return [PSCustomObject]@{
        PSTypeName = 'FreeIPAHttpClient'
        Client = $client
        Cookies = $handler.CookieContainer
    }
}

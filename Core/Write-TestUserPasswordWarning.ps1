function Write-TestUserPasswordWarning {
    <#
    .SYNOPSIS
        Warns that the password generated for the seeded users was not kept

    .DESCRIPTION
        The one text for a run that generated a password for its users, wrote it to no file and
        does not return the result that holds it. The user step writes it when it was not given
        -PassThru or ends on an error before its result. The seed of a provider writes it when it
        was not given -PassThru: a seed always asks the step for its result, so the step cannot know that
        the result goes no further. The Okta seed also writes it for a run that is stopped before its last
        step. It does not for a step that failed: with -PassThru the result is written before the error
        that ends the seed under Stop, and the seed cannot see that its caller assigned the call to a
        variable, which does not receive the result then.

    .INPUTS
        None.

    .OUTPUTS
        None. A warning is written.

    .EXAMPLE
        Write-TestUserPasswordWarning

        Says that nobody can sign in as the users of this run, and how to seed them so that
        somebody can.

    .NOTES
        Author: Jeffrey Stuhr
        Blog: https://www.techbyjeff.net
        LinkedIn: https://www.linkedin.com/in/jeffrey-stuhr-034214aa/
    #>

    [CmdletBinding()]
    [OutputType([void])]
    param()

    Write-Warning ('The password generated for the seeded users was not kept in a file, and no result ' +
        'returns it, because -PassThru was not given or an error ended the command, so it cannot be ' +
        'recovered. To sign in as a seeded user, give -ExportPasswordFile, -PassThru or a password of ' +
        'your own with -AccountPassword on the run that creates the users: a later run leaves the ' +
        'password of a user that exists alone. ' +
        'For the users of this run, reset the password, or remove the seed with Remove-TestEnvironment ' +
        'and seed again.')
}

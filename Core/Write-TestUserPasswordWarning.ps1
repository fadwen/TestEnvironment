function Write-TestUserPasswordWarning {
    <#
    .SYNOPSIS
        Warns that the password generated for the seeded users was not kept

    .DESCRIPTION
        The one text for a run that generated a password for its users, wrote it to no file and
        does not return the result that holds it. The user step writes it when it was not given
        -PassThru, and the seed of a provider when it was not: a seed always asks the step for
        its result, so the step cannot know that the result goes no further.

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

    Write-Warning ('The password generated for the seeded users was not kept in a file, and it was not ' +
        'returned because -PassThru was not given, so it cannot be recovered. To sign in as a seeded ' +
        'user, give -ExportPasswordFile, -PassThru or a password of your own with -AccountPassword on ' +
        'the run that creates the users: a later run leaves the password of a user that exists alone. ' +
        'For the users of this run, reset the password, or remove the seed with Remove-TestEnvironment ' +
        'and seed again.')
}

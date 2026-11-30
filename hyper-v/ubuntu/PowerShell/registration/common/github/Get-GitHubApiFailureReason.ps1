<#
.NOTES
    Do not run this file directly. It is intended to be dot-sourced by
    register-runners.ps1 and deregister-runners.ps1.
#>

# ---------------------------------------------------------------------------
# Get-GitHubApiFailureReason
#   Explains a GitHub API call that GitHub refused, or that got no answer, as
#   `<reason> (<fix>)`. A bare status says neither why nor what to do: a 403
#   may be a missing scope or a spent request budget, and a 404 is also how
#   GitHub hides a repository the token cannot see.
#
#   The rules come from github-api-failure-reasons.json, which the Ansible
#   flow reads too, so both implementations explain a failure in the same
#   words. The first rule that matches wins; the file's description names
#   the rule fields.
# ---------------------------------------------------------------------------

function Get-GitHubApiFailureReason {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        # The HTTP status, or -1 when no answer came at all.
        [Parameter(Mandatory)]
        [int] $StatusCode,

        # GitHub's own `message`; empty when it sent none.
        [Parameter()]
        [string] $Message = '',

        # Whether GitHub signalled a spent request budget.
        [Parameter()]
        [switch] $IsRateLimited,

        [Parameter()]
        [string] $RulesPath = (
            Join-Path $PSScriptRoot '..\..\..\..\shared\github-api-failure-reasons.json')
    )

    $statusPlaceholder = '{status}'

    $rules = (Get-Content `
        -LiteralPath $RulesPath `
        -Raw |
        ConvertFrom-Json).
        rules

    $matchingRule = $rules |
        Where-Object {

            $fields = $_.PSObject.Properties

            $isStatusListed = -not $fields['statuses'] `
                -or $StatusCode -in $_.statuses

            $isStatusHighEnough = -not $fields['statusAtLeast'] `
                -or $StatusCode -ge $_.statusAtLeast

            $isRateLimitMet = -not ($fields['whenRateLimited'] `
                -and $_.whenRateLimited) -or $IsRateLimited

            $isStatusListed `
                -and $isStatusHighEnough `
                -and $isRateLimitMet
        } |
        Select-Object -First 1

    $quotesMessage = $matchingRule.PSObject.Properties['quotesGitHubMessage'] `
        -and $matchingRule.quotesGitHubMessage

    $gitHubSays = ($quotesMessage -and $Message) `
        ? "GitHub says `"$Message`"; " `
        : ''

    $reason = $matchingRule.
        reason.
        Replace($statusPlaceholder, "$StatusCode")

    $fix = $matchingRule.
        fix.
        Replace($statusPlaceholder, "$StatusCode")

    "$reason ($gitHubSays$fix)"
}

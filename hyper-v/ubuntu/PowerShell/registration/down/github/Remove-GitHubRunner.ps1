<#
.NOTES
    Do not run this file directly. It is intended to be dot-sourced by
    deregister-runners.ps1 after Common.PowerShell is loaded.
#>

# ---------------------------------------------------------------------------
# Remove-GitHubRunner
#   Deletes a runner registration from GitHub via the REST API. Used in
#   force mode when the VM is unreachable and config.sh remove cannot run.
#
#   404 is treated as success - the runner is already gone, which is the
#   desired end state. This makes the function safe to call regardless of
#   prior partial runs (idempotency). Any other refusal fails with its
#   reason and fix.
#
#   RunnerId is the numeric GitHub runner ID returned by
#   Get-GitHubRunnerRegistration. GithubUrl is used to derive the owner
#   and repo for the API endpoint.
# ---------------------------------------------------------------------------

function Remove-GitHubRunner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Token,

        [Parameter(Mandatory)]
        [string] $GithubUrl,

        [Parameter(Mandatory)]
        [int] $RunnerId
    )

    $parts = $GithubUrl.
        TrimEnd('/') `
        -split '/'

    $owner = $parts[-2]
    $repo = $parts[-1]

    $alreadyGoneStatusCode = 404

    Invoke-RunnerGitHubApi `
        -Token $Token `
        -Endpoint "repos/$owner/$repo/actions/runners/$RunnerId" `
        -Method 'Delete' `
        -ToleratedStatusCode $alreadyGoneStatusCode
}

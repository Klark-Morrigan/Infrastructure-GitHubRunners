<#
.NOTES
    Do not run this file directly. It is intended to be dot-sourced by
    register-runners.ps1 and deregister-runners.ps1 after Common.PowerShell
    and Infrastructure.GitHub are loaded.
#>

# ---------------------------------------------------------------------------
# Invoke-RunnerGitHubApi
#   Every GitHub API call the runner flows make goes through here, so a
#   refused call fails with why GitHub refused it and the fix rather than
#   the raw Invoke-RestMethod error. The raw error names neither; a 401
#   from an expired token reads the same as any other HTTP failure.
#
#   The failed call is named by method and endpoint, which carry no token.
#   The original error rides along as the inner exception.
# ---------------------------------------------------------------------------

function Invoke-RunnerGitHubApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Token,

        # Path relative to https://api.github.com/.
        [Parameter(Mandatory)]
        [string] $Endpoint,

        [Parameter()]
        [string] $Method = 'Get',

        # Refusals that still mean success, such as a 404 on deleting a
        # runner that is already gone. The call then returns nothing.
        [Parameter()]
        [int[]] $ToleratedStatusCode = @()
    )

    try {
        Invoke-GitHubApi `
            -Token $Token `
            -Endpoint $Endpoint `
            -Method $Method
    }
    catch {
        $failure = ConvertFrom-GitHubApiError -ErrorRecord $_

        if ($null -eq $failure) {
            throw
        }

        if ($failure.StatusCode -in $ToleratedStatusCode) {
            return
        }

        $reason = Get-GitHubApiFailureReason `
            -StatusCode $failure.StatusCode `
            -Message $failure.Message `
            -IsRateLimited:$failure.IsRateLimited

        throw [System.InvalidOperationException]::new(
            "GitHub API $($Method.ToUpperInvariant()) $Endpoint failed: $reason",
            $_.Exception)
    }
}

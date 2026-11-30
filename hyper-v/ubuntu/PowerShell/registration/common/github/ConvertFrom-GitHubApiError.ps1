<#
.NOTES
    Do not run this file directly. It is intended to be dot-sourced by
    register-runners.ps1 and deregister-runners.ps1.
#>

# ---------------------------------------------------------------------------
# ConvertFrom-GitHubApiError
#   Reads what Get-GitHubApiFailureReason needs from the error a failed
#   Invoke-GitHubApi call throws: the HTTP status, GitHub's own message, and
#   whether the token's request budget is spent.
#
#   Invoke-RestMethod throws an HttpResponseException when GitHub answered,
#   and a bare HttpRequestException when no answer came at all (status -1).
#   Any other error is not a refused call, so this returns $null and the
#   caller rethrows it unexplained.
#
#   A spent budget shows as a remaining count of 0 (GitHub's primary rate
#   limit) or a Retry-After header (its secondary limit).
# ---------------------------------------------------------------------------

function ConvertFrom-GitHubApiError {
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord] $ErrorRecord
    )

    $noAnswerStatusCode = -1
    $remainingHeader = 'X-RateLimit-Remaining'
    $retryAfterHeader = 'Retry-After'
    $exception = $ErrorRecord.Exception

    if ($exception -isnot [System.Net.Http.HttpRequestException]) {
        return $null
    }

    $isAnswered = $exception -is [Microsoft.PowerShell.Commands.HttpResponseException]
    $response = $isAnswered `
        ? $exception.Response `
        : $null

    if ($null -eq $response) {
        return [PSCustomObject] @{
            StatusCode = $noAnswerStatusCode
            Message = ''
            IsRateLimited = $false
        }
    }

    $remainingValues = $null

    $isBudgetSpent = $response.
            Headers.
            TryGetValues(
                $remainingHeader,
                [ref] $remainingValues) `
        -and ($remainingValues |
            Select-Object -First 1) `
            -eq '0'

    $retryAfterValues = $null
    $isWaitRequested = $response.
        Headers.
        TryGetValues(
            $retryAfterHeader,
            [ref] $retryAfterValues)

    # Invoke-RestMethod puts the response body in ErrorDetails.
    $body = $ErrorRecord.ErrorDetails `
        ? $ErrorRecord.ErrorDetails.Message `
        : ''

    $parsedBody = $null

    if ($body) {
        try {
            $parsedBody = $body |
                ConvertFrom-Json `
                -ErrorAction Stop
        }
        catch {
            # A body that is not JSON carries no message to quote.
            $parsedBody = $null
        }
    }
    $messageField = $parsedBody `
        ? $parsedBody.PSObject.Properties['message'] `
        : $null

    [PSCustomObject] @{

        StatusCode = [int] $response.StatusCode

        Message = $messageField `
            ? [string] $messageField.Value `
            : ''

        IsRateLimited = $isBudgetSpent `
            -or $isWaitRequested
    }
}

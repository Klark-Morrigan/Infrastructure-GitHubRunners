BeforeAll {
    . "$PSScriptRoot\..\..\..\..\registration\common\github\ConvertFrom-GitHubApiError.ps1"

    # The error record Invoke-RestMethod raises when GitHub answers with a
    # refusal: an HttpResponseException carrying the response, and the body in
    # ErrorDetails.
    function New-HttpErrorRecord {
        param(
            [int] $StatusCode,
            [hashtable] $Header = @{},
            [string] $Body = ''
        )

        # ToObject, not a cast: PowerShell refuses to cast a status the enum
        # has no name for, such as 418.
        $status = [System.Enum]::ToObject(
            [System.Net.HttpStatusCode],
            $StatusCode)

        $response = [System.Net.Http.HttpResponseMessage]::new($status)

        foreach ($name in $Header.Keys) {

            $null = $response.Headers.TryAddWithoutValidation(
                $name,
                [string] $Header[$name])
        }

        $exception = [Microsoft.PowerShell.Commands.HttpResponseException]::new(
            "HTTP $StatusCode",
            $response)

        $record = [System.Management.Automation.ErrorRecord]::new(
            $exception,
            'HttpError',
            'InvalidOperation',
            $null)

        if ($Body) {
            $record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body)
        }
        $record
    }

    function New-ErrorRecord ([System.Exception] $Exception) {
        [System.Management.Automation.ErrorRecord]::new(
            $Exception,
            'Error',
            'InvalidOperation',
            $null)
    }
}

Describe 'ConvertFrom-GitHubApiError' {

    Context 'a refusal GitHub answered' {

        It 'reads the status' {

            # Arrange
            $record = New-HttpErrorRecord -StatusCode 401

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.StatusCode | Should -Be 401
        }

        It "reads GitHub's message from the body" {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 401 `
                -Body '{"message":"Bad credentials"}'

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.Message | Should -Be 'Bad credentials'
        }

        It 'reads no message from an empty body' {

            # Arrange
            $record = New-HttpErrorRecord -StatusCode 418

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.Message | Should -Be ''
        }

        It 'reads no message from a body that is not JSON' {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 502 `
                -Body '<html>Bad gateway</html>'

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.Message | Should -Be ''
        }

        It 'reads no message from a JSON body without one' {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 418 `
                -Body '{"documentation_url":"https://docs"}'

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.Message | Should -Be ''
        }
    }

    Context 'the request budget' {

        It 'reads a remaining count of 0 as rate-limited' {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 403 `
                -Header @{ 'X-RateLimit-Remaining' = '0' }

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.IsRateLimited | Should -BeTrue
        }

        It 'reads a remaining count above 0 as not rate-limited' {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 403 `
                -Header @{ 'X-RateLimit-Remaining' = '12' }

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.IsRateLimited | Should -BeFalse
        }

        It 'reads a Retry-After header as rate-limited' {

            # Arrange
            $record = New-HttpErrorRecord `
                -StatusCode 403 `
                -Header @{ 'Retry-After' = '60' }

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.IsRateLimited | Should -BeTrue
        }
    }

    Context 'a call that got no answer' {

        It 'reads status -1 when no response came' {

            # Arrange
            $record = New-ErrorRecord (
                [System.Net.Http.HttpRequestException]::new('No such host is known.'))

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result.StatusCode | Should -Be -1
            $result.IsRateLimited | Should -BeFalse
        }
    }

    Context 'an error that is not a GitHub call' {

        It 'returns nothing, so the caller rethrows it' {

            # Arrange
            $record = New-ErrorRecord (
                [System.InvalidOperationException]::new('bug'))

            # Act
            $result = ConvertFrom-GitHubApiError -ErrorRecord $record

            # Assert
            $result | Should -BeNullOrEmpty
        }
    }
}

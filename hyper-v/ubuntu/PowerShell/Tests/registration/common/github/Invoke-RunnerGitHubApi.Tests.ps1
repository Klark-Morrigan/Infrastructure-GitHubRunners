BeforeAll {
    function Invoke-GitHubApi { param(
        $Token,
        $Endpoint,
        $Uri,
        $Method) }

    function ConvertFrom-GitHubApiError { param($ErrorRecord) }

    function Get-GitHubApiFailureReason { param(
        $StatusCode,
        $Message,
        [switch] $IsRateLimited) }

    . "$PSScriptRoot\..\..\..\..\registration\common\github\Invoke-RunnerGitHubApi.ps1"

    function New-Failure {
        param(
            [int] $StatusCode,
            [string] $Message = '',
            [bool] $IsRateLimited = $false
        )

        [PSCustomObject] @{
            StatusCode = $StatusCode
            Message = $Message
            IsRateLimited = $IsRateLimited
        }
    }
}

Describe 'Invoke-RunnerGitHubApi' {

    Context 'an accepted call' {

        It "returns GitHub's response" {

            # Arrange
            Mock Invoke-GitHubApi { [PSCustomObject] @{
                token = 'reg_token' } }

            # Act
            $result = Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners'

            # Assert
            $result.token | Should -Be 'reg_token'
        }

        It 'passes the token, endpoint and method through' {

            # Arrange
            Mock Invoke-GitHubApi {}

            # Act
            Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners/7' `
                -Method 'Delete'

            # Assert
            Should -Invoke Invoke-GitHubApi `
                -Times 1 `
                -ParameterFilter {
                    $Token -eq 'ghp_test' `
                        -and $Endpoint -eq 'repos/o/r/actions/runners/7' `
                        -and $Method -eq 'Delete'
                }
        }
    }

    Context 'a refused call' {

        It 'fails naming the call, with the reason and fix' {

            # Arrange
            Mock Invoke-GitHubApi { throw 'HTTP 401' }
            Mock ConvertFrom-GitHubApiError { New-Failure -StatusCode 401 }
            Mock Get-GitHubApiFailureReason { 'token-rejected (paste a valid one)' }

            # Act
            $thrown = { Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners' } |
                Should -Throw -PassThru

            # Assert
            $thrown.
                Exception.
                Message |
                Should -Be 'GitHub API GET repos/o/r/actions/runners failed: token-rejected (paste a valid one)'
        }

        It "explains it from the status, GitHub's message and the budget" {

            # Arrange
            Mock Invoke-GitHubApi { throw 'HTTP 403' }

            Mock ConvertFrom-GitHubApiError { New-Failure `
                -StatusCode 403 `
                -Message 'API rate limit exceeded' `
                -IsRateLimited $true }

            Mock Get-GitHubApiFailureReason { 'rate-limited (wait)' }

            # Act
            { Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners' } |
                Should -Throw

            # Assert
            Should -Invoke Get-GitHubApiFailureReason `
                -Times 1 `
                -ParameterFilter {
                    $StatusCode -eq 403 `
                        -and $Message -eq 'API rate limit exceeded' `
                        -and $IsRateLimited
                }
        }

        It 'keeps the original error as the inner exception' {

            # Arrange
            Mock Invoke-GitHubApi { throw 'HTTP 401' }
            Mock ConvertFrom-GitHubApiError { New-Failure -StatusCode 401 }
            Mock Get-GitHubApiFailureReason { 'token-rejected (paste a valid one)' }

            # Act
            $thrown = { Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners' } |
                Should -Throw -PassThru

            # Assert
            $thrown.
                Exception.
                InnerException.
                Message |
                Should -Be 'HTTP 401'
        }

        It 'returns nothing for a tolerated status' {

            # Arrange
            Mock Invoke-GitHubApi { throw 'HTTP 404' }
            Mock ConvertFrom-GitHubApiError { New-Failure -StatusCode 404 }
            Mock Get-GitHubApiFailureReason {}

            # Act
            $result = Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners/7' `
                -Method 'Delete' `
                -ToleratedStatusCode 404

            # Assert
            $result | Should -BeNullOrEmpty

            Should -Invoke Get-GitHubApiFailureReason `
                -Times 0
        }
    }

    Context 'an error that is not a GitHub call' {

        It 'rethrows it unexplained' {

            # Arrange
            Mock Invoke-GitHubApi { throw 'bug in the caller' }
            Mock ConvertFrom-GitHubApiError { $null }

            # Act
            $thrown = { Invoke-RunnerGitHubApi `
                -Token 'ghp_test' `
                -Endpoint 'repos/o/r/actions/runners' } |
                Should -Throw -PassThru

            # Assert
            $thrown.Exception.Message | Should -Be 'bug in the caller'
        }
    }
}

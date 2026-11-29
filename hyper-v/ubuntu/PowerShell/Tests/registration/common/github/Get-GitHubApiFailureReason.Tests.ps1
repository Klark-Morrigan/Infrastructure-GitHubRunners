# Runs against the real github-api-failure-reasons.json: the rules file is
# the single source both implementations read, so its wording is what these
# expectations pin.
BeforeAll {
    . "$PSScriptRoot\..\..\..\..\registration\common\github\Get-GitHubApiFailureReason.ps1"
}

Describe 'Get-GitHubApiFailureReason' {

    Context 'one reason per kind of refusal' {

        It 'explains a call that got no answer' {

            # Act
            $result = Get-GitHubApiFailureReason -StatusCode -1

            # Assert
            $result | Should -Be ('github-unreachable (no answer came from the GitHub API; ' +
                "check this machine's internet access)")
        }

        It 'explains a rejected token' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 401 `
                -Message 'Bad credentials'

            # Assert
            $result | Should -Be 'token-rejected (the token is expired, revoked or mistyped; paste a valid one)'
        }

        It 'explains a 403 with a spent budget as rate-limited' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 403 `
                -IsRateLimited

            # Assert
            $result | Should -Be "rate-limited (the token's request budget is spent; wait for it to reset)"
        }

        It 'explains a 429 with a spent budget as rate-limited' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 429 `
                -IsRateLimited

            # Assert
            $result | Should -Be "rate-limited (the token's request budget is spent; wait for it to reset)"
        }

        It "explains a 403 with budget left as access-denied, quoting GitHub's message" {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 403 `
                -Message 'Resource not accessible'

            # Assert
            $result | Should -Be ('access-denied (GitHub says "Resource not accessible"; the token needs ' +
                'the repo scope (classic) or Administration permission (fine-grained), and admin ' +
                'access to the repository)')
        }

        It 'explains a 404 as a repository the token cannot see' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 404 `
                -Message 'Not Found'

            # Assert
            $result | Should -Be 'repository-not-found (the token cannot see it, or githubUrl is wrong)'
        }

        It 'explains a server error with its status' {

            # Act
            $result = Get-GitHubApiFailureReason -StatusCode 503

            # Assert
            $result | Should -Be 'github-error (GitHub answered HTTP 503; try again later)'
        }

        It 'names any other status in the reason, quoting GitHub' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 418 `
                -Message 'teapot'

            # Assert
            $result | Should -Be ('query-failed-http-418 (GitHub says "teapot"; ' +
                "look the status up in GitHub's REST API docs)")
        }
    }

    Context "GitHub's message" {

        It 'omits the quote when GitHub sent no message' {

            # Act
            $result = Get-GitHubApiFailureReason -StatusCode 418

            # Assert
            $result | Should -Be "query-failed-http-418 (look the status up in GitHub's REST API docs)"
        }

        It 'leaves the message out of a reason whose rule does not quote it' {

            # Act
            $result = Get-GitHubApiFailureReason `
                -StatusCode 404 `
                -Message 'Not Found'

            # Assert
            $result | Should -Not -BeLike '*Not Found*'
        }
    }
}

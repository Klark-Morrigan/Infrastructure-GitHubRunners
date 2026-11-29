BeforeAll {
    function Invoke-RunnerGitHubApi { param(
        $Token,
        $Endpoint,
        $Method,
        $ToleratedStatusCode) }

    . "$PSScriptRoot\..\..\..\..\registration\down\github\Remove-GitHubRunner.ps1"
}

Describe 'Remove-GitHubRunner' {

    Context 'DELETE request' {

        It 'calls the DELETE endpoint with the runner ID in the URI' {

            # Arrange
            Mock Invoke-RunnerGitHubApi {}

            # Act
            Remove-GitHubRunner `
                -Token 'ghp_test' `
                -GithubUrl 'https://github.com/user/repo-a' `
                -RunnerId 42

            # Assert
            Should -Invoke Invoke-RunnerGitHubApi `
                -Times 1 `
                -ParameterFilter {
                    $Endpoint -eq 'repos/user/repo-a/actions/runners/42' `
                        -and $Method -eq 'Delete'
                }
        }

        It 'tolerates 404, as a runner already gone is the end state it wants' {

            # Arrange
            Mock Invoke-RunnerGitHubApi {}

            # Act
            Remove-GitHubRunner `
                -Token 'ghp_test' `
                -GithubUrl 'https://github.com/user/repo-a' `
                -RunnerId 42

            # Assert
            Should -Invoke Invoke-RunnerGitHubApi `
                -Times 1 `
                -ParameterFilter {
                    "$ToleratedStatusCode" -eq '404'
                }
        }
    }
}

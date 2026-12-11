function Read-GitHubMetadata([string]$Path) {
    if (!$env:GH_TOKEN) { throw 'A read-only GitHub token is required.' }
    $headers = @{
        Authorization = "Bearer $env:GH_TOKEN"
        Accept = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
    try {
        Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/actions/$Path" -Headers $headers -MaximumRedirection 0 -ConnectionTimeoutSeconds 10 -OperationTimeoutSeconds 20
    } catch {
        throw 'GitHub could not verify the selected release metadata.'
    }
}

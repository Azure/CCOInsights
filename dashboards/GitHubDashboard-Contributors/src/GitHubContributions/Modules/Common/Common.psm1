# Collects GitHub data for one repository, or for every repository of an owner, into Azure Storage tables.
# App settings: owner, repository (a name, or * for all the repositories the token can read), storageAccount, pat.

$ErrorActionPreference = 'Stop'
$script:tableToken = $null

#region GitHub

# GET or POST with retries. Returns the parsed answer, or $null for the status codes in -Ignore.
Function Invoke-GitHub {
    param (
        [Parameter(Mandatory = $true)][string]$Uri,
        [string]$Body,
        [int[]]$Ignore = @(),
        [int]$Attempts = 6,
        [switch]$Raw
    )
    $request = @{
        Uri                = $Uri
        Method             = $(if ($Body) { 'Post' } else { 'Get' })
        Headers            = @{ Authorization = "Bearer $($env:pat)"; Accept = 'application/vnd.github+json'; 'User-Agent' = 'CCOInsights' }
        ContentType        = 'application/json'
        SkipHttpErrorCheck = $true
        TimeoutSec         = 100
    }
    if ($Body) { $request.Body = $Body }
    for ($i = 1; $i -le $Attempts; $i++) {
        $reason = $null; $wait = 5 * $i
        try { $r = Invoke-WebRequest @request } catch { $r = $null; $reason = $_.Exception.Message }
        if ($r) {
            $status = [int]$r.StatusCode
            $isJson = "$($r.Headers['Content-Type'])" -like '*json*'
            if ($status -eq 200 -and $isJson) { if ($Raw) { return $r } else { return $r.Content | ConvertFrom-Json } }
            if ($status -in $Ignore -and "$($r.Content)" -notmatch 'rate limit') { return $null }
            $reason = "HTTP $status"
            if ($status -in 403, 429 -and ("$($r.Content)" -match 'rate limit' -or $r.Headers['Retry-After'])) {
                $reset = "$($r.Headers['X-RateLimit-Reset'])"
                if ($r.Headers['Retry-After']) { $wait = [int]"$($r.Headers['Retry-After'])" }
                elseif ("$($r.Headers['X-RateLimit-Remaining'])" -eq '0' -and $reset) { $wait = [Math]::Max(5, [long]$reset - [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 5) }
                else { $wait = 60 }
            }
            elseif ($status -ge 400 -and $status -lt 500) { throw "GitHub answered $status for $Uri" }
        }
        Write-Host "GitHub: $reason, attempt $i, waiting ${wait}s"
        if ($i -lt $Attempts) { Start-Sleep -Seconds $wait }
    }
    throw "GitHub did not answer $Uri after $Attempts attempts: $reason"
}

Function Invoke-GitHubGraph {
    param ([string]$Query, [hashtable]$Variables, [int]$Attempts = 6)
    $answer = Invoke-GitHub -Uri 'https://api.github.com/graphql' -Attempts $Attempts -Body (@{ query = $Query; variables = $Variables } | ConvertTo-Json -Depth 5)
    if ($answer.errors) { throw "GitHub GraphQL: $($answer.errors[0].message)" }
    return $answer.data
}

# Every item of a REST list. Nothing, for the status codes in -Ignore.
Function Get-GitHubRest {
    param ([string]$Path, [int[]]$Ignore = @())
    $page = 1
    do {
        $items = @(Invoke-GitHub -Uri "https://api.github.com/$Path$(if ($Path.Contains('?')) { '&' } else { '?' })per_page=100&page=$page" -Ignore $Ignore | ForEach-Object { $_ })
        $items
        $page++
    } while ($items.Count -eq 100)
}

# Number of pull requests, from the number of the last page of a list with one item per page.
Function Get-PullRequestCount {
    param ([string]$Path)
    $r = Invoke-GitHub -Uri "https://api.github.com/$Path/pulls?state=all&per_page=1" -Raw
    if ("$($r.Headers['Link'])" -match '[?&]page=(\d+)>; rel="last"') { return [int]$Matches[1] }
    return @($r.Content | ConvertFrom-Json | ForEach-Object { $_ }).Count
}

# Number of issues. The REST list mixes them with the pull requests and has no last page: the search counts them.
Function Get-IssueCount {
    param ([string]$FullName)
    return [int](Invoke-GitHub -Uri "https://api.github.com/search/issues?q=repo:$FullName+type:issue&per_page=1").total_count
}

# Reads the pull requests or issues of a repository page by page: all of them, or only those updated after -Since.
# GraphQL now and then answers "0 items" or "no more pages" when there are more, without an error. -Expected is the
# number counted through REST: a page that contradicts it is asked again, and the list fails if it stays incomplete.
Function Get-GitHubList {
    param ([string]$Repository, [string]$List, [string]$Fields, [int]$Expected, $Since)
    if ($Expected -eq 0) { return }
    # Creation order does not move while the pages are read; update order finds the changes first.
    $order = if ($Since) { '{field:UPDATED_AT,direction:DESC}' } else { '{field:CREATED_AT,direction:ASC}' }
    $query = "query(`$owner:String!,`$name:String!,`$size:Int!,`$cursor:String){repository(owner:`$owner,name:`$name){list:$List(first:`$size,after:`$cursor,orderBy:$order){totalCount pageInfo{hasNextPage endCursor} nodes{$Fields}}}}"
    $size = 50; $cursor = $null; $seen = 0; $doubts = 0
    while ($true) {
        try {
            $page = (Invoke-GitHubGraph -Query $query -Attempts 3 -Variables @{ owner = $env:owner; name = $Repository; size = $size; cursor = $cursor }).repository.list
        }
        catch {
            # GitHub gives up on pages that are too heavy: ask for smaller ones.
            if ($size -le 10) { throw }
            $size = [int][Math]::Max(10, [Math]::Floor($size / 2)); continue
        }
        $nodes = @($page.nodes | Where-Object { $_ })
        $last = -not $page.pageInfo.hasNextPage
        if ($page.totalCount -lt $Expected -or ($last -and $seen + $nodes.Count -lt $Expected) -or (-not $last -and -not $nodes)) {
            $doubts++
            if ($doubts -gt 8) { throw "$List incomplete: $($seen + $nodes.Count) of $Expected" }
            Start-Sleep -Seconds (2 * $doubts); continue
        }
        $doubts = 0
        foreach ($node in $nodes) {
            if ($Since -and $node.updatedAt -lt $Since) { return }
            $node
        }
        $seen += $nodes.Count
        if ($last) { return }
        $cursor = $page.pageInfo.endCursor
    }
}

Function Get-GitHubRepositories {
    if ($env:repository -and $env:repository -ne '*') { return $env:repository }
    $kind = if ((Invoke-GitHub -Uri "https://api.github.com/users/$($env:owner)").type -eq 'Organization') { 'orgs' } else { 'users' }
    return (Get-GitHubRest -Path "$kind/$($env:owner)/repos").name | Sort-Object -Unique
}

#endregion

#region Storage tables

# Request headers and query string for the table service: the managed identity in Azure, a SAS (TABLE_SAS) for local runs.
Function Get-TableAccess {
    $headers = @{ 'x-ms-version' = '2019-02-02'; DataServiceVersion = '3.0;'; Accept = 'application/json;odata=nometadata' }
    if ($env:TABLE_SAS) { return @{ Headers = $headers; Query = $env:TABLE_SAS.TrimStart('?') } }
    if (-not $script:tableToken -or [DateTimeOffset]::FromUnixTimeSeconds([long]$script:tableToken.expires_on) -lt [DateTimeOffset]::UtcNow.AddMinutes(5)) {
        $script:tableToken = Invoke-RestMethod -Uri "$($env:IDENTITY_ENDPOINT)?resource=https://storage.azure.com/&api-version=2019-08-01" -Headers @{ 'X-IDENTITY-HEADER' = $env:IDENTITY_HEADER } -MaximumRetryCount 3 -RetryIntervalSec 5
    }
    $headers.Authorization = "Bearer $($script:tableToken.access_token)"
    return @{ Headers = $headers; Query = '' }
}

Function Invoke-Table {
    param ([string]$Path, [string]$Method = 'Get', $Body, [string]$ContentType = 'application/json', [int[]]$Ignore = @())
    for ($i = 1; $i -le 5; $i++) {
        $access = Get-TableAccess
        $uri = "https://$($env:storageAccount).table.core.windows.net/$Path"
        if ($access.Query) { $uri += $(if ($Path.Contains('?')) { '&' } else { '?' }) + $access.Query }
        $request = @{ Uri = $uri; Method = $Method; Headers = $access.Headers; SkipHttpErrorCheck = $true; SkipHeaderValidation = $true; TimeoutSec = 100 }
        if ($Body) { $request.Body = $Body; $request.ContentType = $ContentType }
        try { $r = Invoke-WebRequest @request } catch { $r = $null; $reason = $_.Exception.GetType().Name }
        if ($r) {
            if ($r.StatusCode -lt 300 -or $r.StatusCode -in $Ignore) { return $r }
            $reason = "HTTP $($r.StatusCode)"
            if ($r.StatusCode -lt 500 -and $r.StatusCode -notin 408, 429) { break }
        }
        Start-Sleep -Seconds (3 * $i)
    }
    # The address can hold a SAS: never print it.
    throw "Storage table call '$Method $($Path.Split('?')[0])' failed: $reason"
}

Function Initialize-Tables {
    foreach ($Name in 'Repository', 'Forks', 'Clones', 'Views', 'OpenPullRequests', 'ClosedPullRequests', 'Stargazers', 'Contributors', 'Issues', 'Releases', 'SyncState') {
        Invoke-Table -Path 'Tables' -Method Post -Body (@{ TableName = $Name } | ConvertTo-Json) -Ignore 409 | Out-Null
    }
}

# Inserts or replaces rows, 100 at a time. The partition is the repository.
Function Save-Rows {
    param ([string]$Table, [string]$Partition, [string]$KeyName, [object[]]$Rows)
    $unique = [ordered]@{}
    foreach ($row in $Rows) { if ($row) { $unique["$($row[$KeyName])"] = $row } }
    $keys = @($unique.Keys)
    for ($start = 0; $start -lt $keys.Count; $start += 100) {
        $batch = "batch_$([guid]::NewGuid())"; $changes = "changeset_$([guid]::NewGuid())"
        $body = [Text.StringBuilder]::new()
        [void]$body.Append("--$batch`r`nContent-Type: multipart/mixed; boundary=$changes`r`n`r`n")
        foreach ($key in $keys[$start..([Math]::Min($start + 99, $keys.Count - 1))]) {
            $entity = @{ PartitionKey = $Partition; RowKey = $key }
            foreach ($property in $unique[$key].GetEnumerator()) {
                if ($null -eq $property.Value) { continue }
                if ($property.Value -is [datetime]) { $entity["$($property.Key)@odata.type"] = 'Edm.DateTime'; $entity[$property.Key] = $property.Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ') }
                elseif ($property.Value -is [long]) { $entity["$($property.Key)@odata.type"] = 'Edm.Int64'; $entity[$property.Key] = "$($property.Value)" }
                else { $entity[$property.Key] = $property.Value }
            }
            $address = "https://$($env:storageAccount).table.core.windows.net/$Table(PartitionKey='$([uri]::EscapeDataString($Partition))',RowKey='$([uri]::EscapeDataString($key))')"
            [void]$body.Append("--$changes`r`nContent-Type: application/http`r`nContent-Transfer-Encoding: binary`r`n`r`nPUT $address HTTP/1.1`r`nContent-Type: application/json`r`nAccept: application/json;odata=nometadata`r`nDataServiceVersion: 3.0;`r`n`r`n")
            [void]$body.Append(($entity | ConvertTo-Json -Compress -EscapeHandling EscapeNonAscii)).Append("`r`n")
        }
        [void]$body.Append("--$changes--`r`n--$batch--`r`n")
        $answer = Invoke-Table -Path '$batch' -Method Post -Body $body.ToString() -ContentType "multipart/mixed; boundary=$batch"
        $text = if ($answer.Content -is [byte[]]) { [Text.Encoding]::UTF8.GetString($answer.Content) } else { "$($answer.Content)" }
        if ($text -match 'HTTP/1\.1 [45]\d\d[^\r\n]*') { throw "Storage table '$Table', $Partition`: $($Matches[0]) $([regex]::Match($text, '"code":"[^"]*"').Value)" }
    }
    return $keys.Count
}

Function Get-LastSync {
    param ([string]$Partition)
    $r = Invoke-Table -Path "SyncState(PartitionKey='$([uri]::EscapeDataString($Partition))',RowKey='sync')" -Ignore 404
    if ($r.StatusCode -eq 404) { return $null }
    return ([datetime]($r.Content | ConvertFrom-Json).lastSync).ToUniversalTime()
}

#endregion

Function Sync-Repository {
    param ([string]$Name, [switch]$Full)

    $started = [datetime]::UtcNow
    # Two hours of overlap, so nothing that changed during the previous run is missed.
    $since = if ($Full) { $null } else { Get-LastSync -Partition $Name }
    if ($since) { $since = $since.AddHours(-2) }
    $path = "repos/$($env:owner)/$Name"
    $repo = Invoke-GitHub -Uri "https://api.github.com/$path"
    $pullCount = Get-PullRequestCount -Path $path
    $issueCount = if ($repo.has_issues) { Get-IssueCount -FullName $repo.full_name } else { 0 }
    $count = [ordered]@{}

    $pulls = [Collections.Generic.List[hashtable]]::new(); $people = @{}
    Get-GitHubList -Repository $Name -List 'pullRequests' -Expected $pullCount -Since $since -Fields 'fullDatabaseId number state title createdAt updatedAt closedAt mergedAt additions deletions changedFiles author{login avatarUrl ... on User{databaseId} ... on Bot{databaseId}}' | ForEach-Object {
            $login = if ($_.author) { $_.author.login } else { 'ghost' }
            $people[$login] = @{ login = $login; avatar = "$($_.author.avatarUrl)"; id = [long]$_.author.databaseId; repository = $Name }
            $pulls.Add(@{
                id = [long]$_.fullDatabaseId; number = [int]$_.number; user = $login; state = $(if ($_.state -eq 'OPEN') { 'open' } else { 'closed' }); title = $_.title
                createdDate = $_.createdAt; closedDate = $_.closedAt; mergedDate = $_.mergedAt
                additions = [int]$_.additions; deletions = [int]$_.deletions; changedFiles = [int]$_.changedFiles; repository = $Name
            })
    }
    # OpenPullRequests holds every pull request, open or closed: the dashboard computes its closed rate from it.
    $count.pullRequests = Save-Rows -Table 'OpenPullRequests' -Partition $Name -KeyName 'number' -Rows $pulls
    $count.closed = Save-Rows -Table 'ClosedPullRequests' -Partition $Name -KeyName 'number' -Rows @($pulls | Where-Object { $_.state -eq 'closed' })
    $count.contributors = Save-Rows -Table 'Contributors' -Partition $Name -KeyName 'login' -Rows @($people.Values)

    $count.issues = Save-Rows -Table 'Issues' -Partition $Name -KeyName 'number' -Rows @(
        Get-GitHubList -Repository $Name -List 'issues' -Expected $issueCount -Since $since -Fields 'fullDatabaseId number title state createdAt updatedAt closedAt author{login} assignees(first:1){nodes{login}} milestone{title}' | ForEach-Object {
            @{
                id = [long]$_.fullDatabaseId; number = [int]$_.number; title = $_.title; state = $_.state.ToLower(); user = $(if ($_.author) { $_.author.login } else { 'ghost' })
                assignee = "$($_.assignees.nodes[0].login)"; milestone = "$($_.milestone.title)"; created_at = $_.createdAt; updated_at = $_.updatedAt; closed_at = $_.closedAt; repository = $Name
            }
        })
    $count.releases = Save-Rows -Table 'Releases' -Partition $Name -KeyName 'id' -Rows @(
        Get-GitHubRest -Path "$path/releases" | ForEach-Object { @{ id = [long]$_.id; name = $_.tag_name; date = $_.published_at; repository = $Name } })
    if ($repo.stargazers_count) {
        $count.stargazers = Save-Rows -Table 'Stargazers' -Partition $Name -KeyName 'id' -Rows @(
            Get-GitHubRest -Path "$path/stargazers" -Ignore 403, 404 | ForEach-Object { @{ id = [long]$_.id; login = $_.login; avatar_url = $_.avatar_url; url = $_.url; type = $_.type; repository = $Name } })
    }
    if ($repo.forks_count) {
        $forks = @(Get-GitHubRest -Path "$path/forks")
        # Forks of the forks.
        $forks += @($forks | Where-Object { $_.forks_count } | ForEach-Object { Get-GitHubRest -Path "repos/$($_.full_name)/forks" })
        $count.forks = Save-Rows -Table 'Forks' -Partition $Name -KeyName 'id' -Rows @(
            $forks | ForEach-Object { @{ id = [long]$_.id; fullName = $_.full_name; owner = $_.owner.login; createdAt = $_.created_at; repository = $Name } })
    }
    # Clones and views: GitHub keeps 14 days and only shows them to people who can push to the repository.
    if ($repo.permissions.push) {
        foreach ($kind in 'clones', 'views') {
            $traffic = Invoke-GitHub -Uri "https://api.github.com/repos/$($env:owner)/$Name/traffic/$kind" -Ignore 403, 404
            if (-not $traffic) { $count.noTraffic = $true; continue }
            $count[$kind] = Save-Rows -Table $(if ($kind -eq 'clones') { 'Clones' } else { 'Views' }) -Partition $Name -KeyName 'id' -Rows @(
                $traffic.$kind | ForEach-Object { @{ id = [int]$_.timestamp.ToUniversalTime().ToString('yyyyMMdd'); date = $_.timestamp; uniques = [int]$_.uniques; count = [int]$_.count; repository = $Name } })
        }
    }
    else { $count.noTraffic = $true }

    Save-Rows -Table 'Repository' -Partition $Name -KeyName 'id' -Rows @(@{
        owner = $repo.owner.login; id = [long]$repo.id; name = $repo.name; fullName = $repo.full_name; forks = [int]$repo.forks_count; watchers = [int]$repo.subscribers_count
        stargazers = [int]$repo.stargazers_count; size = [int]$repo.size; openIssues = [int]$repo.open_issues_count; archived = [bool]$repo.archived; createdAt = $repo.created_at; repository = $Name
    }) | Out-Null
    Save-Rows -Table 'SyncState' -Partition $Name -KeyName 'key' -Rows @(@{ key = 'sync'; lastSync = $started }) | Out-Null
    return $count
}

Function Sync-GitHub {
    param ([switch]$Full)
    $started = Get-Date
    Initialize-Tables
    $repositories = @(Get-GitHubRepositories | Where-Object { $_ })
    if (-not $repositories) { throw "No repository found for owner '$($env:owner)', repository '$($env:repository)': check the settings and the token." }
    $total = [ordered]@{ pullRequests = 0; issues = 0; releases = 0; noTraffic = 0 }; $failed = @()
    foreach ($repo in $repositories) {
        try {
            $count = Sync-Repository -Name $repo -Full:$Full
            foreach ($key in @($total.Keys)) { $total[$key] += [int]$count[$key] }
        }
        catch {
            $failed += $repo
            Write-Warning "$($repo): $($_.Exception.Message)"
        }
    }
    Write-Host "GitHub sync done: $($repositories.Count) repositories, $($total.pullRequests) pull requests, $($total.issues) issues, $($total.releases) releases, $($total.noTraffic) repositories without traffic data, $($failed.Count) failed, $([int]((Get-Date) - $started).TotalSeconds)s"
    if ($failed) { throw "GitHub sync failed for: $($failed -join ', '). The next run tries them again." }
}

Export-ModuleMember -Function Sync-GitHub

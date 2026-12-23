# Only this job can write releases. Treat the previous job's files as data.
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/Common.psm1" -Force
$tag = $env:TAG
if ($tag -notmatch '^[a-z0-9][a-z0-9._+-]*$') { throw 'Invalid tag' }
$dir = Join-Path $env:RUNNER_TEMP 'release-data'
$notes = Join-Path $dir 'release_body.md'
$manifest = Join-Path $dir 'manifest.json'
$sums = Join-Path $dir 'SHA256SUMS.txt'
$data = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
$body = Get-Content -LiteralPath $notes -Raw
if ($data.tag -cne $tag -or $data.releaseState -ne $env:RELEASE_STATE -or
    $data.releaseState -notin 'release','draft','prerelease') { throw 'Release identity mismatch' }
if ($data.isoSha256 -notmatch '^[a-f0-9]{64}$' -or
    (Get-Content -LiteralPath $sums -Raw).TrimEnd() -cne "$($data.isoSha256)  $($data.isoName)") {
    throw 'Invalid ISO checksum file'
}
$volumes = @()
foreach ($v in $data.releaseVolumes) {
    if ($v.name -cnotmatch '^uup-[0-9]+-[0-9]+\.7z\.[0-9]{3}$') { throw 'Invalid volume name' }
    $path = Join-Path $dir $v.name
    if ((Get-FileSha256 $path) -ne $v.sha256) { throw "Corrupt volume $path" }
    $volumes += $path
}
$mirror = [string]$data.buzzheavier.url
if ($mirror -and ($mirror -notmatch '^https://buzzheavier\.com/[a-z0-9_-]+$' -or !$body.Contains($mirror))) {
    throw 'Invalid mirror link'
}
if (!$mirror -and !$volumes.Count) { throw 'No ISO download available' }

$current = Get-UupRelease $tag
if ((Test-UupReleaseReady $current) -and $env:FORCE_FLAG -ne 'True') {
    Write-Summary "Already published $tag"
    exit 0
}
$draft = ($data.releaseState -eq 'draft').ToString().ToLowerInvariant()
$pre = ($data.releaseState -eq 'prerelease').ToString().ToLowerInvariant()
if ($current) {
    # Upload distinct files first. A failed upload or edit leaves all existing links intact.
    $prefix = "$env:GITHUB_RUN_ID-$env:GITHUB_RUN_ATTEMPT-"
    $assets = @()
    foreach ($name in 'manifest.json','SHA256SUMS.txt') {
        $body = $body.Replace($name, "$prefix$name")
        $dest = Join-Path $dir "$prefix$name"
        Copy-Item -LiteralPath (Join-Path $dir $name) -Destination $dest
        $assets += $dest
    }
    Set-Content -LiteralPath $notes -Value $body
    $assets += $volumes
    & gh release upload $tag @assets
    if ($LASTEXITCODE) { throw 'Replacement upload failed. Existing release retained.' }
    & gh release edit $tag --notes-file $notes "--prerelease=$pre" "--draft=$draft"
} else {
    $assets = @($manifest,$sums) + $volumes
    & gh release create $tag --target $env:GITHUB_SHA --title $tag --notes-file $notes "--draft=$draft" "--prerelease=$pre" @assets
}
if ($LASTEXITCODE) { throw "Could not publish $tag" }
$published = Get-UupRelease $tag
if (!(Test-UupReleaseReady $published)) { throw 'Published release has no usable download' }
Write-Summary "## Published $tag`n`n$($published.url)`n`nSHA-256 $($data.isoSha256)"

BeforeAll {
    Import-Module "$PSScriptRoot/../scripts/Common.psm1" -Force
}

Describe 'Build and release safety' {
    It 'parses single-line overrides and retains line support' {
        $map = ConvertFrom-OptionsText "netfx3=true; cleanup=1`nvdeletedsource=yes"
        $map.Count | Should -Be 3
        $map.cleanup | Should -Be 1
        { ConvertFrom-OptionsText 'cleanup=true;unknown=1' } | Should -Throw
    }
    It 'checks the final image set after JSON round trip' {
        $state = '{"options":{"vdeletedsource":"true"},"editions":["a","b"],"virtualEditions":["c"]}' | ConvertFrom-Json
        Get-ExpectedImageCount $state | Should -Be 1
        $state.options.vdeletedsource = 'false'
        Get-ExpectedImageCount $state | Should -Be 3
        $state.options.vdeletedsource = 'true'
        $state.virtualEditions = @()
        Get-ExpectedImageCount $state | Should -Be 2
    }
    It 'writes the converter setting after loading JSON including an empty INI value' {
        $map = ConvertFrom-OptionsText 'vDeleteSource=true;cleanup=1'
        $options = $map | ConvertTo-Json | ConvertFrom-Json
        $ini = Set-UupIniOptions "[convert-UUP]`nCleanup=0`n[create_virtual_editions]`nvDeleteSource=`nvPreserve=0" $options
        $ini | Should -Match 'Cleanup= 1'
        $ini | Should -Match 'vDeleteSource= 1\nvPreserve=0'
    }
    It 'rejects a corrupt upload even with a valid mirror ID' {
        { Get-VerifiedMirrorUrl ([pscustomobject]@{id='abc';sha256='wrong'}) 'expected' } | Should -Throw '*mismatch*'
        Get-VerifiedMirrorUrl ([pscustomobject]@{id='abc';sha256='expected'}) 'expected' | Should -Be 'https://buzzheavier.com/abc'
    }
    It 'checks platform-specific loaders' {
        Get-EfiLoader x86 | Should -Be bootia32.efi
        Get-EfiLoader amd64 | Should -Be bootx64.efi
        Get-EfiLoader arm64 | Should -Be bootaa64.efi
    }
    It 'identifies virtual subsets independent of case and order' {
        $params = @{ Build='1.0'; Arch='amd64'; Language='zh-cn'; Editions='all'; FinalOptions=(Get-UupDefaultOptions) }
        Get-UupTag @params -VirtualEditions Education | Should -Not -Be (Get-UupTag @params -VirtualEditions Enterprise)
        Get-UupTag @params -VirtualEditions Education,Enterprise | Should -Be (Get-UupTag @params -VirtualEditions enterprise,education)
    }
    It 'retries an old metadata-only release' {
        Test-UupReleaseReady @{ body='- :warning: Mirror upload failed for this run' } | Should -BeFalse
        Test-UupReleaseReady $null | Should -BeFalse
        Test-UupReleaseReady @{ body='- **ISO image (buzzheavier):** https://buzzheavier.com/abc' } | Should -BeTrue
    }
    It 'requires all advertised volumes for fallback' {
        $r = @{ body='- **Split volumes (release assets):** 2 file(s), each at most 1900 MB - `a.7z.001`'
                assets=@(@{name='a.7z.001';state='uploaded';size=1}) }
        Test-UupReleaseReady $r | Should -BeFalse
        $r.assets += @{name='a.7z.002';state='uploaded';size=1}
        Test-UupReleaseReady $r | Should -BeTrue
    }
    It 'parses every script' {
        foreach ($file in Get-ChildItem "$PSScriptRoot/../scripts/*.ps*1") {
            $errors = $null
            $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$errors)
            $errors | Should -BeNullOrEmpty
        }
    }
    It 'refuses to clear a nonempty work directory' {
        $saved = $env:UUP_STATE_PATH
        try {
            $env:UUP_STATE_PATH = "$TestDrive/state.json"
            '{}' | Set-Content $env:UUP_STATE_PATH
            { & "$PSScriptRoot/../scripts/New-UupPackage.ps1" -WorkDir $TestDrive } | Should -Throw
            Test-Path $env:UUP_STATE_PATH | Should -BeTrue
        } finally { $env:UUP_STATE_PATH = $saved }
    }
}

Describe 'Isolated release job' {
    BeforeEach {
        $saved = @{}
        foreach ($key in 'TAG','RUNNER_TEMP','FORCE_FLAG','RELEASE_STATE','GITHUB_STEP_SUMMARY') {
            $saved[$key] = [Environment]::GetEnvironmentVariable($key)
        }
        $env:RUNNER_TEMP = $TestDrive
        $env:TAG = 'test-1'
        $env:RELEASE_STATE = 'release'
        $env:FORCE_FLAG = 'true'
        $env:GITHUB_STEP_SUMMARY = "$TestDrive/summary"
        $dir = New-Item -ItemType Directory "$TestDrive/release-data" -Force
        $fixture = @{ tag='test-1'; releaseState='release'; isoSha256=('a'*64); isoName='test.iso'
                      buzzheavier=@{url='https://buzzheavier.com/abc'}; releaseVolumes=@() }
        $fixture | ConvertTo-Json | Set-Content "$dir/manifest.json"
        "$($fixture.isoSha256)  test.iso" | Set-Content "$dir/SHA256SUMS.txt"
        '- **ISO image (buzzheavier):** https://buzzheavier.com/abc' | Set-Content "$dir/release_body.md"
        $global:UupTestCalls = [Collections.Generic.List[string]]::new()
        $global:UupTestFailure = $false
        $global:UupTestNew = $false
        if (Test-Path Function:gh) { throw 'Run tests under pwsh -NoProfile without an existing gh function' }
        $global:UupTestOwnsMock = $true
        function global:gh {
            $global:UupTestCalls.Add($args[1])
            $global:LASTEXITCODE = 0
            if ($global:UupTestNew -and $global:UupTestCalls.Count -eq 1) {
                $global:LASTEXITCODE = 1
                return 'release not found'
            }
            if ($args[1] -eq 'view') { '{"body":"- **ISO image (buzzheavier):** https://buzzheavier.com/abc"}' }
            if ($args[1] -eq 'upload' -and $global:UupTestFailure) { $global:LASTEXITCODE = 1 }
        }
    }
    AfterEach {
        if ($global:UupTestOwnsMock) { Remove-Item Function:gh }
        Remove-Variable -Scope Global -Name UupTestOwnsMock -ErrorAction SilentlyContinue
        Remove-Variable -Scope Global -Name UupTestCalls,UupTestFailure,UupTestNew
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key,$saved[$key]) }
        $global:LASTEXITCODE = 0
    }
    It 'creates a missing release and checks it' {
        $global:UupTestNew = $true
        & "$PSScriptRoot/../scripts/Complete-UupRelease.ps1"
        ($global:UupTestCalls -join ',') | Should -Be 'view,create,view'
    }
    It 'preserves existing release when upload fails' {
        $global:UupTestFailure = $true
        { & "$PSScriptRoot/../scripts/Complete-UupRelease.ps1" } | Should -Throw '*Replacement upload failed*'
        ($global:UupTestCalls -join ',') | Should -Be 'view,upload'
    }
    It 'uploads before editing and verifies the result' {
        & "$PSScriptRoot/../scripts/Complete-UupRelease.ps1"
        ($global:UupTestCalls -join ',') | Should -Be 'view,upload,edit,view'
    }
    It 'rejects a missing download before calling GitHub' {
        $fixture.buzzheavier = $null
        $fixture | ConvertTo-Json | Set-Content "$dir/manifest.json"
        { & "$PSScriptRoot/../scripts/Complete-UupRelease.ps1" } | Should -Throw '*No ISO download*'
        $global:UupTestCalls.Count | Should -Be 0
    }
}

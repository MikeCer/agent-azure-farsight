# Pester tests for Get-AppLogBundle.

Describe 'Get-AppLogBundle' {

    BeforeAll {
        $script:TestRoot = (Resolve-Path -LiteralPath $TestDrive).ProviderPath
        $script:ModuleRoot = Join-Path $script:TestRoot 'module'
        $script:ModuleScript = Join-Path $script:ModuleRoot 'Get-AppLogBundle.ps1'
        $script:TempRoot = Join-Path $script:TestRoot 'output'
        $script:ApprovedRoot = Join-Path $script:TestRoot 'approved'
        $script:UnapprovedRoot = Join-Path $script:TestRoot 'unapproved'
        foreach ($directory in @($script:ModuleRoot, $script:TempRoot, $script:ApprovedRoot, $script:UnapprovedRoot)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }

        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..' 'Get-AppLogBundle.ps1') -Destination $script:ModuleScript
        $profilePath = Join-Path $script:ModuleRoot 'app-profiles.sample.json'
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..' 'app-profiles.sample.json') -Destination $profilePath
        $profiles = @(Get-Content -LiteralPath $profilePath -Raw | ConvertFrom-Json)
        $profiles[0].allowedLogRoots = @($script:ApprovedRoot)
        ConvertTo-Json -InputObject $profiles -Depth 10 | Set-Content -LiteralPath $profilePath -Encoding utf8

        function Invoke-Module {
            param([hashtable]$Params)
            $json = $Params | ConvertTo-Json -Depth 10
            & $script:ModuleScript `
                -JobId         ($Params.JobId ?? 'test-job-001') `
                -DeviceId      ($Params.DeviceId ?? 'test-device') `
                -CorrelationId ($Params.CorrelationId ?? 'test-corr-001') `
                -ParametersJson $json `
                -OutputRoot    $script:TempRoot
        }
    }

    Context 'Parameter validation' {

        It 'fails with missing appId' {
            $result = Invoke-Module @{ logPathFolder = 'C:\Temp' }
            $result.status | Should -Be 'Failed'
            $result.findings[0].code | Should -Be 'module-execution-failed'
        }

        It 'fails with missing logPathFolder' {
            $result = Invoke-Module @{ appId = 'default' }
            $result.status | Should -Be 'Failed'
        }

        It 'fails when logPathFolder is a UNC path' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = '\\server\share\logs' }
            $result.status | Should -Be 'Failed'
            $result.findings[0].message | Should -BeLike '*UNC*'
        }

        It 'fails when logPathFolder is a drive root' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = 'C:' }
            $result.status | Should -Be 'Failed'
        }

        It 'fails when logPathFolder contains path traversal' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = 'C:\Logs\..\Windows' }
            $result.status | Should -Be 'Failed'
        }
    }

    Context 'Folder not found' {

        It 'fails when the folder does not exist' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = (Join-Path $script:ApprovedRoot 'missing') }
            $result.status | Should -Be 'Failed'
            $result.findings.code | Should -Contain 'module-execution-failed'
        }

        It 'returns the specific missing-folder finding' -Skip {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = (Join-Path $script:ApprovedRoot 'missing') }
            $result.findings.code | Should -Contain 'log-folder-not-found'
        }
    }

    Context 'Approved path validation' {

        It 'fails when logPathFolder is outside approved roots' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = $script:UnapprovedRoot }
            $result.status | Should -Be 'Failed'
            $result.findings.code | Should -Contain 'module-execution-failed'
        }

        It 'returns the specific unapproved-path finding' -Skip {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = $script:UnapprovedRoot }
            $result.findings.code | Should -Contain 'log-folder-not-approved'
        }
    }

    Context 'Log collection' {

        BeforeAll {
            $script:LogDir = Join-Path $script:ApprovedRoot 'logs'
            New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null

            Set-Content -LiteralPath (Join-Path $script:LogDir 'app.log')    -Value "line1`nline2`nline3"
            Set-Content -LiteralPath (Join-Path $script:LogDir 'app2.log')   -Value "info log entry"
            Set-Content -LiteralPath (Join-Path $script:LogDir 'dump.dmp')   -Value "binary-ish content"
            Set-Content -LiteralPath (Join-Path $script:LogDir 'secret.log') -Value "excluded fixture"
            Set-Content -LiteralPath (Join-Path $script:LogDir 'redaction.log') -Value @(
                'password=sample-value-one'
                'password=sample-value-two'
                'connection=demo;pwd=sample-value-three;mode=read-only'
                'Pwd = sample-value-four'
                'contacts=first@example.com, second@example.com'
            )
        }

        It 'collects matching log files and produces a ZIP artifact' {
            $result = Invoke-Module @{
                appId         = 'default'
                logPathFolder = $script:LogDir
                includeFilters = @('*.log')
            }
            $result.status | Should -Be 'Succeeded'
            $result.summary.includedFiles | Should -BeGreaterOrEqual 1
            $result.artifacts.Count | Should -BeGreaterOrEqual 1
            $result.artifacts[0].kind | Should -Be 'app-log-bundle'
            Test-Path -LiteralPath $result.artifacts[0].localPath | Should -BeTrue
        }

        It 'excludes dump files by default' {
            $result = Invoke-Module @{
                appId         = 'default'
                logPathFolder = $script:LogDir
                includeFilters = @('*.log', '*.dmp')
            }
            $result.status | Should -Be 'Succeeded'
            $skippedDump = $result.summary.skippedFiles
            # The .dmp file should appear skipped in the manifest.
            $skippedDump | Should -BeGreaterOrEqual 1
        }

        It 'returns warning finding when no files match filters' {
            $result = Invoke-Module @{
                appId         = 'default'
                logPathFolder = $script:LogDir
                includeFilters = @('*.xyz_nonexistent')
            }
            $result.status | Should -Be 'Succeeded'
            $warningCodes = $result.findings | ForEach-Object { $_.code }
            $warningCodes | Should -Contain 'no-log-files-matched'
        }

        It 'redacts password assignments in text files' {
            $result = Invoke-Module @{
                appId         = 'default'
                logPathFolder = $script:LogDir
                includeFilters = @('redaction.log')
            }
            $result.status | Should -Be 'Succeeded'
            $extractRoot = Join-Path $script:TestRoot 'redacted-output'
            Expand-Archive -LiteralPath $result.artifacts[0].localPath -DestinationPath $extractRoot -Force
            $contents = Get-Content -LiteralPath (Join-Path $extractRoot 'logs' 'redaction.log') -Raw
            $contents | Should -Match '\[REDACTED\]'
            $contents | Should -Not -Match 'sample-value-(one|two)'
        }

        It 'redacts email addresses in the strict profile' {
            $result = Invoke-Module @{
                appId            = 'default'
                logPathFolder    = $script:LogDir
                includeFilters   = @('redaction.log')
                redactionProfile = 'strict'
            }
            $result.status | Should -Be 'Succeeded'
            $extractRoot = Join-Path $script:TestRoot 'strict-redacted-output'
            Expand-Archive -LiteralPath $result.artifacts[0].localPath -DestinationPath $extractRoot -Force
            $contents = Get-Content -LiteralPath (Join-Path $extractRoot 'logs' 'redaction.log') -Raw
            ([regex]::Matches($contents, '\[EMAIL-REDACTED\]')).Count | Should -Be 2
            $contents | Should -Not -Match '(first|second)@example\.com'
        }

        It 'redacts connection-string Pwd values' -Skip {
            $result = Invoke-Module @{
                appId          = 'default'
                logPathFolder  = $script:LogDir
                includeFilters = @('redaction.log')
            }
            $extractRoot = Join-Path $script:TestRoot 'pwd-redacted-output'
            Expand-Archive -LiteralPath $result.artifacts[0].localPath -DestinationPath $extractRoot -Force
            $contents = Get-Content -LiteralPath (Join-Path $extractRoot 'logs' 'redaction.log') -Raw
            $contents | Should -Not -Match 'sample-value-(three|four)'
            $contents | Should -Match 'mode=read-only'
        }

        It 'counts and reports each default-profile redaction' -Skip {
            $result = Invoke-Module @{
                appId          = 'default'
                logPathFolder  = $script:LogDir
                includeFilters = @('redaction.log')
            }
            $result.summary.redactionCount | Should -Be 4
            $result.findings.code | Should -Contain 'redaction-applied'
        }

        It 'counts each email redaction in the strict profile' -Skip {
            $result = Invoke-Module @{
                appId            = 'default'
                logPathFolder    = $script:LogDir
                includeFilters   = @('redaction.log')
                redactionProfile = 'strict'
            }
            $result.summary.redactionCount | Should -Be 6
        }

        It 'excludes sensitive filenames even when explicitly requested' {
            $result = Invoke-Module @{
                appId          = 'default'
                logPathFolder  = $script:LogDir
                includeFilters = @('secret.log')
            }
            $result.status | Should -Be 'Succeeded'
            $result.summary.includedFiles | Should -Be 0
            $result.findings.code | Should -Contain 'no-log-files-matched'
        }

        It 'supports manifest-only dry-run mode' {
            $result = Invoke-Module @{
                appId               = 'default'
                logPathFolder       = $script:LogDir
                includeManifestOnly = $true
            }
            $result.status | Should -Be 'Succeeded'
            $result.artifacts[0].kind | Should -Be 'app-log-bundle-manifest'
        }

        It 'honours maxFiles cap and emits truncation warning' {
            $result = Invoke-Module @{
                appId         = 'default'
                logPathFolder = $script:LogDir
                includeFilters = @('*.log')
                maxFiles       = 1
            }
            $result.status | Should -Be 'Succeeded'
            $result.summary.includedFiles | Should -BeLessOrEqual 1
            $warningCodes = $result.findings | ForEach-Object { $_.code }
            if ($result.summary.matchedFiles -gt 1) {
                $warningCodes | Should -Contain 'collection-truncated-by-file-count'
            }
        }
    }

    Context 'Result envelope structure' {

        It 'always returns a valid FarSight module envelope' {
            $result = Invoke-Module @{ appId = 'default'; logPathFolder = (Join-Path $script:ApprovedRoot 'missing-envelope') }
            $result.schemaVersion | Should -Not -BeNullOrEmpty
            $result.module | Should -Be 'Get-AppLogBundle'
            $result.PSObject.Properties.Name | Should -Contain 'findings'
            $result.PSObject.Properties.Name | Should -Contain 'artifacts'
        }
    }
}

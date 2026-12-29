# tll.ps1 — the TLLOS project CLI.
#
# What works today:
#   tll templates list                 list every registered template
#   tll templates info <id>            show one template in detail
#   tll templates verify [<id>]        run the G1..G8 verifier
#   tll new <name> [--template <id>]   create a project from a template
#
# Only templates with status READY can be instantiated. PLANNED and BLOCKED
# templates stay in the registry so the roadmap is machine-readable, but `new`
# refuses them: a scaffold that cannot build is worse than no scaffold.
#
# The registry is spec/templates/TEMPLATE_REGISTRY.json — the same file the
# spec defines and the verifier reads. This script never edits it.
#
# Exit codes: 0 success, 1 usage error, 2 unknown or non-READY template,
#             3 no toolchain, 4 target directory exists, 5 scaffold did not build.
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = '',
    [Parameter(Position = 1)]
    [string]$Subject = '',
    [Parameter(Position = 2)]
    [string]$Third = '',
    [string]$Template = '',
    [string]$Dir = '',
    [switch]$NoBuild
)

$ErrorActionPreference = 'Stop'

$ToolsDir      = $PSScriptRoot
$RepoRoot      = Split-Path -Parent $ToolsDir
$TemplatesRoot = Join-Path $RepoRoot 'templates'
$RegistryPath  = Join-Path $RepoRoot 'spec/templates/TEMPLATE_REGISTRY.json'

function Show-Usage {
    Write-Host 'TLLOS project CLI'
    Write-Host ''
    Write-Host 'Usage:'
    Write-Host '  tll templates list'
    Write-Host '  tll templates info <id>'
    Write-Host '  tll templates verify [<id>]'
    Write-Host '  tll new <name> [--template <id>] [--dir <path>] [--NoBuild]'
    Write-Host ''
    Write-Host 'Templates live in templates/ and are declared in'
    Write-Host 'spec/templates/TEMPLATE_REGISTRY.json.'
    Write-Host 'Only READY templates can be instantiated.'
}

function Read-Registry {
    if (-not (Test-Path $RegistryPath)) {
        Write-Host "ERROR: registry not found at $RegistryPath"
        exit 1
    }
    return Get-Content $RegistryPath -Raw | ConvertFrom-Json
}

function Cmd-Templates {
    param([string]$Sub)
    $reg = Read-Registry
    switch ($Sub) {
        'list' {
            Write-Host ('{0,-20} {1,-8} {2}' -f 'ID', 'STATUS', 'PURPOSE')
            Write-Host ('{0,-20} {1,-8} {2}' -f ('-' * 20), ('-' * 8), ('-' * 34))
            foreach ($t in $reg.templates) {
                Write-Host ('{0,-20} {1,-8} {2}' -f $t.id, $t.status, $t.purpose)
            }
            $ready = @($reg.templates | Where-Object { $_.status -eq 'READY' }).Count
            Write-Host ''
            Write-Host ("$ready of $($reg.templates.Count) templates can be instantiated right now.")
            Write-Host 'A template is only READY when it builds, its tests run, and its'
            Write-Host 'behavioural cases pass on a real toolchain.'
            exit 0
        }
        'info' {
            if (-not $Third) { Write-Host 'ERROR: tll templates info <id>'; exit 1 }
            $t = $reg.templates | Where-Object { $_.id -eq $Third } | Select-Object -First 1
            if (-not $t) { Write-Host "ERROR: no template with id '$Third'"; exit 2 }
            Write-Host ("id:        " + $t.id)
            Write-Host ("name:      " + $t.name)
            Write-Host ("purpose:   " + $t.purpose)
            Write-Host ("status:    " + $t.status)
            Write-Host ("source:    " + $(if ($t.status -eq 'READY' -or (Test-Path (Join-Path $TemplatesRoot $t.id))) { "templates/$($t.id)" } else { '(not in tree yet)' }))
            if ($t.language_features) { Write-Host ("features:  " + (@($t.language_features) -join ', ')) }
            if ($t.blocked_by -and @($t.blocked_by).Count -gt 0) { Write-Host ("blocked:   " + (@($t.blocked_by) -join ', ')) }
            if ($t.evidence) { Write-Host ("evidence:  " + $t.evidence) }
            Write-Host ''
            if ($t.status -eq 'READY') {
                Write-Host ("Instantiate with: tll new <name> --template " + $t.id)
            }
            else {
                Write-Host 'This template cannot be instantiated. The reason is in "blocked" above.'
            }
            exit 0
        }
        'verify' {
            $verifier = Join-Path $TemplatesRoot 'verify-templates.ps1'
            if (-not (Test-Path $verifier)) { Write-Host 'ERROR: verify-templates.ps1 missing'; exit 1 }
            $argv = @('-NoProfile', '-File', $verifier)
            if ($Third) { $argv += @('-Template', $Third) }
            & pwsh @argv
            exit $LASTEXITCODE
        }
        default {
            Write-Host 'ERROR: tll templates <list|info|verify>'
            Show-Usage
            exit 1
        }
    }
}

function Cmd-New {
    param([string]$Name)
    if (-not $Name) {
        Write-Host 'ERROR: tll new <name>'
        exit 1
    }
    if ($Name -notmatch '^[a-z][a-z0-9-]{1,62}$') {
        Write-Host "ERROR: '$Name' is not a valid project name."
        Write-Host '       Use lowercase letters, digits and hyphens; start with a letter; 2..63 chars.'
        exit 1
    }
    if ($Name -in @('tllos', 'templates', 'test')) {
        Write-Host "ERROR: '$Name' is a reserved name."
        exit 1
    }

    $reg = Read-Registry
    $templateId = $Template
    if (-not $templateId) { $templateId = 'core-hello' }
    $tpl = $reg.templates | Where-Object { $_.id -eq $templateId } | Select-Object -First 1
    if (-not $tpl) {
        Write-Host "ERROR: no template with id '$templateId'."
        Write-Host '       Run: tll templates list'
        exit 2
    }
    if ($tpl.status -ne 'READY') {
        Write-Host ("ERROR: template '$templateId' is " + $tpl.status + ', not READY.')
        if ($tpl.blocked_by -and @($tpl.blocked_by).Count -gt 0) {
            Write-Host ("       Blocked by: " + (@($tpl.blocked_by) -join ', '))
        }
        Write-Host '       Refusing to scaffold a project that cannot build.'
        exit 2
    }

    $base = $Dir
    if (-not $base) { $base = (Get-Location).Path }
    if (-not (Test-Path -LiteralPath $base)) {
        Write-Host "ERROR: target directory does not exist: $base"
        exit 4
    }
    $target = Join-Path $base $Name
    if (Test-Path -LiteralPath $target) {
        Write-Host "ERROR: target already exists: $target"
        Write-Host '       Refusing to overwrite. Pick another name or remove the directory.'
        exit 4
    }

    $source = Join-Path $TemplatesRoot $tpl.id
    if (-not (Test-Path -LiteralPath $source)) {
        Write-Host "ERROR: template directory missing: $source"
        exit 2
    }

    New-Item -ItemType Directory -Path $target -Force | Out-Null
    $copied = 0
    foreach ($item in Get-ChildItem -LiteralPath $source -Recurse -File) {
        $rel = $item.FullName.Substring($source.Length + 1)
        if ($rel -match '^(build|\.git)[\\/]') { continue }
        $dest = Join-Path $target $rel
        $destDir = Split-Path -Parent $dest
        if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
        Copy-Item -LiteralPath $item.FullName -Destination $dest -Force
        $copied++
    }
    Write-Host "copied $copied files from template '$($tpl.id)' to $target"

    # The only two places that carry the instance identity. Rewriting more than
    # this risks touching prose that happens to mention the template name.
    $manifestPath = Join-Path $target 'tll.json'
    $manifestText = [IO.File]::ReadAllText($manifestPath)
    $manifestText = [regex]::Replace($manifestText, '("name"\s*:\s*")[^"]*(")', { param($m) $m.Groups[1].Value + $Name + $m.Groups[2].Value }, 'None')
    [IO.File]::WriteAllText($manifestPath, $manifestText, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "tll.json name set to '$Name'"

    $readmePath = Join-Path $target 'README.md'
    if (Test-Path $readmePath) {
        $lines = [IO.File]::ReadAllLines($readmePath)
        if ($lines.Count -gt 0 -and $lines[0].StartsWith('# ')) {
            $lines[0] = "# $Name"
            [IO.File]::WriteAllLines($readmePath, $lines, (New-Object System.Text.UTF8Encoding($false)))
            Write-Host "README.md title set to '# $Name'"
        }
    }

    if ($NoBuild) {
        Write-Host ''
        Write-Host 'Skipped the build (-NoBuild).'
        Write-Host "Next: cd $Name; scripts\build.ps1; scripts\test.ps1"
        exit 0
    }

    # The scaffold now lives outside the checkout, so the build cannot discover
    # the toolchain by walking upwards. Name it through TLL_HOME for this child
    # process only: writing an absolute path into the generated project would
    # make it unportable, which is the one thing a template must never be.
    if (-not $env:TLL_HOME -and (Test-Path (Join-Path $RepoRoot 'host/c/tllvm.exe'))) {
        $env:TLL_HOME = $RepoRoot
    }

    $buildScript = Join-Path $target 'scripts/build.ps1'
    Write-Host ''
    Write-Host 'Building the new project to prove the scaffold compiles...'
    Push-Location $target
    try { & pwsh -NoProfile -File $buildScript }
    finally { Pop-Location }
    $code = $LASTEXITCODE
    if ($code -eq 3) {
        Write-Host 'WARNING: no toolchain found, so the scaffold is unverified.'
        Write-Host '         Set TLL_HOME and run scripts\build.ps1.'
        exit 3
    }
    if ($code -ne 0) {
        Write-Host "ERROR: the scaffold did not build (exit $code)."
        exit 5
    }
    Write-Host ''
    Write-Host "Done. $Name builds."
    Write-Host "Next: cd $Name; scripts\test.ps1"
    Write-Host ""
    Write-Host "The generated project is portable: it finds the toolchain through TLL_HOME."
    Write-Host ("  TLL_HOME = " + $env:TLL_HOME)
    exit 0
}

switch ($Command) {
    'new' { Cmd-New -Name $Subject }
    'templates' { Cmd-Templates -Sub $Subject }
    '' { Show-Usage; exit 1 }
    default {
        Write-Host "ERROR: unknown command '$Command'"
        Show-Usage
        exit 1
    }
}

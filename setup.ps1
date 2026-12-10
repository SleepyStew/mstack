# Link mstack's skills into Claude Code, Codex and Antigravity on Windows. Safe
# to run again.
#
# The skills are links into this clone, so `git pull` updates them. Run this
# again after a pull adds or removes a skill. A file or folder already in the
# way is moved to <harness dir>\mstack-backup\<timestamp>\, never deleted. A
# link in the way is replaced. remove.ps1 takes the links out.
#
# The global instructions and the settings are personal, so they are left
# alone unless asked for:
#   -ApplyInstructions  link global\AGENTS.md in as the global instructions
#   -ApplySettings      merge claude\settings-overrides.json into Claude Code's
#                       settings.json, which stays a regular file and is copied
#                       to the backup folder before it changes
#   -All                both of the above
#   -DryRun             print what a run would do and change nothing
#
# Skill folders are linked as junctions, which need no special rights. The
# instruction files are symbolic links, which need Developer Mode (Settings >
# System > For developers) or an elevated shell.

param([switch]$ApplyInstructions, [switch]$ApplySettings, [switch]$All, [switch]$DryRun)

$ErrorActionPreference = 'Stop'

if ($All) { $ApplyInstructions = $true; $ApplySettings = $true }

$repo = $PSScriptRoot
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Test-LinkTo($Item, $Source) {
    if (-not $Item.LinkType) { return $false }
    foreach ($target in @($Item.Target)) {
        if ([IO.Path]::GetFullPath($target).TrimEnd('\') -ieq [IO.Path]::GetFullPath($Source).TrimEnd('\')) {
            return $true
        }
    }
    return $false
}

function Add-Link($Source, $Target, $HarnessHome, [switch]$Directory) {
    $item = Get-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
    if ($item -and (Test-LinkTo $item $Source)) {
        Write-Host "  ok      $Target"
        return
    }
    if ($item -and $item.LinkType) {
        # A link pointing somewhere else. Deleting a link leaves its target alone.
        if (-not $DryRun) { $item.Delete() }
    } elseif ($item) {
        $relative = $Target.Substring($HarnessHome.Length).TrimStart('\')
        $backup = Join-Path $HarnessHome (Join-Path "mstack-backup\$stamp" $relative)
        if (-not $DryRun) {
            New-Item -ItemType Directory -Force -Path (Split-Path $backup) | Out-Null
            Move-Item -LiteralPath $Target -Destination $backup
        }
        Write-Host "  backup  $Target -> $backup"
    }
    if ($DryRun) {
        Write-Host "  linked  $Target"
        return
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $Target) | Out-Null
    if ($Directory) {
        New-Item -ItemType Junction -Path $Target -Target $Source | Out-Null
    } else {
        try {
            New-Item -ItemType SymbolicLink -Path $Target -Target $Source | Out-Null
        } catch {
            throw "Could not link $Target. Turn on Developer Mode (Settings > System > For developers) or run this in an elevated shell, then run it again."
        }
    }
    Write-Host "  linked  $Target"
}

# Link every skill, then drop links to skills this clone no longer has.
function Add-SkillLinks($HarnessHome) {
    $skills = Join-Path $HarnessHome 'skills'
    foreach ($skill in Get-ChildItem -LiteralPath (Join-Path $repo 'skills') -Directory) {
        Add-Link $skill.FullName (Join-Path $skills $skill.Name) $HarnessHome -Directory
    }
    $ours = (Join-Path $repo 'skills') + '\'
    foreach ($entry in Get-ChildItem -LiteralPath $skills -Force -ErrorAction SilentlyContinue) {
        if (-not $entry.LinkType) { continue }
        $target = @($entry.Target)[0]
        if ($target -and $target.StartsWith($ours, [StringComparison]::OrdinalIgnoreCase) -and -not (Test-Path -LiteralPath $target)) {
            if (-not $DryRun) { $entry.Delete() }
            Write-Host "  removed $($entry.FullName) (skill no longer in mstack)"
        }
    }
}

# Objects merge key by key. Any other value, lists included, replaces the old one.
function Merge-Object($Base, $Overrides) {
    foreach ($property in $Overrides.PSObject.Properties) {
        $current = $Base.PSObject.Properties[$property.Name]
        if ($current -and $current.Value -is [System.Management.Automation.PSCustomObject] -and $property.Value -is [System.Management.Automation.PSCustomObject]) {
            Merge-Object $current.Value $property.Value
        } elseif ($current) {
            $current.Value = $property.Value
        } else {
            $Base | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value
        }
    }
}

function Merge-Settings($HarnessHome) {
    $target = Join-Path $HarnessHome 'settings.json'
    if ($DryRun) {
        Write-Host "  merge   $target (a dry run does not compare it)"
        return
    }
    # PowerShell 6 and later read a string that looks like a timestamp as a
    # date and write it back in another form. Only 7.5 and later can be told
    # to keep it a string.
    $dates = @{}
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $dates.DateKind = 'String' }
    $overrides = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $repo 'claude\settings-overrides.json') | ConvertFrom-Json @dates
    # The overrides name a shell for setup.sh to find. Claude Code on Windows
    # finds Git Bash itself.
    if ($overrides.env) { $overrides.env.PSObject.Properties.Remove('CLAUDE_CODE_SHELL') }
    $item = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
    $isLink = $item -and $item.LinkType
    # A link exists when its target does. Asking the link itself may say yes
    # for a dangling one.
    $linkTarget = if ($isLink) { @($item.Target)[0] } else { $null }
    $existed = if ($isLink) { $linkTarget -and (Test-Path -LiteralPath $linkTarget) } else { [bool]$item }
    # Writing through a dangling link would create a file at its target.
    $dangling = $isLink -and -not $existed
    $base = [pscustomobject]@{}
    if ($existed) {
        try {
            $base = Get-Content -Raw -Encoding UTF8 -LiteralPath $target | ConvertFrom-Json @dates
        } catch {
            throw "$target is not valid JSON. Fix it, then run setup again."
        }
        if ($base -isnot [System.Management.Automation.PSCustomObject]) {
            throw "$target does not hold a JSON object. Fix it, then run setup again."
        }
    }
    $before = $base | ConvertTo-Json -Depth 100 -Compress
    Merge-Object $base $overrides
    if (-not $dangling -and ($base | ConvertTo-Json -Depth 100 -Compress) -ceq $before) {
        Write-Host "  ok      $target"
        return
    }
    if ($dangling) {
        $item.Delete()
    } elseif ($existed) {
        $backup = Join-Path $HarnessHome "mstack-backup\$stamp"
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        Copy-Item -LiteralPath $target -Destination $backup
    }
    New-Item -ItemType Directory -Force -Path $HarnessHome | Out-Null
    $json = ($base | ConvertTo-Json -Depth 100) + "`n"
    [IO.File]::WriteAllText($target, $json, (New-Object Text.UTF8Encoding $false))
    if ($existed) { Write-Host "  merged  $target" } else { Write-Host "  created $target" }
}

function Test-Installed($Command, $HarnessHome) {
    (Get-Command $Command -ErrorAction SilentlyContinue) -or (Test-Path -LiteralPath $HarnessHome)
}

$claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
$antigravityHome = Join-Path $env:USERPROFILE '.gemini\config'

if (Test-Installed 'claude' $claudeHome) {
    Write-Host "Claude Code ($claudeHome)"
    if ($ApplyInstructions) { Add-Link (Join-Path $repo 'global\AGENTS.md') (Join-Path $claudeHome 'CLAUDE.md') $claudeHome }
    if ($ApplySettings) { Merge-Settings $claudeHome }
    Add-SkillLinks $claudeHome
} else {
    Write-Host 'Claude Code: not installed, skipped. Run this again once it is.'
}

if (Test-Installed 'codex' $codexHome) {
    Write-Host "Codex ($codexHome)"
    if ($ApplyInstructions) { Add-Link (Join-Path $repo 'global\AGENTS.md') (Join-Path $codexHome 'AGENTS.md') $codexHome }
    Add-SkillLinks $codexHome
} else {
    Write-Host 'Codex: not installed, skipped. Run this again once it is.'
}

if (Test-Installed 'agy' $antigravityHome) {
    Write-Host "Antigravity ($antigravityHome)"
    if ($ApplyInstructions) {
        # Antigravity reads its instructions from the folder above its config.
        $gemini = Join-Path $env:USERPROFILE '.gemini'
        Add-Link (Join-Path $repo 'global\AGENTS.md') (Join-Path $gemini 'AGENTS.md') $gemini
    }
    Add-SkillLinks $antigravityHome
} else {
    Write-Host 'Antigravity: not installed, skipped. Run this again once it is.'
}

if (-not $ApplyInstructions) {
    Write-Host 'Your global instructions were not touched. To link global\AGENTS.md in as them, run this with -ApplyInstructions.'
}
if (-not $ApplySettings) {
    Write-Host "Claude Code's settings.json was not touched. To merge claude\settings-overrides.json into it, run this with -ApplySettings."
}
if ($DryRun) {
    Write-Host 'Dry run: nothing was changed. The lines above are what a real run would do.'
} else {
    Write-Host 'Done. New sessions pick this up. Sessions already running keep what they loaded.'
}

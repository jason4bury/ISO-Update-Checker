<#
.SYNOPSIS
    ISO Update Checker - where each kind of disc image is checked for a newer version.

.DESCRIPTION
    Dot-sourced by ISO-Update-Checker.ps1, and loaded again into each background check.
    Nothing here touches the user's files: it only reads the projects' own public release
    pages and lists (no keys, no paid services).

    Each kind of image (a "family") has:
        Match   a regex for the file name, with the version in the group <v>
        Track   how to get the release series from a version ("24.04" from "24.04.4"), or $null
                when the project has no series (Arch, Tumbleweed ...)
        Feed    a scriptblock that returns what the project offers now: objects with Name, Url
                and, where the project publishes one, Hash + Algo (SHA256, SHA1 or MD5)
    A file the project offers is matched with the user's file by the same name shape: the user's
    own name with the version swapped (so a Kubuntu desktop ISO is only compared with Kubuntu
    desktop ISOs). The new file is named the user's way too.

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE). Windows PowerShell 5.1.
#>

Set-StrictMode -Off
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { Write-Verbose 'TLS 1.2 already on' }

if (-not $script:IucUserAgent) { $script:IucUserAgent = 'ISO-Update-Checker/1.00 (+https://github.com/jason4bury/ISO-Update-Checker)' }
if (-not $script:IucWebCache) { $script:IucWebCache = [hashtable]::Synchronized(@{}) }

# ---------------------------------------------------------------------------
#  Web helpers
# ---------------------------------------------------------------------------
function Get-IucResponse {
    <# A web response, following redirects itself (Windows PowerShell 5.1 doesn't follow a 308). #>
    param([Parameter(Mandatory)][string]$Url, [long]$From = 0, [int]$TimeoutMs = 60000)
    for ($hop = 0; $hop -lt 10; $hop++) {
        $req = [Net.HttpWebRequest]::Create($Url)
        $req.UserAgent = $script:IucUserAgent
        $req.AllowAutoRedirect = $false
        $req.Timeout = $TimeoutMs; $req.ReadWriteTimeout = $TimeoutMs
        if ($From -gt 0) { $req.AddRange($From) } else { $req.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate }
        $res = $null
        try { $res = $req.GetResponse() }
        catch [Net.WebException] { $res = $_.Exception.Response; if (-not $res -or [int]$res.StatusCode -lt 300 -or [int]$res.StatusCode -ge 400) { throw } }
        $code = [int]$res.StatusCode
        if ($code -ge 300 -and $code -lt 400 -and $res.Headers['Location']) {
            $next = New-Object Uri ((New-Object Uri $Url), $res.Headers['Location'])
            $res.Close(); $Url = $next.AbsoluteUri; continue
        }
        return $res
    }
    throw "Too many redirects for $Url"
}

function Get-IucText {
    <# A page or small file as text (cached for this check), or $null when it isn't there. #>
    param([Parameter(Mandatory)][string]$Url, [switch]$NoCache)
    if (-not $NoCache -and $script:IucWebCache.ContainsKey($Url)) { return $script:IucWebCache[$Url] }
    $text = $null
    for ($try = 1; $try -le 2 -and $null -eq $text; $try++) {
        try {
            # A release list is small: 15 seconds is plenty (downloads keep their own, longer wait).
            $res = Get-IucResponse $Url -TimeoutMs 15000
            try { $sr = New-Object IO.StreamReader ($res.GetResponseStream()); $text = $sr.ReadToEnd(); $sr.Dispose() } finally { $res.Close() }
        } catch [Net.WebException] {
            $r = $_.Exception.Response
            if ($r -and [int]$r.StatusCode -in 403, 404, 410) { break }   # not there: don't try again
            # A server that takes the connection but never answers won't answer a second time either.
            if ($_.Exception.Status -eq [Net.WebExceptionStatus]::Timeout) { Write-Verbose "No answer from $Url (timed out)"; break }
            if ($try -eq 2) { Write-Verbose "No answer from $Url : $($_.Exception.Message)" } else { Start-Sleep -Milliseconds 800 }
        } catch { Write-Verbose "No answer from $Url : $($_.Exception.Message)"; break }
    }
    if (-not $NoCache) { $script:IucWebCache[$Url] = $text }
    return $text
}

function Get-IucFirstMirror {
    <# The first of a project's mirrors whose listing page answers (the first one when none do). #>
    param([Parameter(Mandatory)][string[]]$Roots)
    foreach ($root in $Roots) { if ($null -ne (Get-IucText $root)) { return $root } }
    return $Roots[0]
}

function Get-IucLinks {
    <# The links on a directory listing page (href values), without sorting or query links. #>
    param([string]$Html)
    if (-not $Html) { return @() }
    # A HashSet keeps the order and drops repeats quickly (Select-Object -Unique is slow on big pages).
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($m in [regex]::Matches($Html, 'href="([^"?#]+)"', 'IgnoreCase')) {
        $h = [Net.WebUtility]::HtmlDecode($m.Groups[1].Value)
        if ($seen.Add($h)) { $out.Add($h) }
    }
    return $out.ToArray()
}

function Get-IucSubdirs {
    <# Folder names on a listing page that look like versions (24.04/, 13.8.0/, 8.3/), oldest first. #>
    param([string]$Url, [string]$Pattern = '^\d+(\.\d+)*$')
    $names = @(Get-IucLinks (Get-IucText $Url) | ForEach-Object { ($_ -replace '^.*/(?=[^/]+/$)', '').TrimEnd('/') } |
        Where-Object { $_ -match $Pattern } | Select-Object -Unique)
    return @(Get-IucSortedVersion $names)
}

function Read-IucSums {
    <# A checksum list (SHA256SUMS, sha256sum.txt, CHECKSUM.SHA256 ...) as name -> hash.
       Handles "hash *name", "hash  name" and "SHA256 (name) = hash". #>
    param([string]$Text)
    $map = @{}
    if (-not $Text) { return $map }
    foreach ($line in ($Text -split "`r?`n")) {
        $m = [regex]::Match($line, '^\s*([0-9a-fA-F]{32,128})\s+\*?(.+?)\s*$')
        if ($m.Success) { $map[(Split-Path -Leaf $m.Groups[2].Value)] = $m.Groups[1].Value.ToLowerInvariant(); continue }
        $m = [regex]::Match($line, '^\s*\w+\s*\((.+?)\)\s*=\s*([0-9a-fA-F]{32,128})\s*$')
        if ($m.Success) { $map[(Split-Path -Leaf $m.Groups[1].Value)] = $m.Groups[2].Value.ToLowerInvariant() }
    }
    return $map
}

function Get-IucAlgo([string]$Hash) {
    switch ($Hash.Length) { 32 { 'MD5' } 40 { 'SHA1' } 64 { 'SHA256' } 128 { 'SHA512' } default { '' } }
}

function New-IucOffer {
    <# One file a project offers. #>
    param([string]$Name, [string]$Url, [string]$Hash = '', [string]$Version = '', [string]$NewName = '', [string]$Note = '', [string]$Page = '', [string]$Kind = 'http')
    $h = if ($Hash) { $Hash.ToLowerInvariant() } else { '' }
    return [pscustomobject]@{ Name = $Name; Url = $Url; Hash = $h; Algo = $(if ($h) { Get-IucAlgo $h } else { '' }); Version = $Version; NewName = $NewName; Note = $Note; Page = $Page; Kind = $Kind; Track = '' }
}

function Get-IucOffersFromSums {
    <# Every file in a folder's checksum list, as offers. #>
    param([string]$Folder, [string]$SumsName)
    $Folder = $Folder.TrimEnd('/') + '/'
    $sums = Read-IucSums (Get-IucText ($Folder + $SumsName))
    return @(foreach ($k in $sums.Keys) { New-IucOffer -Name $k -Url ($Folder + $k) -Hash $sums[$k] })
}

function Get-IucSourceForge {
    <# Files of a SourceForge project from its RSS feed (with the MD5 SourceForge publishes for each). #>
    param([string]$Project, [string]$Path = '', [string]$Skip = '')
    $url = "https://sourceforge.net/projects/$Project/rss" + $(if ($Path) { '?path=' + $Path } else { '' })
    $text = Get-IucText $url
    if (-not $text) { return @() }
    $out = @()
    try {
        $x = [xml]$text
        foreach ($item in @($x.rss.channel.item)) {
            $title = [string]$item.title.InnerText; if (-not $title) { $title = [string]$item.title }
            if (-not $title -or ($Skip -and $title -match $Skip)) { continue }
            $md5 = ''
            $content = $item.content
            if ($content -and $content.hash) { $md5 = [string]$content.hash.InnerText; if (-not $md5) { $md5 = [string]$content.hash } }
            $name = Split-Path -Leaf $title
            $out += New-IucOffer -Name $name -Url ("https://downloads.sourceforge.net/project/$Project" + $title) -Hash $md5 -Page "https://sourceforge.net/projects/$Project/files$((Split-Path -Parent $title).Replace('\', '/'))/"
        }
    } catch { Write-Verbose "SourceForge feed for $Project couldn't be read: $($_.Exception.Message)" }
    return $out
}

function Get-IucGitHub {
    <# Files of a project's newest GitHub releases (with the SHA-256 GitHub keeps for each). #>
    param([string]$Repo)
    $text = Get-IucText "https://api.github.com/repos/$Repo/releases?per_page=5"
    if (-not $text) { return @() }
    $out = @()
    foreach ($r in @($text | ConvertFrom-Json | ForEach-Object { $_ })) {
        if ($r.draft -or $r.prerelease) { continue }
        foreach ($a in @($r.assets)) {
            $h = if ($a.digest -match '^sha256:([0-9a-f]{64})$') { $Matches[1] } else { '' }
            $out += New-IucOffer -Name $a.name -Url $a.browser_download_url -Hash $h -Page $r.html_url
        }
    }
    return $out
}

# ---------------------------------------------------------------------------
#  Versions
# ---------------------------------------------------------------------------
function Compare-IucVersion([string]$A, [string]$B) {
    <# -1, 0 or 1: version A against version B, number by number (24.04.10 is newer than 24.04.9). #>
    $pa = @($A -split '[^0-9A-Za-z]+' | Where-Object { $_ }); $pb = @($B -split '[^0-9A-Za-z]+' | Where-Object { $_ })
    for ($i = 0; $i -lt [Math]::Max($pa.Count, $pb.Count); $i++) {
        $x = if ($i -lt $pa.Count) { $pa[$i] } else { '0' }; $y = if ($i -lt $pb.Count) { $pb[$i] } else { '0' }
        $nx = 0L; $ny = 0L
        if ([long]::TryParse($x, [ref]$nx) -and [long]::TryParse($y, [ref]$ny)) { if ($nx -ne $ny) { return [Math]::Sign($nx - $ny) } }
        else { $c = [string]::Compare($x, $y, $true); if ($c) { return [Math]::Sign($c) } }
    }
    return 0
}

function Get-IucSortedVersion {
    <# Version strings, oldest first. #>
    param([string[]]$Versions)
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($v in $Versions) {
        if (-not $v) { continue }
        $i = $out.Count
        while ($i -gt 0 -and (Compare-IucVersion $out[$i - 1] $v) -gt 0) { $i-- }
        $out.Insert($i, $v)
    }
    return $out.ToArray()
}

function Get-IucMajor([string]$V) { return ($V -split '[.-]')[0] }
function Get-IucTwoPart([string]$V) { $p = @($V -split '\.'); if ($p.Count -ge 2) { return "$($p[0]).$($p[1])" } return $V }

# ---------------------------------------------------------------------------
#  The families
# ---------------------------------------------------------------------------
$script:IucUbuntuNames = @{
    'ubuntu' = 'Ubuntu'; 'kubuntu' = 'Kubuntu'; 'xubuntu' = 'Xubuntu'; 'lubuntu' = 'Lubuntu'; 'ubuntu-budgie' = 'Ubuntu Budgie'
    'ubuntu-mate' = 'Ubuntu MATE'; 'ubuntustudio' = 'Ubuntu Studio'; 'ubuntucinnamon' = 'Ubuntu Cinnamon'; 'ubuntu-unity' = 'Ubuntu Unity'; 'edubuntu' = 'Edubuntu'
    'ubuntukylin' = 'Ubuntu Kylin'
}

$script:IucFamilies = @(
    @{  Id = 'ubuntu'; Label = { param($m) $script:IucUbuntuNames[$m.Groups['f'].Value.ToLowerInvariant()] + ' ' + $m.Groups['v'].Value + $(if ($m.Groups['r'].Value -match 'server') { ' Server' } elseif ($m.Groups['r'].Value -match 'desktop|dvd') { ' Desktop' } else { '' }) }
        Match = '^(?<f>ubuntu|kubuntu|xubuntu|lubuntu|ubuntu-budgie|ubuntu-mate|ubuntustudio|ubuntucinnamon|ubuntu-unity|edubuntu|ubuntukylin)-(?<v>\d\d\.\d\d(?:\.\d+)?)(?<r>-.*)?\.iso$'
        Track = { param($v) Get-IucTwoPart $v }
        Page = { param($m) if ($m.Groups['f'].Value -eq 'ubuntu') { 'https://releases.ubuntu.com/' } else { "https://cdimage.ubuntu.com/$($m.Groups['f'].Value.ToLowerInvariant())/releases/" } }
        Feed = { param($Info)
            $f = $Info.Match.Groups['f'].Value.ToLowerInvariant()
            $root = if ($f -eq 'ubuntu') { 'https://releases.ubuntu.com/' } else { "https://cdimage.ubuntu.com/$f/releases/" }
            $series = @(Get-IucSubdirs $root '^\d\d\.\d\d$' | Where-Object { (Compare-IucVersion $_ $Info.Track) -ge 0 })
            foreach ($s in $series) {
                $dir = if ($f -eq 'ubuntu') { "$root$s/" } else { "$root$s/release/" }
                Get-IucOffersFromSums $dir 'SHA256SUMS'
            }
            # Is the user's own series still on the list? (Old ones move to old-releases and get no more point releases.)
            if (-not (@(Get-IucSubdirs $root '^\d\d\.\d\d$') -contains $Info.Track)) { New-IucOffer -Kind 'eol' -Note "$($Info.Track) is no longer supported, so there won't be more updates for it." }
        }
    }
    @{  Id = 'debian'; Label = { param($m) 'Debian ' + $m.Groups['v'].Value + $(if ($m.Groups['r'].Value -match 'netinst') { ' netinst' } elseif ($m.Groups['r'].Value -match 'DVD') { ' DVD' } elseif ($m.Groups['l'].Value) { ' live' } else { '' }) }
        Match = '^debian-(?<l>live-)?(?<v>\d+\.\d+\.\d+)-(?<a>amd64|arm64|i386|armhf|ppc64el|s390x)(?<r>-.*)?\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://www.debian.org/CD/http-ftp/' }
        Feed = { param($Info)
            $arch = $Info.Match.Groups['a'].Value; $live = [bool]$Info.Match.Groups['l'].Value
            $cur = @(Get-IucSubdirs 'https://cdimage.debian.org/debian-cd/' '^\d+\.\d+\.\d+$')
            $arc = @(Get-IucSubdirs 'https://cdimage.debian.org/cdimage/archive/' '^\d+\.\d+\.\d+$')
            $bases = @()
            foreach ($v in $cur) { $bases += [pscustomobject]@{ V = $v; Url = "https://cdimage.debian.org/debian-cd/$v" } }
            # The newest archived point release of the user's own major version (and later majors, if they're archived).
            $mine = Get-IucMajor $Info.Version
            foreach ($maj in @($arc | ForEach-Object { Get-IucMajor $_ } | Select-Object -Unique)) {
                if ((Compare-IucVersion $maj $mine) -lt 0) { continue }
                if (@($cur | Where-Object { (Get-IucMajor $_) -eq $maj }).Count) { continue }
                $top = @($arc | Where-Object { (Get-IucMajor $_) -eq $maj })[-1]
                $bases += [pscustomobject]@{ V = $top; Url = "https://cdimage.debian.org/cdimage/archive/$top" }
            }
            foreach ($b in $bases) {
                if ($live) { Get-IucOffersFromSums "$($b.Url)-live/$arch/iso-hybrid/" 'SHA256SUMS' }
                else {
                    Get-IucOffersFromSums "$($b.Url)/$arch/iso-cd/" 'SHA256SUMS'
                    Get-IucOffersFromSums "$($b.Url)/$arch/iso-dvd/" 'SHA256SUMS'
                }
            }
        }
    }
    @{  Id = 'arch'; Label = { param($m) 'Arch Linux ' + $m.Groups['v'].Value }
        Match = '^archlinux-(?<v>\d{4}\.\d\d\.\d\d)-x86_64\.iso$'
        Page = { param($m) 'https://archlinux.org/download/' }
        Feed = { param($Info)
            $t = Get-IucText 'https://archlinux.org/releng/releases/json/'
            if (-not $t) { return }
            foreach ($r in @(($t | ConvertFrom-Json).releases | Where-Object { $_.available } | Select-Object -First 3)) {
                New-IucOffer -Name ("archlinux-$($r.version)-x86_64.iso") -Url ("https://geo.mirror.pkgbuild.com/iso/$($r.version)/archlinux-$($r.version)-x86_64.iso") -Hash ([string]$r.sha256_sum)
            }
        }
    }
    @{  Id = 'fedora'; Label = { param($m) 'Fedora ' + ($m.Groups['e'].Value -replace '-(dvd|netinst|Live|Desktop-Live|Live)$', '' -replace '-', ' ') + ' ' + (Get-IucMajor $m.Groups['v'].Value) }
        Match = '^Fedora-(?<e>[A-Za-z0-9-]+?)-(?:x86_64-|aarch64-)?(?<v>\d+-\d+\.\d+)(?:\.(?:x86_64|aarch64))?\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://fedoraproject.org/' }
        Feed = { param($Info)
            $t = Get-IucText 'https://fedoraproject.org/releases.json'
            if (-not $t) { return }
            foreach ($r in @($t | ConvertFrom-Json | ForEach-Object { $_ })) {
                if ($r.link -notmatch '\.iso$' -or $r.version -match '[a-z]') { continue }
                New-IucOffer -Name (Split-Path -Leaf $r.link) -Url $r.link -Hash ([string]$r.sha256)
            }
        }
    }
    @{  Id = 'freebsd'; Label = { param($m) 'FreeBSD ' + $m.Groups['v'].Value + ' ' + ($m.Groups['r'].Value -replace '^.*-', '') }
        Match = '^FreeBSD-(?<v>\d+\.\d+)-RELEASE-(?<a>[a-z0-9]+(?:-[a-z0-9]+)?)-(?<r>bootonly|disc1|dvd1|mini-memstick|memstick)\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://www.freebsd.org/where/' }
        Feed = { param($Info)
            $arch = $Info.Match.Groups['a'].Value
            $vers = @(Get-IucSubdirs 'https://download.freebsd.org/releases/ISO-IMAGES/' '^\d+\.\d+$' | Where-Object { (Compare-IucVersion $_ $Info.Version) -ge 0 })
            foreach ($v in $vers) {
                $dir = "https://download.freebsd.org/releases/ISO-IMAGES/$v/"
                Get-IucOffersFromSums $dir "CHECKSUM.SHA256-FreeBSD-$v-RELEASE-$arch"   # only real releases have this (not BETA or RC)
            }
        }
    }
    @{  Id = 'tumbleweed'; Label = { param($m) 'openSUSE Tumbleweed ' + $m.Groups['e'].Value + ' ' + $m.Groups['v'].Value }
        Match = '^openSUSE-Tumbleweed-(?<e>DVD|NET|GNOME-Live|KDE-Live|XFCE-Live|Rescue-CD)-(?<a>x86_64|aarch64)-Snapshot(?<v>\d{8})-Media\.iso$'
        Page = { param($m) 'https://get.opensuse.org/tumbleweed/' }
        Feed = { param($Info)
            $e = $Info.Match.Groups['e'].Value; $a = $Info.Match.Groups['a'].Value
            $t = Get-IucText "https://download.opensuse.org/tumbleweed/iso/openSUSE-Tumbleweed-$e-$a-Current.iso.sha256"
            $sums = Read-IucSums $t
            foreach ($k in $sums.Keys) { New-IucOffer -Name $k -Url "https://download.opensuse.org/tumbleweed/iso/$k" -Hash $sums[$k] }
        }
    }
    @{  Id = 'leap'; Label = { param($m) 'openSUSE Leap ' + $m.Groups['v'].Value }
        Match = '^openSUSE-Leap-(?<v>\d+\.\d+)-(?<r>DVD|NET|offline-installer|online-installer)-(?<a>x86_64|aarch64)(?:-Media|-Build[\d.]+-Media)?\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://get.opensuse.org/leap/' }
        Feed = { param($Info)
            foreach ($v in @(Get-IucSubdirs 'https://download.opensuse.org/distribution/leap/' '^\d+\.\d+$' | Where-Object { (Compare-IucVersion $_ $Info.Version) -ge 0 })) {
                $dir = "https://download.opensuse.org/distribution/leap/$v/iso/"
                foreach ($n in @(Get-IucLinks (Get-IucText $dir) | ForEach-Object { Split-Path -Leaf $_ } | Where-Object { $_ -match '\.iso$' } | Select-Object -Unique)) {
                    $h = @((Read-IucSums (Get-IucText "$dir$n.sha256")).Values)[0]
                    New-IucOffer -Name $n -Url "$dir$n" -Hash $h
                }
            }
        }
    }
    @{  Id = 'centos'; Label = { param($m) 'CentOS Stream ' + $m.Groups['m'].Value + ' (latest)' }
        Match = '^CentOS-Stream-(?<m>\d+)-latest-(?<a>x86_64|aarch64)-(?<k>dvd1|boot)\.iso$'
        FromDate = $true   # no version in the name: the file's date stands in for it
        Page = { param($m) 'https://www.centos.org/download/' }
        Feed = { param($Info)
            $m = $Info.Match.Groups['m'].Value; $a = $Info.Match.Groups['a'].Value; $k = $Info.Match.Groups['k'].Value
            $dir = "https://mirror.stream.centos.org/$m-stream/BaseOS/$a/iso/"
            $builds = @(Get-IucLinks (Get-IucText $dir) | ForEach-Object { Split-Path -Leaf $_ } | Where-Object { $_ -match "^CentOS-Stream-$m-(\d{8})\.\d+-$a-$k\.iso$" } | Select-Object -Unique)
            $top = @($builds | Sort-Object)[-1]
            if ($top) {
                $date = [regex]::Match($top, '-(\d{8})\.').Groups[1].Value
                $h = @((Read-IucSums (Get-IucText "$dir$top.SHA256SUM")).Values)[0]
                New-IucOffer -Name $top -Url "$dir$top" -Hash $h -Version $date -NewName $Info.Name -Note "Built $([datetime]::ParseExact($date, 'yyyyMMdd', $null).ToString('d MMM yyyy')); the date on your file stands in for its version."
            }
        }
    }
    @{  Id = 'mint'; Label = { param($m) 'Linux Mint ' + $m.Groups['v'].Value + ' ' + ($m.Groups['e'].Value.Substring(0, 1).ToUpper() + $m.Groups['e'].Value.Substring(1)) }
        Match = '^linuxmint-(?<v>\d+(?:\.\d+)?)-(?<e>cinnamon|mate|xfce)-64bit\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://linuxmint.com/download.php' }
        Feed = { param($Info)
            $root = Get-IucFirstMirror 'https://mirrors.edge.kernel.org/linuxmint/stable/', 'https://ftp.fau.de/mint/iso/stable/'
            foreach ($v in @(Get-IucSubdirs $root '^\d+(\.\d+)?$' | Where-Object { (Compare-IucVersion $_ $Info.Version) -ge 0 } | Select-Object -Last 4)) {
                Get-IucOffersFromSums "$root$v/" 'sha256sum.txt'
            }
        }
    }
    @{  Id = 'lmde'; Label = { param($m) 'LMDE ' + $m.Groups['v'].Value }
        Match = '^lmde-(?<v>\d+)-cinnamon-64bit\.iso$'
        Page = { param($m) 'https://linuxmint.com/download_lmde.php' }
        Feed = { param($Info)
            $root = Get-IucFirstMirror 'https://mirrors.edge.kernel.org/linuxmint/debian/', 'https://ftp.fau.de/mint/iso/debian/'
            Get-IucLinks (Get-IucText $root) | ForEach-Object { Split-Path -Leaf $_ } | Where-Object { $_ -match '^lmde-\d+-cinnamon-64bit\.iso$' } | Select-Object -Unique | ForEach-Object { New-IucOffer -Name $_ -Url "$root$_" }
        }
    }
    @{  Id = 'manjaro'; Label = { param($m) 'Manjaro ' + $m.Groups['e'].Value.Substring(0, 1).ToUpper() + $m.Groups['e'].Value.Substring(1) + ' ' + ($m.Groups['v'].Value -replace '-.*$', '') }
        Match = '^manjaro-(?<e>[a-z0-9]+)-(?<v>\d+\.\d+(?:\.\d+)?-\d{6}-linux\d+)\.iso$'
        Page = { param($m) 'https://manjaro.org/products/download/x86' }
        Feed = { param($Info)
            $t = Get-IucText 'https://manjaro.org/products/download/x86'
            foreach ($u in @([regex]::Matches([string]$t, 'https://download\.manjaro\.org/[a-z0-9]+/[0-9.]+/manjaro-[a-z0-9]+-[0-9.]+-\d{6}-linux\d+\.iso') | ForEach-Object { $_.Value } | Select-Object -Unique)) {
                New-IucOffer -Name (Split-Path -Leaf $u) -Url $u -Note 'sha256 at download'
            }
        }
        HashUrl = { param($Offer) $Offer.Url + '.sha256' }   # Manjaro keeps the checksum beside each ISO
    }
    @{  Id = 'neon'; Label = { param($m) 'KDE neon User ' + $m.Groups['v'].Value }
        Match = '^neon-user-(?:desk-)?(?<v>\d{8}-\d{4})\.iso$'
        Page = { param($m) 'https://neon.kde.org/download' }
        Feed = { param($Info)
            $root = 'https://files.kde.org/neon/images/desk/user/'
            $top = @(Get-IucSubdirs $root '^\d{8}-\d{4}$')[-1]
            if ($top) { New-IucOffer -Name "neon-user-desk-$top.iso" -Url "$root$top/neon-user-desk-$top.iso" -Version $top -Note 'KDE neon publishes a signature, not a checksum, so this one is not checksum checked.' }
        }
    }
    @{  Id = 'linuxlite'; Label = { param($m) 'Linux Lite ' + $m.Groups['v'].Value }
        Match = '^linux-lite-(?<v>\d+\.\d+)-64bit\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://www.linuxliteos.com/download.php' }
        Feed = { param($Info) Get-IucSourceForge 'linux-lite' }
    }
    @{  Id = 'gparted'; Label = { param($m) 'GParted Live ' + $m.Groups['v'].Value }
        Match = '^gparted-live-(?<v>\d+\.\d+\.\d+-\d+)-(?<a>amd64|i686|i686-pae)\.iso$'
        Page = { param($m) 'https://gparted.org/download.php' }
        Feed = { param($Info) Get-IucSourceForge 'gparted' '/gparted-live-stable' }
    }
    @{  Id = 'clonezilla'; Label = { param($m) 'Clonezilla Live ' + $m.Groups['v'].Value }
        Match = '^clonezilla-live-(?<v>\d+\.\d+\.\d+-\d+)-(?<a>amd64|i686|i686-pae|arm64)\.iso$'
        Page = { param($m) 'https://clonezilla.org/downloads.php' }
        Feed = { param($Info) Get-IucSourceForge 'clonezilla' '/clonezilla_live_stable' }
    }
    @{  Id = 'rescuezilla'; Label = { param($m) 'Rescuezilla ' + $m.Groups['v'].Value }
        Match = '^rescuezilla-(?<v>\d+\.\d+(?:\.\d+)?)-64bit\.(?<c>[a-z]+)\.iso$'
        AnyCodename = $true   # the Ubuntu code name in the name changes from release to release
        Page = { param($m) 'https://rescuezilla.com/download' }
        Feed = { param($Info) Get-IucGitHub 'rescuezilla/rescuezilla' }
    }
    @{  Id = 'bootrepair'; Label = { param($m) 'Boot-Repair-Disk ' + $m.Groups['v'].Value }
        Match = '^boot-repair-disk-(?<v>\d+(?:\.\d+)*)-64bit\.iso$'
        Page = { param($m) 'https://sourceforge.net/projects/boot-repair-cd/files/' }
        Feed = { param($Info) Get-IucSourceForge 'boot-repair-cd' }
    }
    @{  Id = 'hirens'; Label = { param($m) "Hiren's BootCD PE " + $m.Groups['v'].Value }
        Match = '^HBCD_PE_x64_v(?<v>\d+\.\d+\.\d+)\.iso$'
        Page = { param($m) 'https://www.hirensbootcd.org/download/' }
        Feed = { param($Info)
            $t = [string](Get-IucText 'https://www.hirensbootcd.org/download/')
            $v = [regex]::Match($t, "Hiren's BootCD PE x64 \(v(\d+\.\d+\.\d+)\)").Groups[1].Value
            if (-not $v) { $v = [regex]::Match($t, 'HBCD_PE_x64[^<]{0,40}?v?(\d+\.\d+\.\d+)').Groups[1].Value }
            $h = [regex]::Match($t, 'ISO SHA-256</strong></td>\s*<td[^>]*>\s*([0-9a-fA-F]{64})').Groups[1].Value
            if ($v) { New-IucOffer -Name 'HBCD_PE_x64.iso' -Url 'https://www.hirensbootcd.org/files/HBCD_PE_x64.iso' -Hash $h -Version $v }
        }
    }
    @{  Id = 'omv'; Label = { param($m) 'OpenMediaVault ' + $m.Groups['v'].Value }
        Match = '^openmediavault_(?<v>\d+\.\d+\.\d+)-amd64\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Page = { param($m) 'https://www.openmediavault.org/download.html' }
        Feed = { param($Info) Get-IucSourceForge 'openmediavault' '/iso' }
    }
    @{  Id = 'truenas'; Label = { param($m) 'TrueNAS SCALE ' + $m.Groups['v'].Value }
        Match = '^TrueNAS-SCALE-(?<v>\d+\.\d+(?:\.\d+)*)\.iso$'
        Track = { param($v) Get-IucTwoPart $v }
        Page = { param($m) 'https://www.truenas.com/download-truenas-scale/' }
        Feed = { param($Info)
            # The download site's front page lists every file of every train (TrueNAS-SCALE-Goldeye/25.10.8/...).
            $root = 'https://download.truenas.com/'
            $links = @(Get-IucLinks (Get-IucText $root))
            $isos = @($links | Where-Object { $_ -match '^/?(TrueNAS-[A-Za-z0-9-]+)/(\d+(?:\.\d+)+)/(TrueNAS-(?:SCALE-)?\2\.iso)$' } | ForEach-Object { $_.TrimStart('/') } | Select-Object -Unique)
            foreach ($p in $isos) {
                $m = [regex]::Match($p, '^(.+?)/(\d+(?:\.\d+)+)/(.+)$')
                if ($m.Groups[1].Value -match '(?i)beta|rc|nightly|master') { continue }
                $v = $m.Groups[2].Value
                if ((Compare-IucVersion $v $Info.Version) -le 0) { continue }
                New-IucOffer -Name $m.Groups[3].Value -Url "$root$p" -Version $v -Note 'sha256 at download'
            }
        }
        HashUrl = { param($Offer) $Offer.Url + '.sha256' }
    }
    @{  Id = 'xigmanas'; Label = { param($m) 'XigmaNAS ' + $m.Groups['v'].Value }
        Match = '^XigmaNAS-x64-LiveCD-(?<v>\d+(?:\.\d+)+)\.iso$'
        Page = { param($m) 'https://sourceforge.net/projects/xigmanas/files/' }
        Feed = { param($Info) Get-IucSourceForge 'xigmanas' '' '(?i)nightly' }
    }
    @{  Id = 'unraid'; Label = { param($m) 'Unraid ' + $m.Groups['v'].Value }
        Match = '^unRAIDServer-(?<v>\d+\.\d+\.\d+)-x86_64\.zip$'
        Page = { param($m) 'https://unraid.net/download' }
        Feed = { param($Info)
            $t = Get-IucText 'https://releases.unraid.net/usb-creator'
            foreach ($u in @([regex]::Matches([string]$t, 'https://releases\.unraid\.net/dl/stable/[^"?]+\.zip') | ForEach-Object { $_.Value } | Select-Object -Unique)) {
                $h = [regex]::Match($u, '/([0-9a-f]{64})/').Groups[1].Value
                New-IucOffer -Name (Split-Path -Leaf $u) -Url $u -Hash $h
            }
        }
    }
    @{  Id = 'xcpng'; Label = { param($m) 'XCP-ng ' + $m.Groups['v'].Value }
        Match = '^xcp-ng-(?<v>\d+\.\d+\.\d+(?:-\d{8})?)\.iso$'
        Track = { param($v) Get-IucTwoPart $v }
        Page = { param($m) 'https://xcp-ng.org/#easy-to-install' }
        Feed = { param($Info)
            $root = 'https://updates.xcp-ng.org/isos/'
            foreach ($v in @(Get-IucSubdirs $root '^\d+\.\d+$' | Where-Object { (Compare-IucVersion $_ $Info.Track) -ge 0 })) { Get-IucOffersFromSums "$root$v/" 'SHA256SUMS' }
        }
    }
    @{  Id = 'vmtools'; Label = { param($m) 'VMware Tools for Windows ' + $m.Groups['v'].Value }
        Match = '^VMware-tools-windows-(?<v>\d+\.\d+\.\d+-\d+)\.iso$'
        Page = { param($m) 'https://packages.vmware.com/tools/releases/' }
        Feed = { param($Info)
            $root = 'https://packages.vmware.com/tools/releases/'
            foreach ($v in @(Get-IucSubdirs $root '^\d+\.\d+\.\d+$' | Select-Object -Last 2)) {
                $dir = "$root$v/windows/"
                Get-IucLinks (Get-IucText $dir) | ForEach-Object { Split-Path -Leaf $_ } | Where-Object { $_ -match '^VMware-tools-windows-[\d.-]+\.iso$' } | Select-Object -Unique |
                    ForEach-Object { New-IucOffer -Name $_ -Url "$dir$_" -Note 'VMware publishes a signature, not a plain checksum, so this one is not checksum checked.' }
            }
        }
    }
    @{  Id = 'daphile'; Label = { param($m) 'Daphile ' + $m.Groups['v'].Value }
        Match = '^daphile-(?<v>\d+\.\d+)-x86_64\.iso$'
        Page = { param($m) 'https://www.daphile.com/' }
        Feed = { param($Info)
            $t = [string](Get-IucText 'https://www.daphile.com/')
            foreach ($m in @([regex]::Matches($t, 'href="(/firmware/stable/(daphile-[\d.]+-x86_64\.iso))"'))) {
                New-IucOffer -Name $m.Groups[2].Value -Url ('https://www.daphile.com' + $m.Groups[1].Value) -Note 'Daphile publishes no checksum file, so this one is not checksum checked.'
            }
        }
    }
    @{  Id = 'windows'; Label = { param($m) "Windows $($m.Groups['p'].Value) $($m.Groups['rel'].Value) (build $($m.Groups['v'].Value))" }
        Match = '^Windows[ _](?<p>10|11)[ _](?<rel>\d\dH\d)[ _](?<v>\d{5}\.\d+)\.iso$'
        Track = { param($v) Get-IucMajor $v }
        Windows = $true
        Page = { param($m) 'https://uupdump.net/' }
        Feed = { param($Info)
            $p = $Info.Match.Groups['p'].Value; $rel = $Info.Match.Groups['rel'].Value
            $t = Get-IucText "https://api.uupdump.net/listid.php?search=Windows%20$p&sortByDate=1"
            if (-not $t) { return }
            $builds = @(($t | ConvertFrom-Json).response.builds.PSObject.Properties | ForEach-Object { $_.Value } | Where-Object { $_.arch -eq 'amd64' })
            foreach ($b in $builds) {
                $title = [string]$b.title
                if ($title -match '(?i)insider|\.net|oobe|dynamic|server|hotpatch|checkpoint') { continue }
                $isUpdate = $title -match "(?i)^(preview |cumulative |security )?update for windows $p\b"
                $isVersion = $title -match "(?i)^windows $p, version (\d\dH\d)"
                if (-not ($isUpdate -or $isVersion)) { continue }
                $newRel = $rel
                if ($title -match '(?i)version (\d\dH\d)') { $newRel = $Matches[1].ToUpper() }
                $offer = New-IucOffer -Name $title -Url $b.uuid -Version ([string]$b.build) -Kind 'uup' -Page "https://uupdump.net/selectlang.php?id=$($b.uuid)" -Note $title
                $offer.NewName = ($Info.Name.Substring(0, $Info.VIndex) -replace '(?i)\d\dH\d(?=[ _]$)', $newRel) + [string]$b.build + $Info.Name.Substring($Info.VIndex + $Info.Version.Length)
                # A newer Windows version (26H2 after 25H2) is only news when it's a newer release name.
                $offer | Add-Member -NotePropertyName Release -NotePropertyValue $newRel
                $offer
            }
        }
    }
)

# Images the app knows but can't check: said so in the list rather than "not known".
$script:IucNotCheckable = @(
    @{ Match = '(?i)^VMware-VMvisor-Installer'; Why = 'Broadcom only lets you download ESXi after signing in, so it can''t be checked.' }
    @{ Match = '(?i)^SW_DVD9_Win_Server|^Win_Server|Windows Server|^SW_DVD\d'; Why = 'Volume-licence Windows Server images come from Microsoft''s licensing site, so they can''t be checked.' }
    @{ Match = '(?i)office'; Why = 'Office images can''t be checked for newer versions.' }
    @{ Match = '(?i)^Windows (7|XP|Vista|8)'; Why = 'This Windows is no longer updated.' }
    @{ Match = '(?i)ADK|AIK|WinPe'; Why = 'The Windows ADK comes as an installer from Microsoft, so this image can''t be checked.' }
)

# ---------------------------------------------------------------------------
#  Matching the user's file with what the project offers
# ---------------------------------------------------------------------------
function Get-IucInfo {
    <# What a file is, or $null when it isn't a kind the app knows. #>
    param([Parameter(Mandatory)][string]$Name, [datetime]$Modified = [datetime]::MinValue)
    foreach ($f in $script:IucFamilies) {
        $m = [regex]::Match($Name, $f.Match, 'IgnoreCase')
        if (-not $m.Success) { continue }
        $vg = $m.Groups['v']
        $ver = $vg.Value
        if ($f.FromDate) { $ver = $Modified.ToString('yyyyMMdd') }
        $info = [pscustomobject]@{
            Family = $f.Id; Def = $f; Name = $Name; Match = $m
            Version = $ver; VIndex = $vg.Index; FromDate = [bool]$f.FromDate
            Track = $(if ($f.Track) { [string](& $f.Track $vg.Value) } else { '' })
            Label = [string](& $f.Label $m)
            Shape = $null
        }
        # The user's name with the version left open: offers must have this shape to count.
        # The version part uses the family's own version pattern, so "26.10-beta" or "8.2-rc1" never count.
        $pat = '^' + [regex]::Escape($Name.Substring(0, $vg.Index)) + '(?<v>' + (Get-IucGroupPattern $f.Match 'v') + ')' + [regex]::Escape($Name.Substring($vg.Index + $vg.Length)) + '$'
        if ($f.AnyCodename) { $pat = $pat -replace '\\\.' + [regex]::Escape($m.Groups['c'].Value) + '\\\.iso\$$', '\.[a-z]+\.iso$' }
        $info.Shape = $pat
        return $info
    }
    return $null
}

function Get-IucGroupPattern {
    <# The pattern inside a named group of a regex: "\d+\.\d+" from "...(?<v>\d+\.\d+)...". #>
    param([string]$Regex, [string]$Group)
    $start = $Regex.IndexOf("(?<$Group>")
    if ($start -lt 0) { return '.+?' }
    $i = $start + $Group.Length + 4; $depth = 1; $from = $i
    while ($i -lt $Regex.Length -and $depth -gt 0) {
        $c = $Regex[$i]
        if ($c -eq '\') { $i += 2; continue }
        if ($c -eq '(') { $depth++ } elseif ($c -eq ')') { $depth-- }
        $i++
    }
    return $Regex.Substring($from, $i - 1 - $from)
}

function Get-IucNotCheckable([string]$Name) {
    foreach ($n in $script:IucNotCheckable) { if ($Name -match $n.Match) { return $n.Why } }
    return ''
}

function Get-IucSwapped {
    <# The user's file name with a new version in place of the old (their naming kept). #>
    param($Info, [string]$NewVersion)
    if ($Info.FromDate) { return $Info.Name }
    return $Info.Name.Substring(0, $Info.VIndex) + $NewVersion + $Info.Name.Substring($Info.VIndex + $Info.Match.Groups['v'].Length)
}

function Find-IucUpdate {
    <# Looks one file up. Returns State (Newer, Current, Unknown, Error), Point (a newer release in the same
       series) and NewTrack (a newer series, such as 26.10 after 26.04), Newest and a Note. #>
    param([Parameter(Mandatory)][string]$Name, [datetime]$Modified = [datetime]::MinValue)
    $info = Get-IucInfo -Name $Name -Modified $Modified
    if (-not $info) {
        $why = Get-IucNotCheckable $Name
        return [pscustomobject]@{ State = 'Unknown'; Label = ''; Version = ''; Track = ''; Point = $null; NewTrack = $null; Newest = ''; Note = $(if ($why) { $why } else { 'Not a download this app knows, so it isn''t checked.' }); Page = '' }
    }
    $res = [pscustomobject]@{ State = 'Current'; Label = $info.Label; Version = $info.Version; Track = $info.Track; Point = $null; NewTrack = $null; Newest = ''; Note = ''; Page = [string](& $info.Def.Page $info.Match) }
    $offers = @()
    try { $offers = @(& $info.Def.Feed $info | Where-Object { $_ }) }
    catch { $res.State = 'Error'; $res.Note = "The release list couldn't be read: $($_.Exception.Message)"; return $res }
    $eol = @($offers | Where-Object { $_.Kind -eq 'eol' })[0]
    $offers = @($offers | Where-Object { $_.Kind -ne 'eol' })
    if (-not $offers.Count) {
        $res.State = 'Error'
        $res.Note = 'No answer from the project''s release list (it may be down, or it has moved). Try again later.'
        if ($eol) { $res.State = 'Current'; $res.Note = $eol.Note }
        return $res
    }
    $mine = @()
    foreach ($o in $offers) {
        if (-not $o.Version) {
            $m = [regex]::Match($o.Name, $info.Shape, 'IgnoreCase')
            if (-not $m.Success) { continue }
            $o.Version = $m.Groups['v'].Value
            if ($o.Version -notmatch '^\d') { continue }      # "26.10-beta" and the like
        }
        if ($info.Def.Track) { $o.Track = [string](& $info.Def.Track $o.Version) }
        if (-not $o.NewName) { $o.NewName = Get-IucSwapped $info $o.Version }
        $mine += $o
    }
    if (-not $mine.Count) {
        $res.Note = 'The project doesn''t offer this kind of file any more (or names it differently now).'
        if ($eol) { $res.Note = $eol.Note }
        return $res
    }
    # Newest first; for the same version, the one named most like the user's file first (same Rescuezilla code name, say).
    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($o in $mine) {
        $i = $list.Count
        while ($i -gt 0) {
            $c = Compare-IucVersion $list[$i - 1].Version $o.Version
            if ($c -gt 0 -or ($c -eq 0 -and -not ($o.NewName -eq $o.Name -and $list[$i - 1].NewName -ne $list[$i - 1].Name))) { break }
            $i--
        }
        $list.Insert($i, $o)
    }
    $sorted = $list.ToArray()
    $res.Newest = $sorted[0].Version
    $newer = @($sorted | Where-Object { (Compare-IucVersion $_.Version $info.Version) -gt 0 })
    if ($info.Def.Windows) {
        # Windows: a newer build of the same version, and a newer version (a later release name such as 26H2).
        $rel = $info.Match.Groups['rel'].Value
        $res.Point = @($newer | Where-Object { $_.Track -eq $info.Track })[0]
        $res.NewTrack = @($newer | Where-Object { $_.Track -ne $info.Track -and (Compare-IucVersion $_.Release $rel) -gt 0 })[0]
        $same = @($sorted | Where-Object { $_.Track -eq $info.Track })[0]
        $res.Newest = if ($res.Point) { $res.Point.Version } elseif ($same) { $same.Version } else { $info.Version }
    } elseif ($info.Def.Track) {
        $res.Point = @($newer | Where-Object { $_.Track -eq $info.Track })[0]
        $res.NewTrack = @($newer | Where-Object { (Compare-IucVersion $_.Track $info.Track) -gt 0 })[0]
    } else {
        $res.Point = $newer[0]
    }
    if ($res.Point -or $res.NewTrack) { $res.State = 'Newer' }
    if ($eol -and -not $res.Point) { $res.Note = $eol.Note }
    return $res
}

function Get-IucHashFor {
    <# The checksum for an offer that doesn't carry one but has it in a file beside it (Manjaro). #>
    param($Offer, [string]$Family)
    if ($Offer.Hash) { return $Offer }
    $def = @($script:IucFamilies | Where-Object { $_.Id -eq $Family })[0]
    if ($def -and $def.HashUrl) {
        $t = Get-IucText (& $def.HashUrl $Offer) -NoCache
        $h = [regex]::Match([string]$t, '\b[0-9a-fA-F]{64}\b').Value
        if ($h) { $Offer.Hash = $h.ToLowerInvariant(); $Offer.Algo = 'SHA256'; $Offer.Note = '' }
    }
    return $Offer
}

function Test-IucFolderMixup {
    <# A file that seems to be in the wrong folder: an Ubuntu flavour in another flavour's folder, or a
       version in another version's folder ("Ubuntu Mate\26.04" holding Ubuntu Budgie). '' when it looks right. #>
    param([Parameter(Mandatory)][string]$Path, $Info)
    if (-not $Info) { return '' }
    $parent = Split-Path -Parent $Path
    $leaf = Split-Path -Leaf $parent
    if ($Info.Track -and $leaf -match '^\d+(\.\d+)?$' -and $leaf -ne $Info.Track -and $Info.Family -ne 'windows') {
        return "It's $($Info.Label), but it's in a folder called $leaf."
    }
    if ($Info.Family -eq 'ubuntu') {
        $mine = ($Info.Match.Groups['f'].Value.ToLowerInvariant() -replace '[^a-z]', '')
        $keys = @($script:IucUbuntuNames.Keys | ForEach-Object { $_ -replace '[^a-z]', '' })
        $dir = $parent
        for ($i = 0; $i -lt 4 -and $dir; $i++) {
            $n = ((Split-Path -Leaf $dir).ToLowerInvariant() -replace '[^a-z]', '') -replace 'remix$', ''
            if ($n -eq $mine) { return '' }
            if ($keys -contains $n -and $n -ne 'ubuntu') { return "It's $($Info.Label), but it's in the $(Split-Path -Leaf $dir) folder." }
            $dir = Split-Path -Parent $dir
        }
    }
    return ''
}

# ---------------------------------------------------------------------------
#  Downloading, with the checksum checked as the file comes in
# ---------------------------------------------------------------------------
function New-IucHasher([string]$Algo) {
    switch ($Algo) {
        'MD5' { return [Security.Cryptography.MD5]::Create() }
        'SHA1' { return [Security.Cryptography.SHA1]::Create() }
        'SHA512' { return [Security.Cryptography.SHA512]::Create() }
        'SHA256' { return [Security.Cryptography.SHA256]::Create() }
        default { return $null }
    }
}

function Save-IucDownload {
    <# Downloads Url to Target. It goes to "<Target>.part" first (a stopped download carries on from
       where it got to next time), the checksum is worked out on the way, and only a file whose checksum
       matches is given its real name. $Sync (a synchronised hashtable) gets Done, Total and Stage, and
       Stop = $true stops it. Returns Ok and a Message. #>
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Target, [string]$Hash = '', [string]$Algo = '', [hashtable]$Sync = @{})
    $part = "$Target.part"
    $hasher = New-IucHasher $Algo
    $buf = New-Object byte[] (1MB)
    $have = 0L
    try {
        if (Test-Path -LiteralPath $part) {
            $have = (Get-Item -LiteralPath $part).Length
            if ($hasher -and $have -gt 0) {
                # Carry on: the checksum has to include what's already here.
                $Sync.Stage = 'Checking the part already downloaded...'
                $fs = [IO.File]::OpenRead($part)
                try { while (($n = $fs.Read($buf, 0, $buf.Length)) -gt 0) { [void]$hasher.TransformBlock($buf, 0, $n, $null, 0); if ($Sync.Stop) { return [pscustomobject]@{ Ok = $false; Stopped = $true; Message = 'Stopped.' } } } }
                finally { $fs.Dispose() }
            }
        }
        $Sync.Stage = 'Downloading'
        $res = Get-IucResponse $Url -From $have -TimeoutMs 120000
        $code = [int]$res.StatusCode
        if ($have -gt 0 -and $code -ne 206) {
            # The server won't carry on part-way: start again.
            $have = 0L; if ($hasher) { $hasher.Dispose(); $hasher = New-IucHasher $Algo }
        }
        $total = $res.ContentLength; if ($total -gt 0) { $total += $have } else { $total = 0 }
        $Sync.Total = $total; $Sync.Done = $have
        $in = $res.GetResponseStream()
        $out = New-Object IO.FileStream ($part, $(if ($have -gt 0) { [IO.FileMode]::Append } else { [IO.FileMode]::Create }), [IO.FileAccess]::Write, [IO.FileShare]::Read)
        try {
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                if ($hasher) { [void]$hasher.TransformBlock($buf, 0, $n, $null, 0) }
                $have += $n; $Sync.Done = $have
                if ($Sync.Stop) { return [pscustomobject]@{ Ok = $false; Stopped = $true; Message = 'Stopped. The part downloaded so far is kept, and the next download carries on from there.' } }
            }
        } finally { $out.Dispose(); $in.Dispose(); $res.Close() }
        if ($total -gt 0 -and $have -lt $total) { return [pscustomobject]@{ Ok = $false; Stopped = $false; Message = "The download stopped early ($have of $total bytes). Try again: it carries on from there." } }
        $msg = ''
        if ($hasher) {
            $Sync.Stage = 'Checking the checksum...'
            [void]$hasher.TransformFinalBlock($buf, 0, 0)
            $got = (-join ($hasher.Hash | ForEach-Object { $_.ToString('x2') }))
            if ($got -ne $Hash.ToLowerInvariant()) {
                Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
                return [pscustomobject]@{ Ok = $false; Stopped = $false; Message = "The checksum didn't match, so the download was thrown away. ($Algo expected $Hash, got $got.) Try again later." }
            }
            $msg = "$Algo checksum matches."
        } else { $msg = 'No checksum was published for this file, so it was not checked.' }
        if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Force }
        Move-Item -LiteralPath $part -Destination $Target
        return [pscustomobject]@{ Ok = $true; Stopped = $false; Message = $msg }
    } catch {
        return [pscustomobject]@{ Ok = $false; Stopped = $false; Message = "The download didn't finish: $($_.Exception.Message) Try again: it carries on from where it got to." }
    } finally { if ($hasher) { $hasher.Dispose() } }
}

# ---------------------------------------------------------------------------
#  Windows: UUP dump makes an up-to-date ISO from Microsoft's own update files
# ---------------------------------------------------------------------------
function Get-IucUupLanguages([string]$Id) {
    $t = Get-IucText "https://api.uupdump.net/listlangs.php?id=$Id" -NoCache
    if (-not $t) { return @() }
    $r = ($t | ConvertFrom-Json).response
    return @($r.langList | ForEach-Object { $n = $r.langFancyNames.$_; [pscustomobject]@{ Code = $_; Name = $(if ($n) { "$n ($_)" } else { $_ }) } } | Sort-Object Name)
}

function Get-IucUupEditions([string]$Id, [string]$Lang) {
    $t = Get-IucText "https://api.uupdump.net/listeditions.php?id=$Id&lang=$Lang" -NoCache
    if (-not $t) { return @() }
    $r = ($t | ConvertFrom-Json).response
    return @($r.editionList | ForEach-Object { $n = $r.editionFancyNames.$_; [pscustomobject]@{ Code = $_; Name = $(if ($n) { $n } else { $_ }) } })
}

function New-IucUupPackage {
    <# Gets UUP dump's download-and-make-the-ISO package for one build into $Folder and unpacks it.
       Its ConvertConfig.ini is set to close the window when the ISO is made. Returns the folder. #>
    param([string]$Id, [string]$Lang, [string[]]$Editions, [string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder)) { New-Item -ItemType Directory -Path $Folder -Force | Out-Null }
    $zip = Join-Path $Folder 'uup-package.zip'
    $wc = New-Object Net.WebClient
    $wc.Headers['User-Agent'] = $script:IucUserAgent
    $form = New-Object Collections.Specialized.NameValueCollection
    $form.Add('autodl', '2'); $form.Add('updates', '1'); $form.Add('cleanup', '1')
    $url = "https://uupdump.net/get.php?id=$Id&pack=$Lang&edition=" + [Uri]::EscapeDataString(($Editions -join ';').ToLowerInvariant())
    try { [IO.File]::WriteAllBytes($zip, $wc.UploadValues($url, 'POST', $form)) } finally { $wc.Dispose() }
    $bytes = [IO.File]::ReadAllBytes($zip)
    if ($bytes.Length -lt 4 -or $bytes[0] -ne 0x50 -or $bytes[1] -ne 0x4B) { throw "UUP dump didn't send the package (it may be busy). Try again in a few minutes." }
    Expand-Archive -LiteralPath $zip -DestinationPath $Folder -Force
    Remove-Item -LiteralPath $zip -Force
    $ini = Join-Path $Folder 'ConvertConfig.ini'
    if (Test-Path -LiteralPath $ini) { (Get-Content -LiteralPath $ini) -replace '^AutoExit\s*=\s*0', 'AutoExit     =1' | Set-Content -LiteralPath $ini -Encoding ASCII }
    return $Folder
}

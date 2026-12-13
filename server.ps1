# Site TV France Pare-Brise – conçu et développé par Julien SIMONNET. © 2026 Julien SIMONNET – tous droits réservés
# Serveur HTTP local pour Windows PowerShell (aucune installation requise).
# V46.85 : écritures réservées au PC, requêtes en parallèle, instance unique, lecture de fichiers en flux,
#          proxy RSS filtré (adresses publiques seulement, délais, taille limitée), compression, journaux.
param([switch]$NoBrowser)
$ErrorActionPreference = "Stop"
$Sys  = [System.IO.Path]::GetFullPath($PSScriptRoot)
$Root = [System.IO.Path]::GetFullPath((Join-Path $Sys ".."))
$DataDir = Join-Path $Sys 'donnees'
try { if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null } } catch {}
$Version = 'V46.85'
try { $vf = Join-Path $Sys 'VERSION'; if (Test-Path -LiteralPath $vf -PathType Leaf) { $Version = ([IO.File]::ReadAllText($vf)).Trim() } } catch {}

function Write-Log([string]$Message, [string]$File = 'serveur.log') {
    try {
        $p = Join-Path $DataDir $File
        if ((Test-Path -LiteralPath $p -PathType Leaf) -and ((Get-Item -LiteralPath $p).Length -gt 524288)) {
            Move-Item -LiteralPath $p -Destination ($p + '.old') -Force
        }
        [IO.File]::AppendAllText($p, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $Message + "`r`n"))
    } catch {}
}

# --- Instance unique : un second lancement ne démarre pas un second serveur (qui prendrait un autre port) ---
$mutex = $null; $createdNew = $false
try { $mutex = New-Object System.Threading.Mutex($true, 'Global\FPB_TV_Serveur', [ref]$createdNew) }
catch [System.UnauthorizedAccessException] { $createdNew = $false }
catch { $createdNew = $true }
if (-not $createdNew) {
    $p0 = 0; try { $p0 = [int](([IO.File]::ReadAllText((Join-Path $DataDir 'port.txt'))).Trim()) } catch {}
    Write-Host "Le serveur de l'ecran TV est deja en marche$(if ($p0 -gt 0) { ' (port ' + $p0 + ')' })." -ForegroundColor Yellow
    if ((-not $NoBrowser) -and ($p0 -gt 0)) { try { Start-Process "http://127.0.0.1:$p0/" } catch {} }
    Start-Sleep -Seconds 2
    exit 0
}

$AllowedFolders = @("Fonds d’écran", "Images bas droite", "Images bas gauche", "Diaporama", "Logos FPB", "Calques thématiques", "Animations", "Images cadre libre")
# Migration : anciens noms de dossiers -> noms affichés sur le site (conserve les images existantes)
$FolderRenames = [ordered]@{ "slide show" = "Diaporama"; "image bas gauche" = "Images bas gauche"; "image bas droite" = "Images bas droite"; "image cadre libre" = "Images cadre libre"; "calques thematiques" = "Calques thématiques"; "animations" = "Animations"; "wallpaper" = "Fonds d’écran"; "logos" = "Logos FPB" }
$ImgRoot = Join-Path $Root "images"
if (Test-Path -LiteralPath $ImgRoot) {
    foreach ($oldName in $FolderRenames.Keys) {
        try {
            $newName = $FolderRenames[$oldName]
            $old = Get-ChildItem -LiteralPath $ImgRoot -Directory | Where-Object { $_.Name -ceq $oldName } | Select-Object -First 1
            if ($null -eq $old) { continue }
            $newPath = Join-Path $ImgRoot $newName
            if ($oldName -ieq $newName -or -not (Test-Path -LiteralPath $newPath)) {
                $tmpName = $newName + ".migration"
                Rename-Item -LiteralPath $old.FullName -NewName $tmpName
                Rename-Item -LiteralPath (Join-Path $ImgRoot $tmpName) -NewName $newName
            } else {
                Get-ChildItem -LiteralPath $old.FullName | ForEach-Object { if (-not (Test-Path -LiteralPath (Join-Path $newPath $_.Name))) { Move-Item -LiteralPath $_.FullName -Destination $newPath } }
                if (-not (Get-ChildItem -LiteralPath $old.FullName)) { Remove-Item -LiteralPath $old.FullName }
            }
        } catch { }
    }
}
foreach ($f in $AllowedFolders) { $d = Join-Path $ImgRoot $f; if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

# Extensions acceptées au dépôt de fichiers (médias et documents ; pas de .js/.css/.json/.html)
$ImageExtensions = @(".jpg", ".jpeg", ".jfif", ".png", ".webp", ".gif", ".bmp", ".avif", ".svg", ".ico", ".mp4", ".webm", ".ogv", ".ogg", ".m4v", ".pdf", ".txt", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx")

# --- Ouverture du port (8765, sinon le premier libre jusqu'à 8794) ---
$Port = 8765; $Listener = $null; $Started = $false
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    $candidate = 8765 + $attempt
    $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $candidate)
    try { $probe.Start(); $Listener = $probe; $Port = $candidate; $Started = $true; break }
    catch { try { $probe.Stop() } catch {} }
}
if (-not $Started) {
    Write-Host "Erreur : aucun port disponible entre 8765 et 8794." -ForegroundColor Red
    Write-Host "Fermez une ancienne instance du site ou liberez un port, puis reessayez."
    Write-Log "Aucun port disponible"
    exit 1
}
if ($Port -ne 8765) { Write-Log "ATTENTION : le port 8765 est occupe par un autre programme, utilisation du port $Port (adresse de la TV a mettre a jour)." }

# --- Adresses du PC sur le reseau local ---
$lanAddresses = @()
try {
    $lanAddresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.AddressState -eq 'Preferred' } |
        Select-Object -ExpandProperty IPAddress -Unique)
} catch {
    try {
        $lanAddresses = @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) |
            Where-Object { $_.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $_.IPAddressToString -notlike '127.*' } |
            ForEach-Object { $_.IPAddressToString })
    } catch {}
}
try { [IO.File]::WriteAllText((Join-Path $DataDir 'port.txt'), [string]$Port) } catch {}

# Démarrage automatique : si l'utilisateur l'a activé, on remet à jour le chemin enregistré (dossier déplacé).
# (L'activation par défaut est proposée une seule fois par la fenêtre du lanceur, avec accord de l'utilisateur.)
try {
    $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; $rn = 'FPB TV - serveur local'
    $cur = (Get-ItemProperty -Path $rk -Name $rn -ErrorAction SilentlyContinue).$rn
    if ($cur) {
        $want = 'powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + (Join-Path $Sys 'server.ps1') + '" -NoBrowser'
        if ($cur -ne $want) { Set-ItemProperty -Path $rk -Name $rn -Value $want; Write-Log "Chemin du demarrage automatique mis a jour." }
    }
} catch {}

# --- Etat partagé entre les requêtes (fils d'exécution parallèles) ---
$Ctx = [hashtable]::Synchronized(@{
    Sys = $Sys; Root = $Root; Port = $Port; Version = $Version; Lan = @($lanAddresses); DataDir = $DataDir
    BackupDir = (Join-Path $DataDir 'sauvegardes')
    AllowedFolders = $AllowedFolders; ImageExtensions = $ImageExtensions
    TvClients = [hashtable]::Synchronized(@{})
    RssCache = [hashtable]::Synchronized(@{})
    Flags = [hashtable]::Synchronized(@{ Stop = $false; TvSeen = $false; BackupBusy = $false })
    StateLock = (New-Object object)
})
# Cache RSS conservé sur disque : les titres restent affichés si Internet est coupé au démarrage
try {
    $rc = Join-Path $DataDir 'rss-cache.json'
    if (Test-Path -LiteralPath $rc -PathType Leaf) {
        $o = [IO.File]::ReadAllText($rc) | ConvertFrom-Json
        foreach ($pr in $o.PSObject.Properties) { $Ctx.RssCache[$pr.Name] = @{ t = [DateTime]::Parse($pr.Value.t); titles = @($pr.Value.titles) } }
    }
} catch {}

# =====================================================================================
#  Traitement d'UNE requête (exécuté dans un fil parallèle du pool)
# =====================================================================================
$HandlerScript = {
param($Client, $Ctx)
$ErrorActionPreference = "Stop"
$Sys = $Ctx.Sys; $Root = $Ctx.Root; $Port = $Ctx.Port; $DataDir = $Ctx.DataDir; $BackupDir = $Ctx.BackupDir
$AllowedFolders = $Ctx.AllowedFolders; $ImageExtensions = $Ctx.ImageExtensions
$Req = @{ Gzip = $false; Head = $false }

function Write-Log([string]$Message, [string]$File = 'serveur.log') {
    try {
        $p = Join-Path $DataDir $File
        if ((Test-Path -LiteralPath $p -PathType Leaf) -and ((Get-Item -LiteralPath $p).Length -gt 524288)) { Move-Item -LiteralPath $p -Destination ($p + '.old') -Force }
        [IO.File]::AppendAllText($p, ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $Message + "`r`n"))
    } catch {}
}
function Get-Reason([int]$s) {
    switch ($s) { 200 { 'OK' } 204 { 'No Content' } 206 { 'Partial Content' } 304 { 'Not Modified' } 400 { 'Bad Request' } 403 { 'Forbidden' } 404 { 'Not Found' } 405 { 'Method Not Allowed' } 409 { 'Conflict' } 413 { 'Payload Too Large' } 416 { 'Range Not Satisfiable' } 500 { 'Internal Server Error' } 502 { 'Bad Gateway' } default { 'OK' } }
}
function Send-Head($Stream, [int]$Status, [string]$Type, [long]$Len, [string]$Extra = "", [string]$Cache = "no-store") {
    $head = "HTTP/1.1 $Status $(Get-Reason $Status)`r`nContent-Type: $Type`r`nContent-Length: $Len`r`nCache-Control: $Cache`r`nAccept-Ranges: bytes`r`nX-Content-Type-Options: nosniff`r`nReferrer-Policy: no-referrer`r`n$($Extra)Connection: close`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
    $Stream.Write($hb, 0, $hb.Length)
}
function Send-Response($Stream, [int]$Status, [string]$Type, [byte[]]$Bytes, [string]$Extra = "", [string]$Cache = "no-store") {
    if ($Req.Gzip -and ($Status -eq 200) -and ($Bytes.Length -gt 1024) -and ($Type -match '^(text/|application/json|application/javascript)')) {
        $ms = New-Object System.IO.MemoryStream
        $gz = New-Object System.IO.Compression.GZipStream($ms, [System.IO.Compression.CompressionLevel]::Fastest, $true)
        $gz.Write($Bytes, 0, $Bytes.Length); $gz.Dispose()
        $Bytes = $ms.ToArray(); $Extra += "Content-Encoding: gzip`r`nVary: Accept-Encoding`r`n"
    }
    Send-Head $Stream $Status $Type $Bytes.Length $Extra $Cache
    if ((-not $Req.Head) -and ($Bytes.Length -gt 0)) { $Stream.Write($Bytes, 0, $Bytes.Length) }
}
function Send-Text($Stream, [int]$Status, [string]$Message) { Send-Response $Stream $Status "text/plain; charset=utf-8" ([System.Text.Encoding]::UTF8.GetBytes($Message)) }
function Send-Json($Stream, [int]$Status, $Obj) {
    $json = ConvertTo-Json -InputObject $Obj -Compress -Depth 6
    Send-Response $Stream $Status 'application/json; charset=utf-8' ([System.Text.Encoding]::UTF8.GetBytes($json))
}
function Send-FileBytes($Stream, [string]$Path, [long]$Start, [long]$Len) {
    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    try {
        [void]$fs.Seek($Start, [System.IO.SeekOrigin]::Begin)
        $buf = New-Object byte[] 65536; $rem = $Len
        while ($rem -gt 0) {
            $n = $fs.Read($buf, 0, [int][Math]::Min([long]$buf.Length, $rem))
            if ($n -le 0) { break }
            $Stream.Write($buf, 0, $n); $rem -= $n
        }
    } finally { $fs.Dispose() }
}
function Read-HttpLine($Stream) {
    $bytes = New-Object 'System.Collections.Generic.List[byte]'
    while ($true) {
        $b = $Stream.ReadByte()
        if ($b -lt 0) { if ($bytes.Count -eq 0) { return $null }; break }
        if ($b -eq 10) { break }
        if ($b -ne 13) { $bytes.Add([byte]$b) }
        if ($bytes.Count -gt 16384) { throw 'En-tete HTTP trop long.' }
    }
    return [System.Text.Encoding]::ASCII.GetString($bytes.ToArray())
}
function Get-QueryValue([string]$Query, [string]$Key) {
    foreach ($pair in $Query.TrimStart([char]63).Split([char]38)) {
        $kv = $pair.Split("=", 2)
        if (($kv.Length -eq 2) -and ([Uri]::UnescapeDataString($kv[0].Replace('+', ' ')) -eq $Key)) { return [Uri]::UnescapeDataString($kv[1].Replace('+', ' ')) }
    }
    return ""
}
function Test-NameOk([string]$n) {
    if ([string]::IsNullOrWhiteSpace($n) -or ($n.Length -gt 180)) { return $false }
    if ($n -match '[\\/:*?"<>|\x00-\x1f]') { return $false }
    if (($n -match '^\.') -or ($n -match '[. ]$')) { return $false }
    if ($n -match '^(?i:con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$') { return $false }
    return $true
}
function Test-FolderAllowed([string]$f) {
    if ([string]::IsNullOrWhiteSpace($f)) { return $false }
    if ($AllowedFolders -contains $f) { return $true }
    $parts = $f -split '/'
    if (($parts.Count -eq 2) -and (@('Images cadre libre', 'Diaporama', 'Calques thématiques', 'Animations') -contains $parts[0]) -and ($parts[1].Length -le 80) -and (Test-NameOk $parts[1])) { return $true }
    return $false
}
function Get-Base([string]$v, [string]$def) { if (@('Diaporama', 'Calques thématiques', 'Animations') -contains $v) { return $v } else { return $def } }

# --- Proxy RSS : adresses publiques uniquement, délais courts, taille limitée, DTD ignorées ---
function Test-PublicIp($a) {
    if ([System.Net.IPAddress]::IsLoopback($a)) { return $false }
    $b = $a.GetAddressBytes()
    if ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
        $mapped = $true; for ($i = 0; $i -lt 10; $i++) { if ($b[$i] -ne 0) { $mapped = $false } }
        if ($mapped -and ($b[10] -eq 255) -and ($b[11] -eq 255)) { $b = $b[12..15] }
        else { if (($b[0] -band 0xFE) -eq 0xFC) { return $false }; if (($b[0] -eq 0xFE) -and (($b[1] -band 0xC0) -eq 0x80)) { return $false }; if ($a.Equals([System.Net.IPAddress]::IPv6Any)) { return $false }; return $true }
    }
    if (($b[0] -eq 0) -or ($b[0] -eq 10) -or ($b[0] -eq 127)) { return $false }
    if (($b[0] -eq 169) -and ($b[1] -eq 254)) { return $false }
    if (($b[0] -eq 172) -and ($b[1] -ge 16) -and ($b[1] -le 31)) { return $false }
    if (($b[0] -eq 192) -and ($b[1] -eq 168)) { return $false }
    if (($b[0] -eq 100) -and ($b[1] -ge 64) -and ($b[1] -le 127)) { return $false }
    if ($b[0] -ge 224) { return $false }
    return $true
}
function Test-PublicHost([string]$h) {
    try { $addrs = @([System.Net.Dns]::GetHostAddresses($h)) } catch { return $false }
    if ($addrs.Count -eq 0) { return $false }
    foreach ($a in $addrs) { if (-not (Test-PublicIp $a)) { return $false } }
    return $true
}
function Get-FeedBytes([string]$Url) {
    try { [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 } catch {}
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    for ($hop = 0; $hop -lt 4; $hop++) {
        if ($sw.Elapsed.TotalSeconds -gt 15) { throw 'delai depasse' }
        $u = [Uri]$Url
        if (@('http', 'https') -notcontains $u.Scheme) { throw 'adresse refusee' }
        if (-not (Test-PublicHost $u.DnsSafeHost)) { throw 'adresse refusee' }
        $rq = [System.Net.HttpWebRequest]::Create($u)
        $rq.Timeout = 7000; $rq.ReadWriteTimeout = 7000; $rq.AllowAutoRedirect = $false
        $rq.UserAgent = 'SiteTVFPB/2.0 local RSS reader'
        $rq.Accept = 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*'
        $rq.AutomaticDecompression = [System.Net.DecompressionMethods]'GZip,Deflate'
        $resp = $rq.GetResponse()
        try {
            $code = [int]$resp.StatusCode
            if (($code -ge 300) -and ($code -lt 400)) {
                $loc = $resp.Headers['Location']; if (-not $loc) { throw 'redirection invalide' }
                $Url = (New-Object System.Uri($u, $loc)).AbsoluteUri; continue
            }
            $st = $resp.GetResponseStream(); $ms = New-Object System.IO.MemoryStream; $buf = New-Object byte[] 16384
            while (($n = $st.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n); if ($ms.Length -gt 2097152) { throw 'flux trop volumineux' } }
            return ,($ms.ToArray())
        } finally { $resp.Close() }
    }
    throw 'trop de redirections'
}
function Get-FeedTitles([byte[]]$Bytes) {
    $set = New-Object System.Xml.XmlReaderSettings
    $set.DtdProcessing = [System.Xml.DtdProcessing]::Ignore; $set.XmlResolver = $null
    $xr = [System.Xml.XmlReader]::Create((New-Object System.IO.MemoryStream(, $Bytes)), $set)
    $xml = New-Object System.Xml.XmlDocument; $xml.XmlResolver = $null
    try { $xml.Load($xr) } finally { $xr.Close() }
    $titles = @()
    foreach ($node in $xml.SelectNodes("//*[local-name()='item']/*[local-name()='title'] | //*[local-name()='entry']/*[local-name()='title']")) {
        $t = ([System.Net.WebUtility]::HtmlDecode($node.InnerText) -replace '[\x00-\x1f]', ' ').Trim()
        if ($t.Length -gt 300) { $t = $t.Substring(0, 300) }
        if ($t) { $titles += $t }
        if ($titles.Count -ge 20) { break }
    }
    return , $titles
}

function Get-StateFile([string]$Query) {
    # Profil multi-TV : ?profil=agence1 -> etat-ecran.agence1.json (sans profil : etat-ecran.json)
    $pr = Get-QueryValue $Query 'profil'
    if ($pr -eq '') { return (Join-Path $DataDir 'etat-ecran.json') }
    if ($pr -notmatch '^[A-Za-z0-9_-]{1,30}$') { return $null }
    return (Join-Path $DataDir ('etat-ecran.' + $pr + '.json'))
}
function New-FullBackup([string]$Dest) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $za = [System.IO.Compression.ZipFile]::Open($Dest, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $already = @('.jpg', '.jpeg', '.png', '.webp', '.gif', '.avif', '.mp4', '.m4v', '.webm', '.ogv', '.pdf', '.docx', '.xlsx', '.pptx')
        $nb = 0
        foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -Filter 'etat-ecran*.json' -File)) {
            try { [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, ('donnees/' + $f.Name), [System.IO.Compression.CompressionLevel]::Optimal) } catch {}
        }
        $imgDir = Join-Path $Root 'images'
        if (Test-Path -LiteralPath $imgDir) {
            $pre = $imgDir.TrimEnd([char]92, [char]47) + [System.IO.Path]::DirectorySeparatorChar
            foreach ($f in @(Get-ChildItem -LiteralPath $imgDir -Recurse -File)) {
                if ($f.Name -like '*.part') { continue }
                $rel = $f.FullName.Substring($pre.Length).Replace([string][char]92, '/')
                $lvl = 'Optimal'; if ($already -contains $f.Extension.ToLowerInvariant()) { $lvl = 'NoCompression' }
                try { [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, ('images/' + $rel), [System.IO.Compression.CompressionLevel]$lvl); $nb++ } catch {}
            }
        }
        $me = $za.CreateEntry('manifest.json')
        $sw = New-Object System.IO.StreamWriter($me.Open(), (New-Object System.Text.UTF8Encoding($false)))
        $sw.Write((ConvertTo-Json -InputObject ([ordered]@{ app = 'fpb-tv'; version = [string]$Ctx.Version; date = (Get-Date).ToString('s'); images = $nb }) -Compress)); $sw.Dispose()
    } finally { $za.Dispose() }
}

function Test-JsonOk([string]$t) {
    # Analyseur sans limite de taille (ConvertFrom-Json de Windows PowerShell 5.1 echoue au-dela de ~2 Mo)
    $ser = $null
    try { Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop; $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $ser.MaxJsonLength = [int]::MaxValue; $ser.RecursionLimit = 200 } catch { $ser = $null }
    if ($ser) { try { if ($null -ne $ser.DeserializeObject($t)) { return $true } } catch {} }
    try { return ($null -ne ($t | ConvertFrom-Json)) } catch { return $false }
}

function Test-AdminRequest($Headers, $IsLoop) {
    # Ecritures et routes sensibles : uniquement depuis ce PC, avec un nom d'hote local et sans origine etrangere
    if (-not $IsLoop) { return $false }
    $h = [string]$Headers['host']
    if ($h -notmatch '^(127\.0\.0\.1|localhost|\[::1\])(:\d{1,5})?$') { return $false }
    $o = [string]$Headers['origin']
    if ($o) { if (($o -notmatch '^https?://([^/]+)$') -or ($Matches[1] -ne $h)) { return $false } }
    $sf = [string]$Headers['sec-fetch-site']
    if ($sf -and ($sf -ne 'same-origin') -and ($sf -ne 'none')) { return $false }
    return $true
}

function Invoke-Request($Client, $Stream) {
    $RequestLine = Read-HttpLine $Stream
    if ([string]::IsNullOrWhiteSpace($RequestLine)) { return }
    $headers = @{}; $count = 0
    while ($true) {
        $line = Read-HttpLine $Stream
        if (($null -eq $line) -or ($line -eq "")) { break }
        if (++$count -gt 100) { Send-Text $Stream 400 "Too many headers"; return }
        $ix = $line.IndexOf(":"); if ($ix -gt 0) { $headers[$line.Substring(0, $ix).Trim().ToLowerInvariant()] = $line.Substring($ix + 1).Trim() }
    }
    $parts = $RequestLine.Split(" ")
    if (($parts.Length -lt 2) -or ($parts[1].Length -gt 2048)) { Send-Text $Stream 400 "Bad request"; return }
    $method = $parts[0].ToUpperInvariant(); $rawTarget = $parts[1]
    if (@('GET', 'HEAD', 'POST', 'DELETE', 'OPTIONS') -notcontains $method) { Send-Text $Stream 405 "Request not supported"; return }
    if ($method -eq 'HEAD') { $Req.Head = $true }
    if (([string]$headers['accept-encoding']) -match 'gzip') { $Req.Gzip = $true }
    if ($method -eq 'OPTIONS') { Send-Response $Stream 204 'text/plain' ([byte[]]@()) "Allow: GET, HEAD, POST, DELETE`r`n"; return }
    try { $uri = [Uri]::new("http://localhost:$Port$rawTarget") } catch { Send-Text $Stream 400 "Bad request"; return }
    $path = [Uri]::UnescapeDataString($uri.AbsolutePath)
    $isLoop = $false; $remoteIp = ''
    try { $ra = ([System.Net.IPEndPoint]$Client.Client.RemoteEndPoint).Address; $remoteIp = $ra.ToString(); $isLoop = [System.Net.IPAddress]::IsLoopback($ra) } catch {}

    # Controle d'acces : tout ce qui ecrit ou pilote le PC est reserve au PC lui-meme (pas a la TV ni aux autres appareils du reseau)
    $readMethod = (@('GET', 'HEAD') -contains $method)
    $needAdmin = ((-not $readMethod) -and (@('/api/ping', '/api/log') -notcontains $path)) -or (@('/api/backups', '/api/backup-full', '/api/profiles', '/api/clients', '/api/firewall', '/api/setup-done', '/api/open', '/api/stop', '/api/autostart') -contains $path)
    if ($needAdmin -and (-not (Test-AdminRequest $headers $isLoop))) { Send-Text $Stream 403 "Acces reserve au PC qui heberge l'ecran"; return }

    $bodyBytes = [byte[]]@()
    if ($method -eq 'POST') {
        $length = 0L
        if ($headers.ContainsKey('content-length')) { if (-not [long]::TryParse([string]$headers['content-length'], [ref]$length) -or ($length -lt 0)) { Send-Text $Stream 400 "Bad length"; return } }
        $maxLen = 40000000L; if ($path -eq '/api/log') { $maxLen = 4096L } elseif ($path -eq '/api/ping') { $maxLen = 1024L }
        if ($length -gt $maxLen) { Send-Text $Stream 413 "Request too large"; return }
        if ($length -gt 0) {
            $bodyBytes = New-Object byte[] ([int]$length); $read = 0
            while ($read -lt $length) { $n = $Stream.Read($bodyBytes, $read, [int]($length - $read)); if ($n -le 0) { break }; $read += $n }
            if ($read -ne $length) { Send-Text $Stream 400 "Incomplete request body"; return }
        }
    }

    # ---------------------------------------------------------------- API
    if ($path -eq "/api/info") {
        $dd = $DataDir
        $fw = (Test-Path -LiteralPath (Join-Path $dd 'pare-feu-ok.txt') -PathType Leaf)
        $sd = (Test-Path -LiteralPath (Join-Path $dd 'bienvenue-ok.txt') -PathType Leaf)
        $rule = $false
        if (-not $fw) { try { & netsh.exe advfirewall firewall show rule name="FPB TV - serveur local" 2>$null | Out-Null; $rule = ($LASTEXITCODE -eq 0) } catch {} }
        Send-Json $Stream 200 ([ordered]@{ port = $Port; firewall = $fw; rule = $rule; tvSeen = [bool]$Ctx.Flags.TvSeen; setupDone = $sd; version = [string]$Ctx.Version }); return
    }
    if ($path -eq "/api/autostart") {
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; $runName = 'FPB TV - serveur local'
        if ($method -eq "POST") {
            try {
                try { [IO.File]::WriteAllText((Join-Path $DataDir 'demarrage-auto-choix.txt'), 'utilisateur') } catch {}
                if ((Get-QueryValue $uri.Query 'enable') -eq '1') {
                    $cmd = 'powershell.exe -NoLogo -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + (Join-Path $Sys 'server.ps1') + '" -NoBrowser'
                    New-ItemProperty -Path $runKey -Name $runName -Value $cmd -PropertyType String -Force | Out-Null
                } else { Remove-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue }
            } catch {}
        }
        $on = $false; try { $on = ($null -ne (Get-ItemProperty -Path $runKey -Name $runName -ErrorAction SilentlyContinue).$runName) } catch {}
        $task = $false; try { $task = ($null -ne (Get-ScheduledTask -TaskName 'FPB TV - serveur local' -ErrorAction SilentlyContinue)) } catch {}
        Send-Json $Stream 200 ([ordered]@{ enabled = $on; task = $task }); return
    }
    if (($path -eq "/api/firewall") -and ($method -eq "POST")) {
        try { Start-Process -FilePath (Join-Path $Sys 'Autoriser reseau.bat') -ArgumentList 'auto' -WorkingDirectory $Sys -WindowStyle Hidden } catch {}
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/setup-done") -and ($method -eq "POST")) {
        try { [IO.File]::WriteAllText((Join-Path $DataDir 'bienvenue-ok.txt'), 'ok') } catch {}
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/open") -and ($method -eq "POST")) {
        try {
            $what = Get-QueryValue $uri.Query 'what'
            if ($what -eq 'settings') { Start-Process "http://127.0.0.1:$Port/?settings=1" }
            elseif ($what -eq 'images') { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + (Join-Path $Root 'images') + '"') }
        } catch {}
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/stop") -and ($method -eq "POST")) {
        Send-Json $Stream 200 @{ ok = $true }
        try { $Stream.Flush() } catch {}
        Write-Log "Arret demande depuis le PC."
        $Ctx.Flags.Stop = $true; return
    }
    if ($path -eq "/api/ping") {
        $pid2 = 'tv'; $idv = Get-QueryValue $uri.Query 'id'; if ($idv -match '^[A-Za-z0-9_-]{1,40}$') { $pid2 = $idv }
        $key = "$remoteIp|$pid2"
        if (($Ctx.TvClients.Count -lt 200) -or $Ctx.TvClients.ContainsKey($key)) { $Ctx.TvClients[$key] = Get-Date }
        if ((-not $isLoop) -and ($remoteIp -ne '')) { $Ctx.Flags.TvSeen = $true }
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/clients") -and ($method -eq "GET")) {
        $nowT = Get-Date; $rows = @()
        foreach ($k in @($Ctx.TvClients.Keys)) {
            $age = [int](($nowT - $Ctx.TvClients[$k]).TotalSeconds)
            if ($age -gt 300) { $Ctx.TvClients.Remove($k); continue }
            if ($age -le 45) { $rows += [ordered]@{ ip = $k.Split('|')[0]; age = $age } }
        }
        Send-Json $Stream 200 @{ clients = @($rows) }; return
    }
    if (($path -eq "/api/log") -and ($method -eq "POST")) {
        # Journal des erreurs de l'ecran (la TV est en lecture seule mais peut signaler ses erreurs ; taille et debit limites)
        try {
            $msg = [Text.Encoding]::UTF8.GetString($bodyBytes) -replace '[\x00-\x1f]', ' '
            if ($msg.Length -gt 1500) { $msg = $msg.Substring(0, 1500) }
            Write-Log ("[" + $remoteIp + "] " + $msg) 'ecran-erreurs.log'
        } catch {}
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/profiles") -and ($method -eq "GET")) {
        $prs = @('')
        foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -Filter 'etat-ecran.*.json' -File | Sort-Object Name)) {
            if ($f.Name -match '^etat-ecran\.([A-Za-z0-9_-]{1,30})\.json$') { $prs += $Matches[1] }
        }
        Send-Json $Stream 200 @{ profiles = @($prs) }; return
    }
    if (($path -eq "/api/backup-full") -and ($method -eq "GET")) {
        if ($Ctx.Flags.BackupBusy) { Send-Text $Stream 409 "Une sauvegarde est deja en cours"; return }
        $Ctx.Flags.BackupBusy = $true
        $tmpZip = Join-Path $DataDir ('sauvegarde-' + [guid]::NewGuid().ToString('N') + '.tmpzip')
        try {
            New-FullBackup $tmpZip
            $zlen = (Get-Item -LiteralPath $tmpZip).Length
            $zname = 'FPB-TV-sauvegarde-' + (Get-Date -Format 'yyyy-MM-dd_HHmm') + '.zip'
            Send-Head $Stream 200 'application/zip' $zlen ('Content-Disposition: attachment; filename="' + $zname + '"' + "`r`n") 'no-store'
            if (-not $Req.Head) { Send-FileBytes $Stream $tmpZip 0 $zlen }
        } catch {
            Write-Log ("Sauvegarde complete impossible : " + $_.Exception.Message)
            try { Send-Text $Stream 500 "Sauvegarde impossible" } catch {}
        } finally {
            try { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue } catch {}
            $Ctx.Flags.BackupBusy = $false
        }
        return
    }
    if (($path -eq "/api/backups") -and ($method -eq "POST")) {
        # V47.32 : sauvegarde à la demande
        $sf = Get-StateFile $uri.Query
        if ((-not $sf) -or (-not (Test-Path -LiteralPath $sf -PathType Leaf))) { Send-Text $Stream 404 "Aucun reglage enregistre"; return }
        $bprof = Get-QueryValue $uri.Query 'profil'
        $bd = $Ctx.BackupDir; if ($bprof -ne '') { $bd = Join-Path $bd $bprof }
        if (-not (Test-Path -LiteralPath $bd)) { New-Item -ItemType Directory -Path $bd -Force | Out-Null }
        Copy-Item -LiteralPath $sf -Destination (Join-Path $bd ('reglages-' + (Get-Date -Format 'yyyy-MM-dd_HHmmss') + '.json')) -Force
        Get-ChildItem -LiteralPath $bd -Filter 'reglages-*.json' -File | Sort-Object Name -Descending | Select-Object -Skip 14 | Remove-Item -Force
        Send-Json $Stream 200 @{ ok = $true }; return
    }
    if (($path -eq "/api/backups") -and ($method -eq "GET")) {
        $bprof = Get-QueryValue $uri.Query 'profil'
        if (($bprof -ne '') -and ($bprof -notmatch '^[A-Za-z0-9_-]{1,30}$')) { Send-Text $Stream 400 "Nom de profil invalide"; return }
        $BackupDir = $Ctx.BackupDir; if ($bprof -ne '') { $BackupDir = Join-Path $Ctx.BackupDir $bprof }
        $nm = Get-QueryValue $uri.Query 'name'
        if ($nm) {
            $bf = Join-Path $BackupDir $nm
            if (($nm -notmatch '^reglages-[0-9_-]+\.json$') -or (-not (Test-Path -LiteralPath $bf -PathType Leaf))) { Send-Text $Stream 404 "Backup not found"; return }
            Send-Response $Stream 200 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($bf)); return
        }
        # V47.32 : aucune sauvegarde encore -> on crée la première tout de suite
        $sf = Get-StateFile $uri.Query
        if ($sf -and (Test-Path -LiteralPath $sf -PathType Leaf) -and (@(Get-ChildItem -Path (Join-Path $BackupDir 'reglages-*.json') -File -ErrorAction SilentlyContinue).Count -eq 0)) {
            if (-not (Test-Path -LiteralPath $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }
            Copy-Item -LiteralPath $sf -Destination (Join-Path $BackupDir ('reglages-' + (Get-Date -Format 'yyyy-MM-dd_HHmmss') + '.json')) -Force
        }
        $items = @()
        if (Test-Path -LiteralPath $BackupDir) {
            foreach ($f in @(Get-ChildItem -LiteralPath $BackupDir -Filter 'reglages-*.json' -File | Sort-Object LastWriteTime -Descending)) {
                $items += [ordered]@{ name = $f.Name; size = $f.Length; time = $f.LastWriteTime.ToString('s') }
            }
        }
        Send-Json $Stream 200 @{ items = @($items) }; return
    }
    if (($path -eq "/api/address") -and ($method -eq "GET")) {
        $mn = ([Environment]::MachineName -replace '[^A-Za-z0-9_.-]', '')
        Send-Json $Stream 200 ([ordered]@{ app = 'fpb-tv'; version = [string]$Ctx.Version; port = $Port; urls = @($Ctx.Lan | ForEach-Object { 'http://' + $_ + ':' + $Port + '/' }); name = $mn; nameUrl = ('http://' + $mn + ':' + $Port + '/'); mdnsUrl = ('http://' + $mn + '.local:' + $Port + '/') }); return
    }
    if ($path -eq "/api/state") {
        $stateFile = Get-StateFile $uri.Query
        if (-not $stateFile) { Send-Text $Stream 400 "Nom de profil invalide"; return }
        if ($readMethod) {
            $stateBytes = [Text.Encoding]::UTF8.GetBytes('{}')
            # V47.21 : profil pas encore enregistré -> réglages principaux (même visuel que les autres écrans)
            if (-not (Test-Path -LiteralPath $stateFile -PathType Leaf)) { $stateFile = Join-Path $DataDir 'etat-ecran.json' }
            if (Test-Path -LiteralPath $stateFile -PathType Leaf) { try { $stateBytes = [IO.File]::ReadAllBytes($stateFile) } catch {} }
            Send-Response $Stream 200 'application/json; charset=utf-8' $stateBytes; return
        }
        if ($method -eq "POST") {
            try {
                $txtState = [Text.Encoding]::UTF8.GetString($bodyBytes).Trim()
                if (($txtState.Length -lt 2) -or ($txtState[0] -ne '{') -or ($txtState[$txtState.Length - 1] -ne '}')) { throw 'invalid' }
                if (-not (Test-JsonOk $txtState)) { throw 'invalid' }   # refuse un JSON corrompu : il ecraserait les reglages
                [System.Threading.Monitor]::Enter($Ctx.StateLock)
                try {
                    $tmpState = $stateFile + '.tmp'
                    [IO.File]::WriteAllBytes($tmpState, $bodyBytes)
                    if (Test-Path -LiteralPath $stateFile -PathType Leaf) { try { Copy-Item -LiteralPath $stateFile -Destination ($stateFile + '.bak') -Force } catch {} }
                    Move-Item -LiteralPath $tmpState -Destination $stateFile -Force
                } finally { [System.Threading.Monitor]::Exit($Ctx.StateLock) }
                Send-Json $Stream 200 @{ ok = $true }
            } catch { Send-Text $Stream 400 "Invalid state" }
            return
        }
    }
    if ($path -eq "/api/folders") {
        $baseName = Get-Base (Get-QueryValue $uri.Query 'base') 'Images cadre libre'
        $subBase = Join-Path $ImgRoot $baseName
        if ($readMethod) {
            $subNames = @()
            if (Test-Path -LiteralPath $subBase -PathType Container) { $subNames = @(Get-ChildItem -LiteralPath $subBase -Directory | Sort-Object Name | ForEach-Object { $_.Name }) }
            Send-Json $Stream 200 @{ folders = @($subNames) }; return
        }
        if ($method -eq "POST") {
            $subName = ""; $renameTo = ""
            try {
                $payload = [Text.Encoding]::UTF8.GetString($bodyBytes) | ConvertFrom-Json
                $subName = ([string]$payload.name).Trim()
                $baseName = Get-Base ([string]$payload.base) $baseName; $subBase = Join-Path $ImgRoot $baseName
                if ([string]$payload.action -eq 'rename') { $renameTo = ([string]$payload.newName).Trim() }
            } catch {}
            if ($renameTo -ne "") {
                if (-not (Test-FolderAllowed ($baseName + "/" + $subName))) { Send-Text $Stream 400 "Nom de dossier invalide"; return }
                if (-not (Test-FolderAllowed ($baseName + "/" + $renameTo))) { Send-Text $Stream 400 "Nouveau nom invalide"; return }
                $srcDir = Join-Path $subBase $subName; $dstDir = Join-Path $subBase $renameTo
                if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) { Send-Text $Stream 404 "Dossier introuvable"; return }
                if ((Test-Path -LiteralPath $dstDir) -and ($subName -ine $renameTo)) { Send-Text $Stream 400 "Un dossier porte déjà ce nom"; return }
                try { Rename-Item -LiteralPath $srcDir -NewName $renameTo; Send-Json $Stream 200 @{ ok = $true; name = $renameTo } } catch { Send-Text $Stream 500 "Renommage impossible" }
                return
            }
            if (-not (Test-FolderAllowed ($baseName + "/" + $subName))) { Send-Text $Stream 400 "Nom de dossier invalide"; return }
            try { New-Item -ItemType Directory -Path (Join-Path $subBase $subName) -Force | Out-Null; Send-Json $Stream 200 @{ ok = $true; name = $subName } } catch { Send-Text $Stream 500 "Creation impossible" }
            return
        }
        if ($method -eq "DELETE") {
            $subName = Get-QueryValue $uri.Query 'name'
            if (-not (Test-FolderAllowed ($baseName + "/" + $subName))) { Send-Text $Stream 400 "Nom de dossier invalide"; return }
            $subDir = Join-Path $subBase $subName
            if (-not (Test-Path -LiteralPath $subDir -PathType Container)) { Send-Text $Stream 404 "Dossier introuvable"; return }
            if (@(Get-ChildItem -LiteralPath $subDir -Force).Count -gt 0) { Send-Text $Stream 400 "Le dossier n'est pas vide : supprimez d'abord ses fichiers"; return }
            try { Remove-Item -LiteralPath $subDir -Force; Send-Json $Stream 200 @{ ok = $true } } catch { Send-Text $Stream 500 "Suppression impossible" }
            return
        }
    }
    if ($path -eq "/api/files") {
        if ($readMethod) {
            $folder = Get-QueryValue $uri.Query 'folder'
            if (-not (Test-FolderAllowed $folder)) { Send-Json $Stream 400 @{ error = "Dossier non autorisé : $folder" }; return }
            $dir = Join-Path $ImgRoot $folder; $files = @()
            if (Test-Path -LiteralPath $dir -PathType Container) { $files = @(Get-ChildItem -LiteralPath $dir -File | Sort-Object Name | ForEach-Object { @{ name = $_.Name; size = $_.Length; modified = $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'); extension = $_.Extension.ToLowerInvariant() } }) }
            Send-Json $Stream 200 @{ folder = $folder; files = @($files) }; return
        }
        if ($method -eq "POST") {
            try { $payload = [Text.Encoding]::UTF8.GetString($bodyBytes) | ConvertFrom-Json } catch { Send-Json $Stream 400 @{ error = "Données d’ajout invalides" }; return }
            $folder = [string]$payload.folder; $name = [string]$payload.name
            if (-not (Test-FolderAllowed $folder)) { Send-Json $Stream 400 @{ error = "Dossier non autorisé : $folder" }; return }
            if (-not (Test-NameOk $name)) { Send-Json $Stream 400 @{ error = "Nom de fichier invalide" }; return }
            $ext = [IO.Path]::GetExtension($name).ToLowerInvariant()
            if ($ImageExtensions -notcontains $ext) { Send-Json $Stream 400 @{ error = "Type de fichier non autorisé : $ext" }; return }
            try {
                $bytes = [Convert]::FromBase64String([string]$payload.data)
                if ($bytes.Length -eq 0) { Send-Json $Stream 400 @{ error = "Fichier vide" }; return }
                if ($bytes.Length -gt 25000000) { Send-Json $Stream 400 @{ error = "Fichier trop volumineux (25 Mo maximum)" }; return }
                $dir = Join-Path $ImgRoot $folder
                if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                $dest = Join-Path $dir $name
                if (Test-Path -LiteralPath $dest) { Send-Json $Stream 400 @{ error = "Un fichier portant ce nom existe déjà dans ce dossier" }; return }
                $tmp = $dest + '.part'
                [IO.File]::WriteAllBytes($tmp, $bytes); Move-Item -LiteralPath $tmp -Destination $dest
                Send-Json $Stream 200 @{ ok = $true; name = $name }
            } catch {
                Write-Log ("Erreur ajout fichier : " + $_.Exception.Message)
                Send-Json $Stream 500 @{ error = "Echec de l'enregistrement du fichier" }
            }
            return
        }
        if ($method -eq "DELETE") {
            $folder = Get-QueryValue $uri.Query 'folder'; $name = Get-QueryValue $uri.Query 'name'
            if ((-not (Test-FolderAllowed $folder)) -or (-not (Test-NameOk $name))) { Send-Text $Stream 400 "Invalid file target"; return }
            $dest = Join-Path (Join-Path $ImgRoot $folder) $name
            if (-not (Test-Path -LiteralPath $dest -PathType Leaf)) { Send-Text $Stream 404 "File not found"; return }
            try { Remove-Item -LiteralPath $dest -Force; Send-Json $Stream 200 @{ ok = $true } } catch { Send-Text $Stream 500 "Delete failed" }
            return
        }
    }
    if (($path -eq "/api/move") -and ($method -eq "POST")) {
        try { $mp = [Text.Encoding]::UTF8.GetString($bodyBytes) | ConvertFrom-Json } catch { Send-Text $Stream 400 "Donnees invalides"; return }
        $mFrom = [string]$mp.from; $mTo = [string]$mp.to; $mName = [string]$mp.name
        if ((-not (Test-FolderAllowed $mFrom)) -or (-not (Test-FolderAllowed $mTo)) -or (-not (Test-NameOk $mName))) { Send-Text $Stream 400 "Deplacement invalide"; return }
        $mSrc = Join-Path (Join-Path $ImgRoot $mFrom) $mName; $mDstDir = Join-Path $ImgRoot $mTo; $mDst = Join-Path $mDstDir $mName
        if (-not (Test-Path -LiteralPath $mSrc -PathType Leaf)) { Send-Text $Stream 404 "Fichier introuvable"; return }
        if (-not (Test-Path -LiteralPath $mDstDir -PathType Container)) { Send-Text $Stream 404 "Dossier de destination introuvable"; return }
        if (Test-Path -LiteralPath $mDst) { Send-Text $Stream 409 "Un fichier porte deja ce nom dans le dossier de destination"; return }
        try { Move-Item -LiteralPath $mSrc -Destination $mDst; Send-Json $Stream 200 @{ ok = $true } } catch { Send-Text $Stream 500 "Deplacement impossible" }
        return
    }
    if (($path -eq "/api/meteo") -and $readMethod) {
        # V47.21 : météo relayée par le PC (mêmes données sur tous les écrans). Seul Open-Meteo est autorisé.
        $target = Get-QueryValue $uri.Query 'u'
        if ($target -notmatch '^https://(api|geocoding-api)\.open-meteo\.com/v1/(forecast|search)\?') { Send-Text $Stream 400 "Adresse refusee"; return }
        $key = $target -replace '&(cache|t)=\d+', ''
        $md5 = [System.Security.Cryptography.MD5]::Create()
        $hash = [BitConverter]::ToString($md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($key))).Replace('-', '')
        $cacheFile = Join-Path $DataDir ('meteo-' + $hash + '.json')
        $age = [double]::MaxValue
        if (Test-Path -LiteralPath $cacheFile -PathType Leaf) { $age = ((Get-Date) - (Get-Item -LiteralPath $cacheFile).LastWriteTime).TotalMinutes }
        if ($age -ge 10) {
            try {
                $data = [byte[]](Get-FeedBytes $target)
                [IO.File]::WriteAllBytes($cacheFile, $data); $age = 0
            } catch { Write-Log ("Meteo indisponible : " + $_.Exception.Message) }
        }
        if ($age -lt 720) { Send-Response $Stream 200 'application/json; charset=utf-8' ([IO.File]::ReadAllBytes($cacheFile)); return }
        Send-Text $Stream 502 "Meteo indisponible"; return
    }
    if (($path -eq "/api/rss") -and $readMethod) {
        $feedUrl = Get-QueryValue $uri.Query 'url'
        $parsedFeed = $null
        if ((-not [Uri]::TryCreate($feedUrl, [UriKind]::Absolute, [ref]$parsedFeed)) -or (@("http", "https") -notcontains $parsedFeed.Scheme)) {
            Send-Json $Stream 400 @{ error = "Invalid RSS feed URL"; titles = @() }; return
        }
        $cached = $Ctx.RssCache[$feedUrl]
        if (($null -ne $cached) -and (((Get-Date) - $cached.t).TotalSeconds -lt 180)) { Send-Json $Stream 200 @{ titles = @($cached.titles) }; return }
        try {
            $titles = @(Get-FeedTitles (Get-FeedBytes $feedUrl))
            if ($titles.Count -eq 0) { throw 'aucun titre' }
            if ($Ctx.RssCache.Count -lt 50) {
                $Ctx.RssCache[$feedUrl] = @{ t = (Get-Date); titles = $titles }
                try {
                    $dump = @{}; foreach ($k in @($Ctx.RssCache.Keys)) { $dump[$k] = @{ t = $Ctx.RssCache[$k].t.ToString('o'); titles = @($Ctx.RssCache[$k].titles) } }
                    [IO.File]::WriteAllText((Join-Path $DataDir 'rss-cache.json'), (ConvertTo-Json -InputObject $dump -Compress -Depth 5))
                } catch {}
            }
            Send-Json $Stream 200 @{ titles = $titles }
        } catch {
            Write-Log ("RSS indisponible (" + $feedUrl + ") : " + $_.Exception.Message)
            if (($null -ne $cached) -and (((Get-Date) - $cached.t).TotalHours -lt 48)) { Send-Json $Stream 200 @{ titles = @($cached.titles); stale = $true } }
            else { Send-Json $Stream 502 @{ error = "Flux indisponible"; titles = @() } }
        }
        return
    }
    if ($path.StartsWith('/api/')) { Send-Text $Stream 404 "Unknown API"; return }
    if (-not $readMethod) { Send-Text $Stream 405 "Request not supported"; return }

    # ---------------------------------------------------------------- Fichiers statiques
    if ($path -eq "/") { $path = "/index.html" }
    if (($path -match '[\\:\x00]') -or ($path -match '(^|/)[^/]*[. ](?=/|$)')) { Send-Text $Stream 404 "File not found"; return }
    $relative = $path.TrimStart([char]47).Replace("/", [System.IO.Path]::DirectorySeparatorChar)
    try { $file = [System.IO.Path]::GetFullPath((Join-Path $Sys $relative)) } catch { Send-Text $Stream 400 "Invalid path"; return }
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { $file = [System.IO.Path]::GetFullPath((Join-Path $Root $relative)) }
    $rootPrefix = $Root + [System.IO.Path]::DirectorySeparatorChar
    if (-not $file.StartsWith($rootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { Send-Text $Stream 400 "Invalid path"; return }
    $ext = [System.IO.Path]::GetExtension($file).ToLowerInvariant()
    $dataPrefix = (Join-Path $Sys 'donnees') + [System.IO.Path]::DirectorySeparatorChar
    if (@('.ps1', '.psm1', '.psd1', '.bat', '.cmd', '.vbs', '.tmp', '.bak', '.part', '.log', '.old') -contains $ext) { Send-Text $Stream 404 "File not found"; return }
    if ($file.StartsWith($dataPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { Send-Text $Stream 404 "File not found"; return }
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Send-Text $Stream 404 "File not found"; return }
    $mimeTypes = @{
        ".html" = "text/html; charset=utf-8"; ".css" = "text/css; charset=utf-8"; ".js" = "application/javascript; charset=utf-8"; ".json" = "application/json; charset=utf-8"
        ".jpg" = "image/jpeg"; ".jpeg" = "image/jpeg"; ".jfif" = "image/jpeg"; ".png" = "image/png"; ".webp" = "image/webp"; ".gif" = "image/gif"; ".bmp" = "image/bmp"; ".avif" = "image/avif"
        ".svg" = "image/svg+xml"; ".ico" = "image/x-icon"; ".mp4" = "video/mp4"; ".m4v" = "video/mp4"; ".webm" = "video/webm"; ".ogv" = "video/ogg"; ".ogg" = "video/ogg"
        ".txt" = "text/plain; charset=utf-8"; ".pdf" = "application/pdf"
    }
    $mime = $mimeTypes[$ext]; if ([string]::IsNullOrEmpty($mime)) { $mime = "application/octet-stream" }
    $fi = New-Object System.IO.FileInfo($file)
    $total = [int64]$fi.Length
    $cacheOk = (@('.jpg', '.jpeg', '.jfif', '.png', '.webp', '.gif', '.bmp', '.avif', '.svg', '.ico', '.mp4', '.m4v', '.webm', '.ogv', '.ogg', '.pdf') -contains $ext)
    $cacheCtl = "no-store"; $lm = ""; $etag = ""
    if ($cacheOk) {
        $etag = '"' + $fi.Length + '-' + $fi.LastWriteTimeUtc.Ticks + '"'
        $lm = "Last-Modified: " + $fi.LastWriteTimeUtc.ToString('R', [Globalization.CultureInfo]::InvariantCulture) + "`r`nETag: " + $etag + "`r`n"
        $cacheCtl = "no-cache"
    }
    # Un SVG deposé par un utilisateur ne doit jamais pouvoir exécuter de script
    if ($ext -eq '.svg') { $lm += "Content-Security-Policy: sandbox`r`n" }
    $rangeHeader = ""; if ($headers.ContainsKey('range')) { $rangeHeader = [string]$headers['range'] }
    if ($rangeHeader -match '^bytes=(\d*)-(\d*)$') {
        $rs = $Matches[1]; $re = $Matches[2]; $start = [int64]0; $end = $total - 1
        if ($rs -ne "") { $start = [int64]$rs; if ($re -ne "") { $end = [Math]::Min([int64]$re, $total - 1) } }
        elseif ($re -ne "") { $start = [Math]::Max([int64]0, $total - [int64]$re) }
        elseif ($rs -eq "" -and $re -eq "") { $start = $total }
        if (($start -gt $end) -or ($start -ge $total)) {
            Send-Response $Stream 416 "text/plain; charset=utf-8" ([System.Text.Encoding]::UTF8.GetBytes("Range Not Satisfiable")) ("Content-Range: bytes */" + $total + "`r`n")
        } else {
            $partLen = $end - $start + 1
            Send-Head $Stream 206 $mime $partLen ($lm + "Content-Range: bytes " + $start + "-" + $end + "/" + $total + "`r`n") $cacheCtl
            if (-not $Req.Head) { Send-FileBytes $Stream $file $start $partLen }
        }
        return
    }
    $inm = ""; if ($headers.ContainsKey('if-none-match')) { $inm = [string]$headers['if-none-match'] }
    if ($cacheOk -and ($inm -eq $etag)) { $Req.Head = $true; Send-Head $Stream 304 $mime 0 $lm $cacheCtl; return }
    if (($total -le 2097152) -or ($ext -in @('.html', '.css', '.js', '.json', '.txt'))) {
        if ($total -le 8388608) { Send-Response $Stream 200 $mime ([System.IO.File]::ReadAllBytes($file)) $lm $cacheCtl; return }
    }
    Send-Head $Stream 200 $mime $total $lm $cacheCtl
    if (-not $Req.Head) { Send-FileBytes $Stream $file 0 $total }
}

$ImgRoot = Join-Path $Root "images"
$Stream = $null
try {
    $Client.ReceiveTimeout = 15000; $Client.SendTimeout = 30000
    $Stream = $Client.GetStream()
    $Stream.ReadTimeout = 5000; $Stream.WriteTimeout = 30000
    Invoke-Request $Client $Stream
} catch {
    try { Write-Log ("Erreur de requete : " + $_.Exception.Message) } catch {}
    try { Send-Text $Stream 500 "Internal local server error" } catch {}
} finally {
    try { if ($Stream) { $Stream.Dispose() } } catch {}
    try { $Client.Close() } catch {}
}
}

# =====================================================================================
#  Sauvegardes automatiques des reglages (1 par jour si modifies, 14 conservees)
# =====================================================================================
$BackupDir = $Ctx.BackupDir
function Backup-OneState([string]$StateFile, [string]$Dir) {
    if (-not (Test-Path -LiteralPath $StateFile -PathType Leaf)) { return }
    if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
    $all = @(Get-ChildItem -LiteralPath $Dir -Filter 'reglages-*.json' -File | Sort-Object LastWriteTime -Descending)
    if ($all.Count -gt 0) {
        if (((Get-Date) - $all[0].LastWriteTime).TotalHours -lt 24) { return }
        if ((Get-Item -LiteralPath $StateFile).LastWriteTime -le $all[0].LastWriteTime) { return }
    }
    $name = 'reglages-' + (Get-Date -Format 'yyyy-MM-dd_HHmmss') + '.json'
    Copy-Item -LiteralPath $StateFile -Destination (Join-Path $Dir $name) -Force
    Get-ChildItem -LiteralPath $Dir -Filter 'reglages-*.json' -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 14 | Remove-Item -Force
}
function Invoke-AutoBackup {
    try {
        Backup-OneState (Join-Path $DataDir 'etat-ecran.json') $BackupDir
        foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -Filter 'etat-ecran.*.json' -File)) {
            if ($f.Name -match '^etat-ecran\.([A-Za-z0-9_-]{1,30})\.json$') { Backup-OneState $f.FullName (Join-Path $BackupDir $Matches[1]) }
        }
    } catch {}
}

# =====================================================================================
#  Boucle principale
# =====================================================================================
$pool = [runspacefactory]::CreateRunspacePool(1, 8)
$pool.Open()
$jobs = New-Object System.Collections.ArrayList
function Clear-Jobs([bool]$All = $false) {
    for ($i = $jobs.Count - 1; $i -ge 0; $i--) {
        $j = $jobs[$i]
        if ($j.A.IsCompleted -or ($All -and ((Get-Date) - $j.T).TotalSeconds -gt 3600)) {
            try { [void]$j.P.EndInvoke($j.A) } catch {}
            try { $j.P.Dispose() } catch {}
            $jobs.RemoveAt($i)
        }
    }
}
try {
    Write-Host ""
    Write-Host "Site TV FPB $Version - serveur local" -ForegroundColor Cyan
    Write-Host "Adresse sur ce PC : http://127.0.0.1:$Port/" -ForegroundColor Green
    if ($lanAddresses.Count -gt 0) {
        Write-Host ""; Write-Host "  ==========  ADRESSE A SAISIR SUR LA TV (meme Wi-Fi)  ==========" -ForegroundColor Yellow
        foreach ($ip in $lanAddresses) { Write-Host "  http://${ip}:$Port/" -ForegroundColor Green }
    } else {
        Write-Host "Adresse reseau non detectee. Verifiez la connexion Wi-Fi/Ethernet du PC." -ForegroundColor Yellow
    }
    Write-Host "La TV est en lecture seule : les reglages ne se modifient que depuis ce PC (http://127.0.0.1:$Port/)."
    Write-Host "Gardez cette fenetre ouverte pendant l'utilisation. Pour arreter le serveur : Ctrl+C."
    Write-Log "Demarrage $Version sur le port $Port"
    if (-not $NoBrowser) { Start-Process "http://127.0.0.1:$Port/" }
    Invoke-AutoBackup
    $lastMaint = Get-Date
    while (-not $Ctx.Flags.Stop) {
        if (-not $Listener.Pending()) {
            Start-Sleep -Milliseconds 15
            if (((Get-Date) - $lastMaint).TotalSeconds -ge 30) { $lastMaint = Get-Date; Clear-Jobs $true; Invoke-AutoBackup }
            continue
        }
        $c = $Listener.AcceptTcpClient()
        $c.NoDelay = $true
        $ps = [powershell]::Create()
        $ps.RunspacePool = $pool
        [void]$ps.AddScript($HandlerScript.ToString()).AddArgument($c).AddArgument($Ctx)
        [void]$jobs.Add(@{ P = $ps; A = $ps.BeginInvoke(); T = (Get-Date) })
        if ($jobs.Count -gt 16) { Clear-Jobs $false }
    }
    Start-Sleep -Milliseconds 400
} finally {
    try { $Listener.Stop() } catch {}
    try { $pool.Close() } catch {}
    try { if ($mutex) { $mutex.ReleaseMutex() } } catch {}
    Write-Log "Arret du serveur"
}
exit 0

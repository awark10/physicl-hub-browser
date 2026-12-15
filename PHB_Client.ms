-- Knowledge Hub (kh-physicl.com) client for Physicl Hub Browser
-- Login, background list, preview/package download with local cache.
-- Defines the global structs PHB_JSON and PHB_KHClient; the macroScript creates one client.
-- Works on .NET Framework (3ds Max 2022-2024) and .NET 8 (3ds Max 2025+).

(
    for asm in #("System.Net.Http", "System.Security", "System.Security.Cryptography.ProtectedData", \
                 "System.IO.Compression", "System.IO.Compression.FileSystem", "System.Web.Extensions") do
        try (dotNet.loadAssembly asm) catch ()
)

-- ============================
-- Minimal JSON reader/writer
-- objects -> Dictionary #string, arrays -> Array, null -> undefined
-- ============================
struct PHB_JSON (
    src = "",
    pos = 1,

    fn skipWs = (
        while pos <= src.count and (findString " \t\r\n" src[pos]) != undefined do pos += 1
    ),

    fn parseString = (
        pos += 1 -- opening quote
        local ss = stringStream ""
        while pos <= src.count and src[pos] != "\"" do (
            local ch = src[pos]
            if ch == "\\" then (
                pos += 1
                local e = src[pos]
                case e of (
                    "n": format "\n" to:ss
                    "r": format "\r" to:ss
                    "t": format "\t" to:ss
                    "b": format "%" (bit.intAsChar 8) to:ss
                    "f": format "%" (bit.intAsChar 12) to:ss
                    "u": (
                        local code = bit.hexAsInt (substring src (pos + 1) 4)
                        format "%" ((dotNetClass "System.Convert").ToChar code) to:ss
                        pos += 4
                    )
                    default: format "%" e to:ss -- \" \\ \/
                )
            ) else format "%" ch to:ss
            pos += 1
        )
        pos += 1 -- closing quote
        ss as string
    ),

    fn parseNumber = (
        local start = pos
        while pos <= src.count and (findString "+-0123456789.eE" src[pos]) != undefined do pos += 1
        local s = substring src start (pos - start)
        if (findString s ".") != undefined or (findString s "e") != undefined or (findString s "E") != undefined \
            then s as float else s as integer
    ),

    fn parseArray = (
        pos += 1
        local arr = #()
        skipWs()
        if src[pos] == "]" then (pos += 1; return arr)
        while true do (
            append arr (this.parseValue())
            skipWs()
            if src[pos] == "," then pos += 1 else (pos += 1; exit)
        )
        arr
    ),

    fn parseObject = (
        pos += 1
        local d = Dictionary #string
        skipWs()
        if src[pos] == "}" then (pos += 1; return d)
        while true do (
            skipWs()
            local k = parseString()
            skipWs()
            pos += 1 -- colon
            d[k] = this.parseValue()
            skipWs()
            if src[pos] == "," then pos += 1 else (pos += 1; exit)
        )
        d
    ),

    fn parseValue = (
        skipWs()
        local ch = src[pos]
        case of (
            (ch == "{"): parseObject()
            (ch == "["): parseArray()
            (ch == "\""): parseString()
            (ch == "t"): (pos += 4; true)
            (ch == "f"): (pos += 5; false)
            (ch == "n"): (pos += 4; undefined)
            default: parseNumber()
        )
    ),

    fn parse text = (
        src = text
        pos = 1
        parseValue()
    ),

    fn get d key = (
        if classOf d == Dictionary and hasDictValue d key then d[key] else undefined
    ),

    fn quote s = (
        local r = substituteString s "\\" "\\\\"
        r = substituteString r "\"" "\\\""
        r = substituteString r "\n" "\\n"
        r = substituteString r "\r" "\\r"
        r = substituteString r "\t" "\\t"
        "\"" + r + "\""
    )
)

struct PHB_KHClient (
    baseUrl = "https://www.kh-physicl.com",
    -- Knowledge Hub folders shown in the sidebar: #(label, folderId), in sidebar order.
    -- folderId can also be an array of folderIds: their cards are shown together, folder by folder.
    -- folderId undefined = section not wired to the Hub yet; it shows "Coming soon".
    -- An optional third element gives categories, shown as sub-items in the sidebar; the library
    -- itself shows all of them. Either a parent folderId, whose subfolders become the categories
    -- (read from the Hub at load time), or a list mixing such parent folderIds (strings) and fixed
    -- entries #(label, folderId); fixed entries come after the subfolders.
    libraries = #(
        -- Categories like Materials: Library > Backplates > Exterior scene Backplates, and the
        -- Public Scene (Hub folder "Backyard Garden", library 92b69bfe-...)
        #("Backplates", undefined, #(
            #("Exterior Scene", "3d1e8a52-c530-4db5-b1af-7306c9a820d7"),
            -- plus one card from the Hub folder "Backplate with pavement temp scene"
            -- ("folderId#card title" takes only that card from a folder)
            #("Public Scene", #("a126e370-b77f-461f-9963-26e9c6f6bee7",
                "7e16ed5c-9134-4925-926b-cc5f7f4ba945#backplate with pavement example")))),
        #("Decals", "20f6b229-9912-4f83-b55f-55c30aef8a92"),      -- Library > Decals
        -- Three folders under the same parent (1b736021-...)
        #("Models", undefined, #(
            #("Buildings", "3b243d75-81a6-4a68-8546-0acb3e66924d"), -- Buildings & Parts on the Hub
            #("Grass", "4d7cebe9-23f1-4df5-9cea-dfd350e972e8"),
            #("Hedges", "2076619a-29d3-4f64-9da7-4b5efb90fe76"))),
        -- Library > Textures: each subfolder (Bricks, Marble, Roof...) is a category; Floor is a folder
        -- under another parent (d2e8adc1-...), added after them
        #("Materials", undefined, #(
            "5cb26050-1de7-4edc-8f18-917ae1b81e64",
            #("Floor", "5cd7399c-3cf9-4c61-a49a-9ecbe2ea44c0"))),
        -- Live from ambientcg.com (CC0 materials, public API, no Hub cards): see AMBIENTCG below
        #("ambientCG", #ambientcg)
    ),
    -- Top bar buttons: #(caption, item name, Drive id of the package zip[, #preset or #script]). A button with
    -- a Drive id imports that package like a Hub card (merge + textures); with #preset the zip holds
    -- V-Ray render presets (.rps) and the first one is loaded into the render settings; with #script
    -- the package's own *.ms runs after the merge (the lights go under ROOM_LIGHT when the scene has it).
    -- Drive id undefined = "coming soon".
    tools = #(
        -- Order = button order left to right (btnTool1..5 in PHB_UI.ms)
        #("Add Camera", "Camera", "1A4IHTetUo181D-XviO1qz7Lx8LIgQACp"),
        -- Daylight + VRayDome lighting: merges Compass001/Daylight001/Sun001/sky and runs the package's
        -- Sim_Day_Light_setup.ms (#script: only marked buttons run a package script, see PHB_importBackground).
        -- The item name must not start with "Sun".
        #("Add Day Light", "Day_Light_System", "17xo0O3l36HDBq4Q8hYHxGT8kSiogvhT3", #script),
        #("Add Render preset PUB", "PUB_Preset", "1555IPwAE3MMKG_ePsgahb9uirY-gLrw5", #preset),   -- Phisicl-vray.rps
        #("Add Render preset EXTR", "EXT_Preset", "1V7DArMa1gcmx4F5nODu4m0rzrLCV1y2c", #preset), -- PRESET_EXT_01.rps
        -- Hidden since v1.2.13 (Add Day Light replaces it); btnTool5 is not shown
        #("Add Sun", "Sun", "1-OWeZQD53jryWFMM5wmW1hm1W70S-D9D")
    ),
    -- Hub folder with the cards of the top bar buttons. A button takes the Drive file of the published
    -- card whose title equals its card name (tools[i][2]), so replacing the file on the card updates
    -- the button for everybody; the Drive id in tools is only the fallback (offline / no such card).
    toolStamp = "", -- updatedAt of the card found by the last toolFileId
    toolsFolder = "a0299616-3584-46df-adc4-50512c983eac", -- Hub library 8d867a9e-... > Ext1
    -- Google Sheet with the releases (see SELF UPDATE)
    updateSheet = "1RiUkloDFkU_NYzJ46pG6854cfRPqnWjT9QcwloajJfQ",
    -- Usage statistics: Apps Script web app writing to Sheet2 of the releases sheet
    -- (stats/PHB_stats_apps_script.gs). Events: login (email), asset (card title), button (name).
    statsUrl = "https://script.google.com/macros/s/AKfycbyD57ksR2_EffDOI2KipDNBhctJ7UDPzqI4YP-QhQWgt--VjWAIHlPpz6omhbU_yBVddw/exec",
    cacheDir = (getDir #userMacros) + "\\Physicl_Hub_Browser_cache\\",

    cookies = undefined,
    client = undefined,
    dl = undefined, -- downloads: follows Drive's redirects, no Hub cookies; one client so connections are reused
    json = PHB_JSON(),
    lastError = "",
    lastStats = "", -- what the last card list contained, for the Listener log

    -- ============================
    -- LIBRARY LIST
    -- ============================

    -- Fixed category list of library i (empty when it has none or reads them from the Hub)
    fn categoriesOf i = (
        local result = #()
        if libraries[i].count >= 3 and classOf libraries[i][3] == Array do
            for c in libraries[i][3] where classOf c == Array do append result c
        result
    ),

    -- Parent folderIds whose subfolders are categories of library i (read from the Hub), or
    -- undefined when it has none
    fn categoryParentOf i = (
        local result = #()
        if libraries[i].count >= 3 do (
            local spec = libraries[i][3]
            if classOf spec == String then append result spec
            else if classOf spec == Array do
                for c in spec where classOf c == String do append result c
        )
        if result.count == 0 then undefined else result
    ),

    -- Folders to fetch for library i: #(#(folderId, category index), ...); category 0 = no list.
    -- cats: the categories to use (the ones read from the Hub); the fixed list by default.
    fn foldersOf i cats:undefined = (
        fn ids f = (if classOf f == Array then f else if f == undefined then #() else #(f))
        local result = #()
        if cats == undefined do cats = categoriesOf i
        if cats.count > 0 then (
            for c = 1 to cats.count do for id in (ids cats[c][2]) do append result #(id, c)
        ) else (
            for id in (ids libraries[i][2]) do append result #(id, 0)
        )
        result
    ),

    -- ============================
    -- SETUP
    -- ============================

    fn init = (
        -- .NET Framework in 3ds Max 2022 may default to TLS 1.0; the site and Google Drive require TLS 1.2
        try (
            local spm = dotNetClass "System.Net.ServicePointManager"
            spm.SecurityProtocol = (dotNetClass "System.Net.SecurityProtocolType").Tls12
            -- .NET Framework allows only 2 connections per host by default; downloadMany runs 8 at once
            if spm.DefaultConnectionLimit < 16 do spm.DefaultConnectionLimit = 16
        ) catch ()

        cookies = dotNetObject "System.Net.CookieContainer"
        local handler = dotNetObject "System.Net.Http.HttpClientHandler"
        handler.CookieContainer = cookies
        handler.UseCookies = true
        -- Unauthenticated requests are answered with a redirect to /login; we want to see it, not follow it
        handler.AllowAutoRedirect = false
        client = dotNetObject "System.Net.Http.HttpClient" handler
        client.Timeout = dotNetObject "System.TimeSpan" 0 5 0
        client.DefaultRequestHeaders.Add "User-Agent" "PhysiclHubBrowser-3dsMax/1.0"

        dl = dotNetObject "System.Net.Http.HttpClient"
        dl.Timeout = dotNetObject "System.TimeSpan" 0 10 0
        dl.DefaultRequestHeaders.Add "User-Agent" "PhysiclHubBrowser-3dsMax/1.0"

        makeDir (cacheDir + "thumbs") all:true
        makeDir (cacheDir + "packages") all:true
        ok
    ),

    fn statusOf resp = (
        (dotNetClass "System.Convert").ToInt32 resp.StatusCode
    ),

    fn readBody resp = (
        (resp.Content.ReadAsStringAsync()).Result
    ),

    fn isLoginRedirect resp = (
        local code = statusOf resp
        if code == 401 do return true
        if code >= 300 and code < 400 and resp.Headers.Location != undefined do
            return matchPattern (resp.Headers.Location.ToString()) pattern:"*login*"
        false
    ),

    -- ============================
    -- SESSION (cookie kept per Windows user, encrypted with DPAPI)
    -- ============================

    fn sessionFile = cacheDir + "session.dat",

    fn canPersist = (
        try ((dotNetClass "System.Security.Cryptography.ProtectedData") != undefined) catch (false)
    ),

    fn saveSession = (
        if not (canPersist()) do return false
        local uri = dotNetObject "System.Uri" baseUrl
        local col = cookies.GetCookies uri
        local ss = stringStream ""
        for i = 0 to col.Count - 1 do (
            local c = col.Item[i]
            format "%\t%\n" c.Name c.Value to:ss
        )
        local enc = (dotNetClass "System.Text.Encoding").UTF8
        local scope = (dotNetClass "System.Security.Cryptography.DataProtectionScope").CurrentUser
        local data = (dotNetClass "System.Security.Cryptography.ProtectedData").Protect (enc.GetBytes (ss as string)) undefined scope
        (dotNetClass "System.IO.File").WriteAllBytes (sessionFile()) data
        true
    ),

    fn loadSession = (
        local f = sessionFile()
        if not doesFileExist f or not (canPersist()) do return false
        try (
            local enc = (dotNetClass "System.Text.Encoding").UTF8
            local scope = (dotNetClass "System.Security.Cryptography.DataProtectionScope").CurrentUser
            local raw = (dotNetClass "System.Security.Cryptography.ProtectedData").Unprotect ((dotNetClass "System.IO.File").ReadAllBytes f) undefined scope
            local uri = dotNetObject "System.Uri" baseUrl
            for l in (filterString (enc.GetString raw) "\n") do (
                local parts = filterString l "\t"
                if parts.count == 2 do
                    cookies.Add uri (dotNetObject "System.Net.Cookie" parts[1] parts[2])
            )
            true
        ) catch (
            format "Physicl Hub Browser: could not read saved session: %\n" (getCurrentException())
            false
        )
    ),

    fn clearSession = (
        if doesFileExist (sessionFile()) do deleteFile (sessionFile())
        init()
    ),

    -- ============================
    -- AUTH
    -- ============================

    -- Returns true on success; on failure lastError holds the message for the user
    -- Usage statistics: one event to statsUrl, sent in the background (never waits, never fails)
    fn track type value = (
        try (
            local ver = try (::PHB_version as string) catch ("")
            local body = "{\"type\":" + (json.quote type) + ",\"value\":" + (json.quote (value as string)) + ",\"version\":" + (json.quote ver) + "}"
            local content = dotNetObject "System.Net.Http.StringContent" body (dotNetClass "System.Text.Encoding").UTF8 "application/json"
            dl.PostAsync statsUrl content -- not awaited
        ) catch ()
        ok
    ),

    fn login email password remember:true = (
        lastError = ""
        try (
            local body = "{\"email\":" + (json.quote email) + ",\"password\":" + (json.quote password) + "}"
            local content = dotNetObject "System.Net.Http.StringContent" body \
                (dotNetClass "System.Text.Encoding").UTF8 "application/json"
            local resp = (client.PostAsync (baseUrl + "/api/auth/login") content).Result
            local text = readBody resp
            if resp.IsSuccessStatusCode then (
                if remember then saveSession() else (
                    if doesFileExist (sessionFile()) do deleteFile (sessionFile())
                )
                track "login" email
                true
            ) else (
                local msg = try (json.get (json.parse text) "error") catch (undefined)
                lastError = if msg != undefined then msg else ("Login failed (HTTP " + (statusOf resp) as string + ")")
                false
            )
        ) catch (
            lastError = "Network error: " + (getCurrentException())
            false
        )
    ),

    fn logout = (
        try ((client.PostAsync (baseUrl + "/api/auth/logout") (dotNetObject "System.Net.Http.StringContent" "")).Result) catch ()
        clearSession()
    ),

    -- ============================
    -- LIBRARY
    -- ============================

    -- Google Drive share link -> file id
    fn driveId url = (
        if url == undefined do return undefined
        local m = (dotNetClass "System.Text.RegularExpressions.Regex").Match url "(?:/d/|[?&]id=)([A-Za-z0-9_-]{10,})"
        if m.Success then (m.Groups.Item[1]).Value else undefined
    ),

    fn byTitle a b = stricmp a[1] b[1],

    -- Card "updatedAt" as digits (20261110193157): part of the package cache name, so a file
    -- replaced on Drive (same id, Manage versions) is fetched again once the card is saved
    fn cardStamp s = (
        if s == undefined do return ""
        -- locals up front ("Bad free thunk", see downloadMany)
        local str = s as string, r = "", ch
        for i = 1 to (amin 19 str.count) do (ch = str[i]; if ch >= "0" and ch <= "9" do r += ch)
        r
    ),

    -- /api/library/cards JSON -> sorted array of #(title, previewFileId, packageFileId, category, cardStamp)
    -- (item[4] = category index, set by PHB_loadLibrary; item[5] = card updatedAt digits)
    -- .NET parser (System.Web.Extensions, always present with .NET Framework 4.8 in Max 2022).
    -- The MAXScript reader is quadratic on long strings: ~1 min for the 105 decal cards.
    fn parseCardsNet text = (
        local js = dotNetObject "System.Web.Script.Serialization.JavaScriptSerializer"
        js.MaxJsonLength = 2147483647
        local root = js.DeserializeObject text
        local items = #()
        if not (root.ContainsKey "cards") do (
            lastStats = "no \"cards\" in the answer"
            return items
        )
        fn field c key = (if c.ContainsKey key then c.Item[key] else undefined)
        local raw = root.Item["cards"]
        -- MAXScript may hand back a converted Array or the .NET object[] itself
        local cards = if classOf raw == Array then raw else (for i = 0 to raw.Length - 1 collect raw.GetValue i)
        local published = 0
        for c in cards do (
            if (field c "status") == "published" do (
                published += 1
                local title = field c "title"
                local dId = driveId (field c "downloadUrl")
                if title != undefined and dId != undefined do
                    append items #(title, driveId (field c "previewImageUrl"), dId, undefined, cardStamp (field c "updatedAt"))
            )
        )
        lastStats = (cards.count as string) + " cards, " + (published as string) + " published, " + (items.count as string) + " shown"
        qsort items byTitle
        items
    ),

    fn parseCards text = (
        local fast = try (parseCardsNet text) catch (
            format "Physicl Hub Browser: .NET JSON parser unavailable, using the slow one: %
" (getCurrentException())
            undefined
        )
        if fast != undefined do return fast
        local items = #()
        local cards = json.get (json.parse text) "cards"
        local published = 0
        if cards != undefined do for c in cards do (
            if (json.get c "status") == "published" do (
                published += 1
                local title = json.get c "title"
                local dId = driveId (json.get c "downloadUrl")
                if title != undefined and dId != undefined do
                    append items #(title, driveId (json.get c "previewImageUrl"), dId, undefined, cardStamp (json.get c "updatedAt"))
            )
        )
        lastStats = if cards == undefined then "no \"cards\" in the answer" else \
            ((cards.count as string) + " cards, " + (published as string) + " published, " + (items.count as string) + " shown")
        qsort items byTitle
        items
    ),

    -- Returns #(#ok, items) | #(#unauthorized, #()) | #(#error, #())
    fn fetchCards folderId = (
        lastError = ""
        try (
            local resp = (client.GetAsync (baseUrl + "/api/library/cards?folderId=" + folderId)).Result
            if isLoginRedirect resp do return #(#unauthorized, #())
            local text = readBody resp
            if not resp.IsSuccessStatusCode do (
                lastError = "HTTP " + (statusOf resp) as string
                return #(#error, #())
            )
            -- The server may refresh the token on any request; keep the newest cookie
            if doesFileExist (sessionFile()) do saveSession()
            #(#ok, parseCards text)
        ) catch (
            lastError = "Network error: " + (getCurrentException())
            #(#error, #())
        )
    ),

    -- Drive file of top bar button i: from its Hub card (toolsFolder), else the built-in id
    fn toolFileId i = (
        local btn = tools[i]
        toolStamp = ""
        local res = fetchCards toolsFolder
        if res[1] == #ok do (
            for it in res[2] where stricmp it[1] btn[2] == 0 do (toolStamp = it[5]; return it[3])
            format "Physicl Hub Browser: no published card \"%\" in the tools folder, using the built-in file\n" btn[2]
        )
        if res[1] != #ok do format "Physicl Hub Browser: tools folder not read (% %), using the built-in file for %\n" res[1] lastError btn[1]
        btn[3]
    ),

    -- Subfolders of a Hub folder, read from its library page (the Hub has no JSON call for them):
    -- every link /library/<parentId>/<id> with its text. Depends on the page markup, so the
    -- caller logs what was found.
    -- Returns #(#ok, #(#(name, folderId), ...)) | #(#unauthorized, #()) | #(#error, #())
    fn fetchSubfolders parentId = (
        lastError = ""
        try (
            local resp = (client.GetAsync (baseUrl + "/library/" + parentId)).Result
            if isLoginRedirect resp do return #(#unauthorized, #())
            local text = readBody resp
            if not resp.IsSuccessStatusCode do (
                lastError = "HTTP " + (statusOf resp) as string
                return #(#error, #())
            )
            local pattern = "href=\"/library/" + parentId + "/([0-9a-fA-F-]{36})\"[^>]*>([^<]+)</a>"
            local matches = (dotNetClass "System.Text.RegularExpressions.Regex").Matches text pattern
            local decode = dotNetClass "System.Net.WebUtility"
            local found = #()
            local ids = #()
            for i = 0 to matches.Count - 1 do (
                local m = matches.Item[i]
                local id = (m.Groups.Item[1]).Value
                if findItem ids id == 0 do (
                    append ids id
                    append found #(trimLeft (trimRight (decode.HtmlDecode (m.Groups.Item[2]).Value)), id)
                )
            )
            #(#ok, found)
        ) catch (
            lastError = "Network error: " + (getCurrentException())
            #(#error, #())
        )
    ),

    -- ============================
    -- DOWNLOADS (Google Drive, public links)
    -- ============================

    fn downloadDrive fileId dstPath = (
        this.downloadUrl ("https://drive.usercontent.google.com/download?id=" + fileId + "&export=download&confirm=t") dstPath
    ),

    -- Writes a download response to dstPath (through a .part file); false with lastError set
    -- for an HTTP error or an HTML page instead of the file
    fn saveResponse resp dstPath = (
        if not resp.IsSuccessStatusCode do (
            lastError = "Download failed (HTTP " + (statusOf resp) as string + ")"
            return false
        )
        local mediaType = if resp.Content.Headers.ContentType != undefined then resp.Content.Headers.ContentType.MediaType else ""
        -- An HTML page instead of a file means the link is not public or the quota is exceeded
        if matchPattern mediaType pattern:"text/html*" do (
            lastError = "Google Drive returned a web page instead of the file (link not public or download quota exceeded)."
            return false
        )
        local tmp = dstPath + ".part"
        try (
            local bytes = (resp.Content.ReadAsByteArrayAsync()).Result
            (dotNetClass "System.IO.File").WriteAllBytes tmp bytes
            if doesFileExist dstPath do deleteFile dstPath
            renameFile tmp dstPath
        ) catch (
            if doesFileExist tmp do deleteFile tmp
            lastError = "Could not save " + (filenameFromPath dstPath) + ": " + (getCurrentException())
            false
        )
    ),

    fn downloadUrl url dstPath = (
        if doesFileExist dstPath do return true
        try (
            local resp = (dl.GetAsync url).Result
            local saved = saveResponse resp dstPath
            resp.Dispose()
            saved
        ) catch (
            lastError = "Download failed: " + (getCurrentException())
            false
        )
    ),

    -- Several downloads at once: jobs = #(#(url, dstPath), ...). All requests are started first,
    -- then collected; GetAsync completes only when the whole body is in memory. Failures are
    -- logged and leave the file missing.
    fn downloadMany jobs = (
        -- Locals declared up front: locals inside loops/try trip 3ds Max 2022 ("Bad free thunk")
        local tasks = #()
        local saved, resp
        for j in jobs do append tasks (try (dl.GetAsync j[1]) catch (undefined))
        for k = 1 to jobs.count do (
            saved = false
            if tasks[k] != undefined do saved = try (
                resp = tasks[k].Result
                saved = saveResponse resp jobs[k][2]
                resp.Dispose()
                saved
            ) catch (
                lastError = "Download failed: " + (getCurrentException())
                false
            )
            if not saved do format "Physicl Hub Browser: % - %\n" (filenameFromPath jobs[k][2]) lastError
        )
    ),

    -- Cache names include the Drive id, so a file replaced on the Hub is fetched again
    -- Gallery thumbnail: Drive renders a ~320px copy server side, so a 100 MB preview costs ~60 KB.
    -- Cached once per Drive id (the gallery downloads missing ones with downloadMany);
    -- later openings read only the local file.
    -- Card titles may contain characters Windows does not allow in file names ("Dark Red / Brown Brick")
    fn safeName title = (dotNetClass "System.Text.RegularExpressions.Regex").Replace title "[\\\\/:*?\"<>|]" "_",
    -- Package cache limit: downloaded packages (Hub zips/.max, ambientCG texture sets) live in
    -- <cache>\packages. Every use marks its folder as just used; when the folder grows past
    -- cacheLimitMB the least recently used packages are deleted (never the one in use). Imported
    -- textures are copied next to the scene, so a deleted package only means a new download later.
    cacheLimitMB = 5120,
    fn dirSize d = (
        local total = 0
        try (for f in ((dotNetObject "System.IO.DirectoryInfo" d).GetFiles "*.*" (dotNetClass "System.IO.SearchOption").AllDirectories) do total += f.Length) catch ()
        total
    ),
    fn prunePackages keep:"" = (
        -- Locals declared up front ("Bad free thunk", see downloadMany)
        local root = cacheDir + "packages", dirs = #(), total = 0, limit, s, oldest, oi, k
        if not doesDirectoryExist root do return 0
        for d in ((dotNetObject "System.IO.DirectoryInfo" root).GetDirectories()) do (
            s = dirSize d.FullName
            total += s
            append dirs #(d.FullName, d.LastWriteTimeUtc.Ticks, s)
        )
        limit = cacheLimitMB * 1048576.0
        k = 0
        while total > limit and dirs.count > 0 do (
            oi = 0
            for i = 1 to dirs.count do
                if (dirs[i][1] + "\\") != keep and dirs[i][1] != keep and (oi == 0 or dirs[i][2] < dirs[oi][2]) do oi = i
            if oi == 0 then dirs = #() else (
                oldest = dirs[oi]
                try ((dotNetClass "System.IO.Directory").Delete oldest[1] true; total -= oldest[3]; k += 1) catch ()
                deleteItem dirs oi
            )
        )
        if k > 0 do format "Physicl Hub Browser: cache over % MB, removed % old package(s)\n" cacheLimitMB k
        k
    ),
    -- Marks a package folder as just used and keeps the cache under its limit; returns dir
    fn usePackage dir = (
        try ((dotNetClass "System.IO.Directory").SetLastWriteTimeUtc dir ((dotNetClass "System.DateTime").UtcNow)) catch ()
        try (prunePackages keep:dir) catch ()
        dir
    ),

    fn previewPath title fileId = cacheDir + "thumbs\\" + (safeName title) + "_" + (safeName fileId) + ".png",

    -- ============================
    -- AMBIENTCG (ambientcg.com): the "ambientCG" library is read live from its public API, no
    -- login and no Hub cards. Its items use "acg:<assetId>" as preview and package id. All assets
    -- are CC0 (free for commercial use, no credit needed). The API is run by one person, so every
    -- call has a timeout and a clear error.
    -- ============================
    ambientApi = "https://ambientcg.com/api/v3/assets",
    ambientRes = "4K-PNG", -- texture set downloaded on import (4096 px PNG by the spec, ~100-250 MB per material)

    fn isAmbient i = (
        i != undefined and i >= 1 and i <= libraries.count and libraries[i].count >= 2 and libraries[i][2] == #ambientcg
    ),

    -- "acg:Bricks076C" -> "Bricks076C"; undefined for Drive ids
    fn ambientId fileId = (
        if classOf fileId == String and fileId.count > 4 and (substring fileId 1 4) == "acg:" then substring fileId 5 -1 else undefined
    ),

    -- Category from the asset id: "PavingStones036" -> "Paving Stones"
    fn ambientCategory id = (
        local rx = dotNetClass "System.Text.RegularExpressions.Regex"
        local m = rx.Match id "^[A-Za-z]+?(?=[0-9]|$)"
        local s = if m.Success and m.Value != "" then m.Value else id
        rx.Replace s "(?<=[a-z])(?=[A-Z])" " "
    ),

    -- Every material: #(#ok, items, categories) | #(#error, #(), #())
    -- item = #(assetId, "acg:<id>", "acg:<id>", category index, "", #(widthCm, heightCm))
    -- categories = #(#(name, #ambientcg), ...) sorted by name
    fn fetchAmbient = (
        -- Locals declared up front ("Bad free thunk", see downloadMany)
        local found = #(), names = #(), items = #()
        local offset = 0, total = 1, failed = false
        local js, t, root, raw, list, a, id, d, w, h, cat
        lastError = ""
        try (
            js = dotNetObject "System.Web.Script.Serialization.JavaScriptSerializer"
            js.MaxJsonLength = 2147483647
            while offset < total and not failed do (
                t = dl.GetStringAsync (ambientApi + "?type=material&sort=alphabet&limit=500&offset=" + (offset as string) + "&include=dimensions")
                if not (t.Wait 30000) then (
                    lastError = "ambientcg.com did not answer within 30 s."
                    failed = true
                ) else (
                    root = js.DeserializeObject t.Result
                    total = root.Item["totalResults"]
                    raw = root.Item["assets"]
                    list = if classOf raw == Array then raw else (for i = 0 to raw.Length - 1 collect raw.GetValue i)
                    if list.count == 0 do total = 0
                    for a in list do (
                        id = a.Item["id"]
                        w = 0
                        h = 0
                        if a.ContainsKey "dimensions" do (
                            d = a.Item["dimensions"]
                            if d != undefined do (
                                if d.ContainsKey "width" do w = d.Item["width"]
                                if d.ContainsKey "height" do h = d.Item["height"]
                            )
                        )
                        cat = ambientCategory id
                        appendIfUnique names cat
                        append found #(id, cat, w, h)
                    )
                    offset += list.count
                )
            )
        ) catch (
            lastError = "ambientcg.com: " + (getCurrentException())
            failed = true
        )
        if failed or found.count == 0 do (
            if lastError == "" do lastError = "ambientcg.com returned no materials."
            return #(#error, #(), #())
        )
        sort names
        for f in found do
            append items #(f[1], "acg:" + f[1], "acg:" + f[1], findItem names f[2], "", #(f[3], f[4]))
        #(#ok, items, (for n in names collect #(n, #ambientcg)))
    ),

    -- Downloads and unpacks the texture set of an asset (cached); the folder, or undefined
    fn getAmbientPackage id = (
        local base = cacheDir + "packages\\acg_" + (safeName id) + "_" + ambientRes
        local zip = base + ".zip"
        local dir = base + "\\"
        local ok = false
        if doesDirectoryExist dir do return (usePackage dir)
        makeDir (cacheDir + "packages") all:true
        if not (downloadUrl ("https://ambientcg.com/get?file=" + id + "_" + ambientRes + ".zip") zip) do return undefined
        try (
            (dotNetClass "System.IO.Compression.ZipFile").ExtractToDirectory zip dir
            deleteFile zip
            ok = true
        ) catch (
            lastError = "Could not unpack " + (filenameFromPath zip) + ": " + (getCurrentException())
            try ((dotNetClass "System.IO.Directory").Delete dir true) catch ()
            try (deleteFile zip) catch ()
        )
        if ok then (usePackage dir) else undefined
    ),

    fn previewUrl fileId = (
        local a = ambientId fileId
        if a != undefined then
            "https://acg-media.struffelproductions.com/file/ambientCG-Web/media/thumbnail/256-JPG-242424/" + a + ".jpg"
        else "https://drive.google.com/thumbnail?id=" + fileId + "&sz=w320"
    ),

    -- Downloads and unpacks the background package; returns the folder or undefined
    fn getPackage title fileId stamp:"" = (
        local base = cacheDir + "packages\\" + (safeName title) + "_" + fileId
        if stamp != undefined and stamp != "" do base += "_" + stamp
        local zip = base + ".zip"
        local dir = base + "\\"
        if doesDirectoryExist dir do return (usePackage dir)
        if not (downloadDrive fileId zip) do return undefined
        -- The card's file can also be a bare .max (no zip, no textures): 3ds Max scenes are OLE
        -- compound files (D0 CF 11 E0), zips start with "PK". A .max goes into the package folder
        -- under the card title, so the import finds it like a zipped one.
        local fs, head = #(), stored = false
        try (
            fs = (dotNetClass "System.IO.File").OpenRead zip
            head = #(fs.ReadByte(), fs.ReadByte(), fs.ReadByte(), fs.ReadByte())
            fs.Close()
        ) catch (try (fs.Close()) catch ())
        if head.count == 4 and head[1] == 0xD0 and head[2] == 0xCF and head[3] == 0x11 and head[4] == 0xE0 do (
            try (
                makeDir dir all:true
                (dotNetClass "System.IO.File").Move zip (dir + (safeName title) + ".max")
                stored = true
            ) catch (
                lastError = "Could not store the .max file: " + (getCurrentException())
                try ((dotNetClass "System.IO.Directory").Delete dir true) catch ()
                try (deleteFile zip) catch ()
            )
            return (if stored then (usePackage dir) else undefined)
        )
        if not (head.count == 4 and head[1] == 0x50 and head[2] == 0x4B) do (
            lastError = "The card's file is neither a zip nor a .max file."
            try (deleteFile zip) catch ()
            return undefined
        )
        try (
            (dotNetClass "System.IO.Compression.ZipFile").ExtractToDirectory zip dir
            deleteFile zip
            usePackage dir
        ) catch (
            lastError = "Could not unpack " + (filenameFromPath zip) + ": " + (getCurrentException())
            try ((dotNetClass "System.IO.Directory").Delete dir true) catch ()
            undefined
        )
    ),

    fn findFiles dir pattern = (
        local opt = (dotNetClass "System.IO.SearchOption").AllDirectories
        (dotNetClass "System.IO.Directory").GetFiles dir pattern opt
    ),

    -- ============================
    -- SELF UPDATE
    -- Google Sheet "Physicl Hub Browser" (public, read as CSV): columns version, mzp_link, date, notes.
    -- The row with the highest version that has a link is the latest release; mzp_link is a Drive
    -- link to the .mzp (or to a zip holding it).
    -- ============================

    -- -1 / 0 / 1 for "1.2.10" vs "1.2.11"
    fn compareVersions a b = (
        local pa = filterString a "."
        local pb = filterString b "."
        local na, nb
        for i = 1 to (amax pa.count pb.count) do (
            na = if i <= pa.count then (try (pa[i] as integer) catch (0)) else 0
            nb = if i <= pb.count then (try (pb[i] as integer) catch (0)) else 0
            if na == undefined do na = 0
            if nb == undefined do nb = 0
            if na < nb do return -1
            if na > nb do return 1
        )
        0
    ),

    -- #(version, link) of the latest release, or undefined (no answer within 5 s, no rows)
    fn latestRelease = (
        -- Locals declared up front ("Bad free thunk", see downloadMany)
        local t, h, f, v, l
        local text = try (
            t = dl.GetStringAsync ("https://docs.google.com/spreadsheets/d/" + updateSheet + "/export?format=csv&gid=0")
            if t.Wait 5000 then t.Result else undefined
        ) catch (undefined)
        if text == undefined do return undefined
        local lines = filterString text "\r\n"
        if lines.count < 2 do return undefined
        local head = filterString lines[1] "," splitEmptyTokens:true
        local cv = 0, cl = 0
        for i = 1 to head.count do (
            h = toLower (trimLeft (trimRight head[i]))
            if h == "version" do cv = i
            if h == "mzp_link" do cl = i
        )
        if cv == 0 or cl == 0 do return undefined
        local best = undefined
        for k = 2 to lines.count do (
            f = filterString lines[k] "," splitEmptyTokens:true
            if f.count >= (amax cv cl) do (
                v = trimLeft (trimRight f[cv])
                l = trimLeft (trimRight f[cl])
                if v != "" and l != "" and (best == undefined or compareVersions v best[1] > 0) do best = #(v, l)
            )
        )
        best
    ),

    -- Downloads the release and runs its installer (which copies the files into userMacros).
    -- Returns true, or false with lastError set.
    fn installUpdate link version = (
        local fid = driveId link
        if fid == undefined do (lastError = "The update link is not a Google Drive link: " + link; return false)
        local dir = cacheDir + "update_" + version + "\\"
        try ((dotNetClass "System.IO.Directory").Delete dir true) catch ()
        local pkg = cacheDir + "update_" + version + ".zip"
        if doesFileExist pkg do deleteFile pkg
        if not (downloadDrive fid pkg) do return false
        local zf = dotNetClass "System.IO.Compression.ZipFile"
        local inst
        try (
            zf.ExtractToDirectory pkg dir
            deleteFile pkg
            -- a zip may hold the .mzp itself (Notion "last version" link); an .mzp is a zip too
            for m in (findFiles dir "*.mzp") do zf.ExtractToDirectory m (dir + "mzp\\")
            inst = findFiles dir "Install_PhysiclHubBrowser.ms"
            if inst.count == 0 do (lastError = "The update package has no Install_PhysiclHubBrowser.ms."; return false)
            fileIn inst[1]
            true
        ) catch (
            lastError = "Update failed: " + (getCurrentException())
            false
        )
    )
)

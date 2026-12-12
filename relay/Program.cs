using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Xml.Linq;

// ============================================================================
// DlnaRelay - a small DLNA media server + push controller for a music folder.
//
//   serve : announces the folder on the home network (UPnP/DLNA) so Roku
//           Media Player, smart TVs and other DLNA players can browse it
//           and pull songs from it.
//   push  : finds DLNA players (renderers) on the network and tells one of
//           them to play this folder's songs, in order (an .xspf playlist
//           in the folder, if there is one, sets the order). The files are
//           served by this same program.
//   both  : serve + push console. This is the default.
//
// No external packages. SSDP over UDP multicast, a small hand-rolled HTTP
// server (so Windows never asks for URL reservations), SOAP for the UPnP
// actions. Plain .NET 8.
// ============================================================================

string baseDir = AppContext.BaseDirectory;
string configPath = Path.Combine(baseDir, "dlna-relay.json");

// ---- persistent identity (a media server should keep its UUID) ----
string uuid;
try
{
    var cfg = File.Exists(configPath)
        ? JsonSerializer.Deserialize<Dictionary<string, string>>(File.ReadAllText(configPath))
        : null;
    uuid = cfg != null && cfg.TryGetValue("uuid", out var u) && !string.IsNullOrWhiteSpace(u)
        ? u : Guid.NewGuid().ToString();
}
catch { uuid = Guid.NewGuid().ToString(); }
try
{
    File.WriteAllText(configPath,
        JsonSerializer.Serialize(new Dictionary<string, string> { ["uuid"] = uuid }));
}
catch { /* identity just will not persist; harmless */ }

// ---- arguments / menu ----
string mode = "both";
string? folderArg = null;
int port = 8899;
foreach (var a in args)
{
    if (a is "serve" or "push" or "both") mode = a;
    else if (int.TryParse(a, out var p)) port = p;
    else if (Directory.Exists(a)) folderArg = a;
}

Console.WriteLine("DlnaRelay - serve this computer's music to the TVs on your network");
Console.WriteLine();

string folder;
if (folderArg != null) folder = Path.GetFullPath(folderArg);
else
{
    Console.Write("Music folder [" + Directory.GetCurrentDirectory() + "]: ");
    var typed = Console.ReadLine();
    folder = string.IsNullOrWhiteSpace(typed) ? Directory.GetCurrentDirectory() : Path.GetFullPath(typed.Trim());
}
if (!Directory.Exists(folder))
{
    Console.WriteLine("That folder does not exist: " + folder);
    return;
}
if (folderArg == null && args.Length == 0)
{
    Console.WriteLine("Mode:  1 = Serve only    2 = Serve + Push    3 = Quit");
    Console.Write("Pick [2]: ");
    var pick = Console.ReadLine();
    if (pick == "1") mode = "serve";
    else if (pick == "3") return;
    else mode = "both";
}

var library = new Library(folder);
Console.WriteLine($"Library: {library.TrackCount} audio file(s) in {folder}");
string localIp = NetHelp.LocalIp();
var server = new MediaServer(library, uuid, localIp, port);
var ssdp = new Ssdp(uuid, localIp, port, server.FriendlyName);
server.Start();
ssdp.Start();
Console.WriteLine($"Serving as \"{server.FriendlyName}\"");
Console.WriteLine($"  On this machine : http://127.0.0.1:{port}/description.xml");
Console.WriteLine($"  On the network  : http://{localIp}:{port}/description.xml");
Console.WriteLine("Look for it in Roku Media Player or your TV's media / DLNA input.");
Console.WriteLine();

if (mode == "serve")
{
    Console.WriteLine("Serving. Press Q then Enter to stop.");
    while ((Console.ReadLine() ?? "").Trim().ToLowerInvariant() != "q") { }
    return;
}

// ---- push mode: find a renderer and play the library on it ----
var push = new PushController(library, localIp, port);
await push.RunAsync();

// ============================================================================
static class NetHelp
{
    public static string LocalIp()
    {
        try
        {
            using var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            s.Connect("8.8.8.8", 65530);
            return ((IPEndPoint)s.LocalEndPoint!).Address.ToString();
        }
        catch
        {
            foreach (var ip in Dns.GetHostEntry(Dns.GetHostName()).AddressList)
                if (ip.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ip))
                    return ip.ToString();
            return "127.0.0.1";
        }
    }

    public static string Xml(string s) => s
        .Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;")
        .Replace("\"", "&quot;").Replace("'", "&apos;");

    public static string UrlEncodePath(string relPath) =>
        string.Join("/", relPath.Split('/').Select(Uri.EscapeDataString));

    public static string MimeFor(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".mp3" => "audio/mpeg",
        ".m4a" => "audio/mp4",
        ".ogg" or ".oga" => "audio/ogg",
        ".flac" => "audio/flac",
        ".wav" => "audio/wav",
        ".aac" => "audio/aac",
        _ => "application/octet-stream",
    };

    public static string ProtocolInfoFor(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".mp3" => "http-get:*:audio/mpeg:DLNA.ORG_PN=MP3;DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000",
        ".m4a" => "http-get:*:audio/mp4:DLNA.ORG_PN=AAC_ISO_320;DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000",
        ".flac" => "http-get:*:audio/flac:DLNA.ORG_PN=FLAC;DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000",
        _ => "http-get:*:" + MimeFor(path) + ":*",
    };
}

// ============================================================================
sealed class Track
{
    public required string RelPath;      // forward slashes, relative to root
    public required string FullPath;
    public required string Title;        // file name without extension
    public long Size;
    public string DirRel => RelPath.Contains('/') ? RelPath[..RelPath.LastIndexOf('/')] : "";
}

sealed class Library
{
    static readonly string[] AudioExts = { ".mp3", ".m4a", ".ogg", ".oga", ".flac", ".wav", ".aac" };
    public string Root { get; }
    public List<Track> Tracks { get; } = new();
    public List<string> Dirs { get; } = new();   // relative dir paths, "" excluded
    public int TrackCount => Tracks.Count;

    public Library(string root)
    {
        Root = Path.GetFullPath(root);
        foreach (var f in Directory.EnumerateFiles(Root, "*", SearchOption.AllDirectories))
        {
            if (!AudioExts.Contains(Path.GetExtension(f).ToLowerInvariant())) continue;
            var rel = Path.GetRelativePath(Root, f).Replace('\\', '/');
            Tracks.Add(new Track
            {
                RelPath = rel,
                FullPath = f,
                Title = Path.GetFileNameWithoutExtension(f),
                Size = new FileInfo(f).Length,
            });
        }
        Tracks.Sort((a, b) => string.Compare(a.RelPath, b.RelPath, StringComparison.OrdinalIgnoreCase));
        Dirs = Tracks.Select(t => t.DirRel).Where(d => d.Length > 0)
                     .Distinct().OrderBy(d => d, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public List<string> ChildDirs(string dirRel) => Dirs
        .Where(d => ParentOf(d) == dirRel)
        .OrderBy(d => d, StringComparer.OrdinalIgnoreCase).ToList();

    public List<Track> TracksIn(string dirRel) =>
        Tracks.Where(t => t.DirRel == dirRel).ToList();

    public int ChildCount(string dirRel) => ChildDirs(dirRel).Count + TracksIn(dirRel).Count;

    static string ParentOf(string rel) => rel.Contains('/') ? rel[..rel.LastIndexOf('/')] : "";

    public Track? ByRel(string rel) => Tracks.FirstOrDefault(t => t.RelPath == rel);

    // Push order: the first .xspf in the folder sets it, else name order.
    public List<Track> PushOrder()
    {
        var xspf = Directory.EnumerateFiles(Root, "*.xspf", SearchOption.TopDirectoryOnly).FirstOrDefault();
        if (xspf == null) return Tracks;
        try
        {
            var doc = XDocument.Load(xspf);
            XNamespace ns = "http://xspf.org/ns/0/";
            var ordered = new List<Track>();
            foreach (var loc in doc.Descendants(ns + "location"))
            {
                var name = Uri.UnescapeDataString(loc.Value.Trim());
                var fileName = name.Split('/', '\\').Last();
                var hit = Tracks.FirstOrDefault(t =>
                    t.RelPath.EndsWith("/" + fileName, StringComparison.OrdinalIgnoreCase) ||
                    t.RelPath.Equals(fileName, StringComparison.OrdinalIgnoreCase));
                if (hit != null && !ordered.Contains(hit)) ordered.Add(hit);
            }
            foreach (var t in Tracks) if (!ordered.Contains(t)) ordered.Add(t);
            return ordered.Count > 0 ? ordered : Tracks;
        }
        catch { return Tracks; }
    }

    // ---- DIDL-Lite ----
    public string DidlFor(Track t, string baseUrl)
    {
        var sb = new StringBuilder();
        sb.Append("<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">");
        AppendItem(sb, t, baseUrl);
        sb.Append("</DIDL-Lite>");
        return sb.ToString();
    }

    void AppendItem(StringBuilder sb, Track t, string baseUrl)
    {
        sb.Append($"<item id=\"f:{NetHelp.Xml(t.RelPath)}\" parentID=\"{(t.DirRel.Length == 0 ? "0" : "d:" + NetHelp.Xml(t.DirRel))}\" restricted=\"1\">");
        sb.Append($"<dc:title>{NetHelp.Xml(t.Title)}</dc:title>");
        sb.Append("<upnp:class>object.item.audioItem.musicTrack</upnp:class>");
        sb.Append($"<res protocolInfo=\"{NetHelp.Xml(NetHelp.ProtocolInfoFor(t.RelPath))}\" size=\"{t.Size}\">");
        sb.Append(NetHelp.Xml(baseUrl + "/media/" + NetHelp.UrlEncodePath(t.RelPath)));
        sb.Append("</res></item>");
    }

    void AppendContainer(StringBuilder sb, string dirRel, string parentId)
    {
        var name = dirRel.Length == 0 ? "Music" : dirRel.Split('/').Last();
        sb.Append($"<container id=\"{(dirRel.Length == 0 ? "0" : "d:" + NetHelp.Xml(dirRel))}\" parentID=\"{parentId}\" restricted=\"1\" childCount=\"{ChildCount(dirRel)}\">");
        sb.Append($"<dc:title>{NetHelp.Xml(name)}</dc:title>");
        sb.Append("<upnp:class>object.container.storageFolder</upnp:class></container>");
    }

    // Returns (didl, numberReturned, totalMatches)
    public (string, int, int) Browse(string objectId, string flag, int start, int count, string baseUrl)
    {
        var elements = new List<Action<StringBuilder>>();
        if (flag == "BrowseMetadata")
        {
            if (objectId == "0") elements.Add(sb => AppendContainer(sb, "", "-1"));
            else if (objectId.StartsWith("d:"))
            {
                var rel = objectId[2..];
                elements.Add(sb => AppendContainer(sb, rel, ParentOf(rel).Length == 0 ? "0" : "d:" + ParentOf(rel)));
            }
            else if (objectId.StartsWith("f:"))
            {
                var t = ByRel(objectId[2..]);
                if (t != null) elements.Add(sb => AppendItem(sb, t, baseUrl));
            }
        }
        else
        {
            string dirRel = objectId == "0" ? "" : objectId.StartsWith("d:") ? objectId[2..] : "";
            foreach (var d in ChildDirs(dirRel)) { var dd = d; elements.Add(sb => AppendContainer(sb, dd, objectId)); }
            foreach (var t in TracksIn(dirRel)) { var tt = t; elements.Add(sb => AppendItem(sb, tt, baseUrl)); }
        }
        int total = elements.Count;
        var page = elements.Skip(start);
        if (count > 0) page = page.Take(count);
        var pageList = page.ToList();
        var sb = new StringBuilder();
        sb.Append("<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">");
        foreach (var e in pageList) e(sb);
        sb.Append("</DIDL-Lite>");
        return (sb.ToString(), pageList.Count, total);
    }
}

// ============================================================================
// The HTTP face of the server: device description, service descriptions,
// the ContentDirectory Browse action, ConnectionManager GetProtocolInfo,
// and the audio files themselves (with Range support for seeking).
// Hand-rolled on TcpListener so Windows never demands URL reservations.
// ============================================================================
sealed class MediaServer
{
    readonly Library _lib;
    readonly string _uuid, _ip;
    readonly int _port;
    TcpListener? _listener;
    public string FriendlyName => "DlnaRelay - " + new DirectoryInfo(_lib.Root).Name;
    public string BaseUrl => $"http://{_ip}:{_port}";

    public MediaServer(Library lib, string uuid, string ip, int port)
    { _lib = lib; _uuid = uuid; _ip = ip; _port = port; }

    public void Start()
    {
        _listener = new TcpListener(IPAddress.Any, _port);
        _listener.Start();
        _ = Task.Run(AcceptLoop);
    }

    async Task AcceptLoop()
    {
        while (true)
        {
            TcpClient client;
            try { client = await _listener!.AcceptTcpClientAsync(); }
            catch { return; }
            _ = Task.Run(() => Handle(client));
        }
    }

    async Task Handle(TcpClient client)
    {
        using (client)
        {
            try
            {
                client.ReceiveTimeout = 15000;
                var stream = client.GetStream();
                var (head, rest) = await ReadHead(stream);
                if (head == null) return;
                var lines = head.Split("\r\n");
                var first = lines[0].Split(' ');
                if (first.Length < 2) return;
                string method = first[0].ToUpperInvariant();
                string rawPath = first[1];
                var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (var line in lines.Skip(1))
                {
                    int c = line.IndexOf(':');
                    if (c > 0) headers[line[..c].Trim()] = line[(c + 1)..].Trim();
                }
                int contentLength = headers.TryGetValue("Content-Length", out var cl) && int.TryParse(cl, out var n) ? n : 0;
                byte[] body = rest;
                while (body.Length < contentLength)
                {
                    var buf = new byte[contentLength - body.Length];
                    int r = await stream.ReadAsync(buf, 0, buf.Length);
                    if (r <= 0) break;
                    body = body.Concat(buf.Take(r)).ToArray();
                }
                var path = Uri.UnescapeDataString(rawPath.Split('?')[0]);

                if (method == "GET" && path == "/description.xml")
                    await SendText(stream, DescriptionXml(), "text/xml; charset=\"utf-8\"");
                else if (method == "GET" && path == "/cds.xml")
                    await SendText(stream, CdsScpd(), "text/xml; charset=\"utf-8\"");
                else if (method == "GET" && path == "/cm.xml")
                    await SendText(stream, CmScpd(), "text/xml; charset=\"utf-8\"");
                else if (method == "POST" && path == "/cds/control")
                    await HandleCdsControl(stream, headers, body);
                else if (method == "POST" && path == "/cm/control")
                    await HandleCmControl(stream, headers, body);
                else if ((method == "GET" || method == "HEAD") && path.StartsWith("/media/"))
                    await ServeMedia(stream, method, path["/media/".Length..], headers);
                else
                    await SendStatus(stream, 404, "Not Found");
            }
            catch { /* a player hung up mid-request; normal */ }
        }
    }

    static async Task<(string?, byte[])> ReadHead(NetworkStream stream)
    {
        var data = new List<byte>();
        var buf = new byte[8192];
        while (data.Count < 65536)
        {
            int r = await stream.ReadAsync(buf, 0, buf.Length);
            if (r <= 0) return (null, Array.Empty<byte>());
            data.AddRange(buf.Take(r));
            var text = Encoding.ASCII.GetString(data.ToArray());
            int idx = text.IndexOf("\r\n\r\n", StringComparison.Ordinal);
            if (idx >= 0)
                return (text[..idx], data.Skip(idx + 4).ToArray());
        }
        return (null, Array.Empty<byte>());
    }

    static async Task SendRaw(NetworkStream stream, string head, byte[] body)
    {
        var hb = Encoding.ASCII.GetBytes(head);
        await stream.WriteAsync(hb, 0, hb.Length);
        if (body.Length > 0) await stream.WriteAsync(body, 0, body.Length);
        await stream.FlushAsync();
    }

    static Task SendText(NetworkStream stream, string text, string contentType)
    {
        var body = Encoding.UTF8.GetBytes(text);
        return SendRaw(stream,
            $"HTTP/1.1 200 OK\r\nContent-Type: {contentType}\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n", body);
    }

    static Task SendStatus(NetworkStream stream, int code, string phrase) =>
        SendRaw(stream, $"HTTP/1.1 {code} {phrase}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", Array.Empty<byte>());

    // ---- device + service descriptions ----
    string DescriptionXml() => $@"<?xml version=""1.0"" encoding=""utf-8""?>
<root xmlns=""urn:schemas-upnp-org:device-1-0"" xmlns:dlna=""urn:schemas-dlna-org:device-1-0"">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType>
    <friendlyName>{NetHelp.Xml(FriendlyName)}</friendlyName>
    <manufacturer>DlnaRelay</manufacturer>
    <modelName>DlnaRelay</modelName>
    <modelNumber>1.0</modelNumber>
    <UDN>uuid:{_uuid}</UDN>
    <dlna:X_DLNADOC>DMS-1.50</dlna:X_DLNADOC>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:ContentDirectory</serviceId>
        <SCPDURL>/cds.xml</SCPDURL>
        <controlURL>/cds/control</controlURL>
        <eventSubURL>/cds/events</eventSubURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId>
        <SCPDURL>/cm.xml</SCPDURL>
        <controlURL>/cm/control</controlURL>
        <eventSubURL>/cm/events</eventSubURL>
      </service>
    </serviceList>
  </device>
</root>";

    static string CdsScpd() => @"<?xml version=""1.0"" encoding=""utf-8""?>
<scpd xmlns=""urn:schemas-upnp-org:service-1-0"">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <actionList>
    <action>
      <name>Browse</name>
      <argumentList>
        <argument><name>ObjectID</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_ObjectID</relatedStateVariable></argument>
        <argument><name>BrowseFlag</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_BrowseFlag</relatedStateVariable></argument>
        <argument><name>Filter</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Filter</relatedStateVariable></argument>
        <argument><name>StartingIndex</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Index</relatedStateVariable></argument>
        <argument><name>RequestedCount</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
        <argument><name>SortCriteria</name><direction>in</direction><relatedStateVariable>A_ARG_TYPE_SortCriteria</relatedStateVariable></argument>
        <argument><name>Result</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Result</relatedStateVariable></argument>
        <argument><name>NumberReturned</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
        <argument><name>TotalMatches</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_Count</relatedStateVariable></argument>
        <argument><name>UpdateID</name><direction>out</direction><relatedStateVariable>A_ARG_TYPE_UpdateID</relatedStateVariable></argument>
      </argumentList>
    </action>
  </actionList>
  <serviceStateTable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_ObjectID</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_BrowseFlag</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_Filter</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_Index</name><dataType>ui4</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_Count</name><dataType>ui4</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_SortCriteria</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_Result</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""no""><name>A_ARG_TYPE_UpdateID</name><dataType>ui4</dataType></stateVariable>
    <stateVariable sendEvents=""yes""><name>SystemUpdateID</name><dataType>ui4</dataType></stateVariable>
  </serviceStateTable>
</scpd>";

    static string CmScpd() => @"<?xml version=""1.0"" encoding=""utf-8""?>
<scpd xmlns=""urn:schemas-upnp-org:service-1-0"">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <actionList>
    <action>
      <name>GetProtocolInfo</name>
      <argumentList>
        <argument><name>Source</name><direction>out</direction><relatedStateVariable>SourceProtocolInfo</relatedStateVariable></argument>
        <argument><name>Sink</name><direction>out</direction><relatedStateVariable>SinkProtocolInfo</relatedStateVariable></argument>
      </argumentList>
    </action>
  </actionList>
  <serviceStateTable>
    <stateVariable sendEvents=""yes""><name>SourceProtocolInfo</name><dataType>string</dataType></stateVariable>
    <stateVariable sendEvents=""yes""><name>SinkProtocolInfo</name><dataType>string</dataType></stateVariable>
  </serviceStateTable>
</scpd>";

    // ---- SOAP actions ----
    static string SoapArg(string body, string name)
    {
        var m = Regex.Match(body, $"<{name}>(.*?)</{name}>", RegexOptions.Singleline);
        if (!m.Success) return "";
        return System.Net.WebUtility.HtmlDecode(m.Groups[1].Value).Trim();
    }

    async Task HandleCdsControl(NetworkStream stream, Dictionary<string, string> headers, byte[] bodyBytes)
    {
        var body = Encoding.UTF8.GetString(bodyBytes);
        string objectId = SoapArg(body, "ObjectID");
        string flag = SoapArg(body, "BrowseFlag");
        int start = int.TryParse(SoapArg(body, "StartingIndex"), out var s) ? s : 0;
        int count = int.TryParse(SoapArg(body, "RequestedCount"), out var c) ? c : 0;
        var (didl, returned, total) = _lib.Browse(objectId, flag, start, count, BaseUrl);
        string resp = $@"<?xml version=""1.0"" encoding=""utf-8""?>
<s:Envelope xmlns:s=""http://schemas.xmlsoap.org/soap/envelope/"" s:encodingStyle=""http://schemas.xmlsoap.org/soap/encoding/"">
  <s:Body>
    <u:BrowseResponse xmlns:u=""urn:schemas-upnp-org:service:ContentDirectory:1"">
      <Result>{NetHelp.Xml(didl)}</Result>
      <NumberReturned>{returned}</NumberReturned>
      <TotalMatches>{total}</TotalMatches>
      <UpdateID>1</UpdateID>
    </u:BrowseResponse>
  </s:Body>
</s:Envelope>";
        await SendText(stream, resp, "text/xml; charset=\"utf-8\"");
    }

    async Task HandleCmControl(NetworkStream stream, Dictionary<string, string> headers, byte[] bodyBytes)
    {
        var source = string.Join(",", new[] { ".mp3", ".m4a", ".flac", ".ogg", ".wav" }
            .Select(e => NetHelp.ProtocolInfoFor("x" + e)));
        string resp = $@"<?xml version=""1.0"" encoding=""utf-8""?>
<s:Envelope xmlns:s=""http://schemas.xmlsoap.org/soap/envelope/"" s:encodingStyle=""http://schemas.xmlsoap.org/soap/encoding/"">
  <s:Body>
    <u:GetProtocolInfoResponse xmlns:u=""urn:schemas-upnp-org:service:ConnectionManager:1"">
      <Source>{NetHelp.Xml(source)}</Source>
      <Sink></Sink>
    </u:GetProtocolInfoResponse>
  </s:Body>
</s:Envelope>";
        await SendText(stream, resp, "text/xml; charset=\"utf-8\"");
    }

    // ---- the music itself ----
    async Task ServeMedia(NetworkStream stream, string method, string relEncoded, Dictionary<string, string> headers)
    {
        var rel = relEncoded.Replace('/', Path.DirectorySeparatorChar);
        var full = Path.GetFullPath(Path.Combine(_lib.Root, rel));
        if (!full.StartsWith(_lib.Root, StringComparison.OrdinalIgnoreCase) || !File.Exists(full))
        { await SendStatus(stream, 404, "Not Found"); return; }

        var info = new FileInfo(full);
        long len = info.Length, from = 0, to = len - 1;
        bool partial = false;
        if (headers.TryGetValue("Range", out var range))
        {
            var m = Regex.Match(range, @"bytes=(\d*)-(\d*)");
            if (m.Success)
            {
                if (m.Groups[1].Value.Length > 0) from = long.Parse(m.Groups[1].Value);
                if (m.Groups[2].Value.Length > 0) to = long.Parse(m.Groups[2].Value);
                if (from > to || from >= len) { await SendStatus(stream, 416, "Requested Range Not Satisfiable"); return; }
                to = Math.Min(to, len - 1);
                partial = true;
            }
        }
        long count = to - from + 1;
        var head = new StringBuilder();
        head.Append(partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n");
        head.Append($"Content-Type: {NetHelp.MimeFor(full)}\r\n");
        head.Append($"Content-Length: {count}\r\n");
        head.Append("Accept-Ranges: bytes\r\n");
        if (partial) head.Append($"Content-Range: bytes {from}-{to}/{len}\r\n");
        head.Append("transferMode.dlna.org: Streaming\r\n");
        head.Append("Connection: close\r\n\r\n");
        var hb = Encoding.ASCII.GetBytes(head.ToString());
        await stream.WriteAsync(hb, 0, hb.Length);
        if (method == "HEAD") return;
        using var fs = new FileStream(full, FileMode.Open, FileAccess.Read, FileShare.Read);
        fs.Seek(from, SeekOrigin.Begin);
        var buf = new byte[65536];
        long remaining = count;
        while (remaining > 0)
        {
            int r = await fs.ReadAsync(buf, 0, (int)Math.Min(buf.Length, remaining));
            if (r <= 0) break;
            await stream.WriteAsync(buf, 0, r);
            remaining -= r;
        }
        await stream.FlushAsync();
    }
}

// ============================================================================
// SSDP: how players find the server, and how the push controller finds
// players. Multicast UDP on 239.255.255.250:1900.
// ============================================================================
sealed class Ssdp
{
    readonly string _uuid, _ip, _friendly;
    readonly int _port;
    UdpClient? _udp;
    static readonly IPAddress Mcast = IPAddress.Parse("239.255.255.250");
    string Location => $"http://{_ip}:{_port}/description.xml";

    public Ssdp(string uuid, string ip, int port, string friendly)
    { _uuid = uuid; _ip = ip; _port = port; _friendly = friendly; }

    (string nt, string usn)[] Targets() => new[]
    {
        ("upnp:rootdevice", $"uuid:{_uuid}::upnp:rootdevice"),
        ($"uuid:{_uuid}", $"uuid:{_uuid}"),
        ("urn:schemas-upnp-org:device:MediaServer:1", $"uuid:{_uuid}::urn:schemas-upnp-org:device:MediaServer:1"),
        ("urn:schemas-upnp-org:service:ContentDirectory:1", $"uuid:{_uuid}::urn:schemas-upnp-org:service:ContentDirectory:1"),
        ("urn:schemas-upnp-org:service:ConnectionManager:1", $"uuid:{_uuid}::urn:schemas-upnp-org:service:ConnectionManager:1"),
    };

    public void Start()
    {
        _udp = new UdpClient();
        _udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        _udp.Client.Bind(new IPEndPoint(IPAddress.Any, 1900));
        try { _udp.JoinMulticastGroup(Mcast, IPAddress.Parse(_ip)); }
        catch { try { _udp.JoinMulticastGroup(Mcast); } catch { } }
        _ = Task.Run(ListenLoop);
        _ = Task.Run(AnnounceLoop);
    }

    async Task AnnounceLoop()
    {
        for (int burst = 0; burst < 3; burst++) { SendAlive(); await Task.Delay(400); }
        while (true) { await Task.Delay(TimeSpan.FromMinutes(5)); SendAlive(); }
    }

    void SendAlive()
    {
        if (_udp == null) return;
        foreach (var (nt, usn) in Targets())
        {
            string msg = "NOTIFY * HTTP/1.1\r\n" +
                         "HOST: 239.255.255.250:1900\r\n" +
                         "CACHE-CONTROL: max-age=1800\r\n" +
                         $"LOCATION: {Location}\r\n" +
                         $"NT: {nt}\r\n" +
                         "NTS: ssdp:alive\r\n" +
                         "SERVER: Windows/10 UPnP/1.0 DlnaRelay/1.0\r\n" +
                         $"USN: {usn}\r\n\r\n";
            var bytes = Encoding.ASCII.GetBytes(msg);
            try { _udp.Send(bytes, bytes.Length, new IPEndPoint(Mcast, 1900)); } catch { }
        }
    }

    async Task ListenLoop()
    {
        while (true)
        {
            UdpReceiveResult res;
            try { res = await _udp!.ReceiveAsync(); }
            catch { return; }
            var text = Encoding.ASCII.GetString(res.Buffer);
            if (!text.StartsWith("M-SEARCH")) continue;
            var st = Regex.Match(text, @"(?im)^ST:\s*(.+?)\s*$").Groups[1].Value;
            if (string.IsNullOrEmpty(st)) continue;
            foreach (var (nt, usn) in Targets())
            {
                if (st != "ssdp:all" && st != nt) continue;
                string resp = "HTTP/1.1 200 OK\r\n" +
                              "CACHE-CONTROL: max-age=1800\r\n" +
                              "EXT:\r\n" +
                              $"LOCATION: {Location}\r\n" +
                              "SERVER: Windows/10 UPnP/1.0 DlnaRelay/1.0\r\n" +
                              $"ST: {nt}\r\n" +
                              $"USN: {usn}\r\n\r\n";
                var bytes = Encoding.ASCII.GetBytes(resp);
                try { _udp.Send(bytes, bytes.Length, res.RemoteEndPoint); } catch { }
                await Task.Delay(Random.Shared.Next(50, 300));
            }
        }
    }

    // ---- discovery, for the push controller ----
    public sealed record FoundRenderer(string Name, string Location, string AvtControlUrl, string Udn);

    public static async Task<List<FoundRenderer>> DiscoverRenderers(int waitMs = 3500)
    {
        var found = new Dictionary<string, string>(); // location -> usn
        using var udp = new UdpClient();
        udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        udp.Client.Bind(new IPEndPoint(IPAddress.Any, 0));
        string search = "M-SEARCH * HTTP/1.1\r\n" +
                        "HOST: 239.255.255.250:1900\r\n" +
                        "MAN: \"ssdp:discover\"\r\n" +
                        "MX: 2\r\n" +
                        "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n";
        var bytes = Encoding.ASCII.GetBytes(search);
        try
        {
            for (int i = 0; i < 2; i++)
                await udp.SendAsync(bytes, bytes.Length, new IPEndPoint(Mcast, 1900));
        }
        catch { return new List<FoundRenderer>(); }   // network blocks discovery; degrade, never crash
        using var cts = new CancellationTokenSource(waitMs);
        try
        {
            while (!cts.IsCancellationRequested)
            {
                var res = await udp.ReceiveAsync(cts.Token);
                var text = Encoding.ASCII.GetString(res.Buffer);
                var loc = Regex.Match(text, @"(?im)^LOCATION:\s*(.+?)\s*$").Groups[1].Value;
                var usn = Regex.Match(text, @"(?im)^USN:\s*(.+?)\s*$").Groups[1].Value;
                if (loc.Length > 0 && !found.ContainsKey(loc)) found[loc] = usn;
            }
        }
        catch (OperationCanceledException) { }

        var results = new List<FoundRenderer>();
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(4) };
        foreach (var (loc, usn) in found)
        {
            try
            {
                var xml = await http.GetStringAsync(loc);
                var doc = XDocument.Parse(xml);
                XNamespace u = "urn:schemas-upnp-org:device-1-0";
                var device = doc.Descendants(u + "device").First();
                string name = device.Element(u + "friendlyName")?.Value ?? loc;
                string udn = device.Element(u + "UDN")?.Value ?? usn;
                var avt = device.Descendants(u + "service").FirstOrDefault(s =>
                    (string?)s.Element(u + "serviceType") == "urn:schemas-upnp-org:service:AVTransport:1");
                if (avt == null) continue;
                string control = avt.Element(u + "controlURL")?.Value ?? "";
                string abs = new Uri(new Uri(loc), control).ToString();
                results.Add(new FoundRenderer(name, loc, abs, udn));
            }
            catch { /* a device answered SSDP but its description is unreachable; skip it */ }
        }
        return results;
    }
}

// ============================================================================
// The push controller: pick a renderer, then play the library on it in
// order. Polls the renderer's state to advance tracks. Keys: N next,
// P pause/resume, S stop, Q quit.
// ============================================================================
sealed class PushController
{
    readonly Library _lib;
    readonly string _ip;
    readonly int _port;
    readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(6) };
    Ssdp.FoundRenderer? _renderer;
    List<Track> _queue = new();
    int _index = -1;
    bool _wantPlaying;
    bool _paused;
    bool _quit;

    public PushController(Library lib, string ip, int port) { _lib = lib; _ip = ip; _port = port; }
    string MediaBase => $"http://{_ip}:{_port}";

    public async Task RunAsync()
    {
        Console.WriteLine("Looking for players (Roku, smart TVs) on the network...");
        var renderers = await Ssdp.DiscoverRenderers();
        if (renderers.Count == 0)
        {
            Console.WriteLine("No DLNA players answered. On a Roku, the Roku Media Player");
            Console.WriteLine("channel is the player; most smart TVs answer when they are on.");
            Console.WriteLine("The server half is still running - press Q then Enter to stop it,");
            Console.WriteLine("or start this again once a TV is on.");
            while ((Console.ReadLine() ?? "").Trim().ToLowerInvariant() != "q") { }
            return;
        }
        for (int i = 0; i < renderers.Count; i++)
            Console.WriteLine($"  {i + 1}. {renderers[i].Name}");
        Console.Write($"Pick a player [1]: ");
        var pick = Console.ReadLine();
        int sel = int.TryParse(pick, out var v) && v >= 1 && v <= renderers.Count ? v - 1 : 0;
        _renderer = renderers[sel];

        _queue = _lib.PushOrder();
        if (_queue.Count == 0) { Console.WriteLine("No audio files to push."); return; }
        Console.WriteLine($"Pushing {_queue.Count} track(s) to {_renderer.Name}.");
        Console.WriteLine("Keys:  N = next track   P = pause / resume   S = stop   Q = quit");
        await PlayIndex(0);
        _ = Task.Run(PollLoop);
        while (!_quit)
        {
            var key = Console.ReadKey(intercept: true).KeyChar;
            switch (char.ToLowerInvariant(key))
            {
                case 'n': await PlayIndex(_index + 1); break;
                case 'p':
                    if (_paused) { await SendAction("Play", "<Speed>1</Speed>"); _paused = false; _wantPlaying = true; }
                    else { await SendAction("Pause", ""); _paused = true; }
                    break;
                case 's': _wantPlaying = false; await SendAction("Stop", ""); break;
                case 'q': _quit = true; _wantPlaying = false; await SendAction("Stop", ""); break;
            }
        }
    }

    async Task PlayIndex(int i)
    {
        if (i < 0) i = 0;
        if (i >= _queue.Count)
        {
            Console.WriteLine("End of the list. Stopping.");
            _wantPlaying = false;
            await SendAction("Stop", "");
            return;
        }
        _index = i;
        var t = _queue[i];
        string url = MediaBase + "/media/" + NetHelp.UrlEncodePath(t.RelPath);
        string didl = _lib.DidlFor(t, MediaBase);
        string args = $"<CurrentURI>{NetHelp.Xml(url)}</CurrentURI><CurrentURIMetaData>{NetHelp.Xml(didl)}</CurrentURIMetaData>";
        if (await SendAction("SetAVTransportURI", args))
        {
            await SendAction("Play", "<Speed>1</Speed>");
            _wantPlaying = true; _paused = false;
            Console.WriteLine($"  [{i + 1}/{_queue.Count}] {t.Title}");
        }
        else Console.WriteLine($"  The player refused track {i + 1} ({t.Title}).");
    }

    async Task PollLoop()
    {
        string lastState = "";
        while (!_quit)
        {
            await Task.Delay(2000);
            if (!_wantPlaying || _paused || _renderer == null) continue;
            var state = await GetTransportState();
            if (state == null) continue;
            if (state == "STOPPED" && lastState is "PLAYING" or "TRANSITIONING")
            {
                await PlayIndex(_index + 1);
                lastState = "";
            }
            else lastState = state;
        }
    }

    async Task<string?> GetTransportState()
    {
        var body = await Soap("GetTransportInfo", "");
        if (body == null) return null;
        var m = Regex.Match(body, "<CurrentTransportState>(.*?)</CurrentTransportState>");
        return m.Success ? m.Groups[1].Value : null;
    }

    async Task<bool> SendAction(string action, string argsXml) => await Soap(action, argsXml) != null;

    async Task<string?> Soap(string action, string argsXml)
    {
        if (_renderer == null) return null;
        string envelope = "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
            "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
            $"<s:Body><u:{action} xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID>{argsXml}</u:{action}></s:Body></s:Envelope>";
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Post, _renderer.AvtControlUrl);
            req.Headers.Add("SOAPACTION", $"\"urn:schemas-upnp-org:service:AVTransport:1#{action}\"");
            req.Content = new StringContent(envelope, Encoding.UTF8, "text/xml");
            using var resp = await _http.SendAsync(req);
            var text = await resp.Content.ReadAsStringAsync();
            return resp.IsSuccessStatusCode ? text : null;
        }
        catch { return null; }
    }
}

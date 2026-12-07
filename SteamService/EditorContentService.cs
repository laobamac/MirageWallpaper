//
//  EditorContentService.cs
//  Mirage Wallpaper
//
//  Created on 2026/10/28.
//  Copyright © 2026 王孝慈. All rights reserved.
//

using SteamKit2;
using SteamKit2.CDN;

namespace MirageSteamService;

internal sealed record EditorDepot(uint DepotId, string ManifestId);
internal sealed record EditorCompatibility(string Version, string Branch, Dictionary<string, string> SourceHashes,
    EditorDepot[] Depots);

internal sealed class EditorContentService(SteamSession session, ProtocolWriter writer)
{
    private sealed record Depot(uint Id, ulong ManifestId, byte[] Key);
    private sealed record Entry(Depot Depot, DepotManifest.FileData File, string InstallPath);
    private sealed record Plan(string Id, string SteamId, long Epoch, DateTime Created,
        EditorCompatibility Compatibility, Entry[] Files, long DownloadBytes, long InstalledBytes);
    private Plan? prepared;

    internal static string InstallPath(string name)
    {
        var normalized = name.Replace('\\', '/');
        return normalized.StartsWith("distribution/", StringComparison.OrdinalIgnoreCase)
            ? normalized["distribution/".Length..] : normalized;
    }

    public async Task<object> PrepareAsync(EditorCompatibility compatibility, CancellationToken token)
    {
        prepared = null;
        if (compatibility.Branch != "public" || string.IsNullOrWhiteSpace(compatibility.Version) ||
            compatibility.Depots is not { Length: > 0 } ||
            compatibility.Depots.Any(depot => depot.DepotId == 0 || !ulong.TryParse(depot.ManifestId, out var id) || id == 0) ||
            compatibility.Depots.Select(depot => depot.DepotId).Distinct().Count() != compatibility.Depots.Length ||
            compatibility.SourceHashes == null || compatibility.SourceHashes.Count < 2 ||
            !compatibility.SourceHashes.ContainsKey("bin/wallpaperui.exe") ||
            !compatibility.SourceHashes.ContainsKey("ui/dist/scripts/scripts.js") ||
            compatibility.SourceHashes.Any(pair => pair.Value.Length != 64 || !pair.Value.All(Uri.IsHexDigit)))
            throw new ServiceException("INVALID_EDITOR_CATALOG", "The editor compatibility catalog is invalid.");
        var steamId = await session.RequireEditorOwnershipAsync(token).ConfigureAwait(false);
        var epoch = session.LicenseEpoch;
        var app = await session.GetAppInfoAsync(token).ConfigureAwait(false);
        var files = new Dictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
        using var cdn = new Client(session.Client);
        using var cancellation = token.Register(cdn.Dispose);
        foreach (var selected in compatibility.Depots)
        {
            var id = selected.DepotId;
            var info = app.KeyValues["depots"][id.ToString(System.Globalization.CultureInfo.InvariantCulture)];
            var os = info["config"]["oslist"].Value;
            if (info.Children.Count == 0 || info["config"]["realm"].Value == "steamchina" ||
                (!string.IsNullOrEmpty(os) && !os.Split(',').Contains("windows")) ||
                info["dlcappid"].AsUnsignedInteger() != 0 || info["depotfromapp"].AsUnsignedInteger() != 0)
                throw new ServiceException("INVALID_EDITOR_CATALOG", "The pinned editor depot does not belong to the supported application layout.");
            var manifestId = ulong.Parse(selected.ManifestId, System.Globalization.CultureInfo.InvariantCulture);
            Console.Error.WriteLine($"Editor source: version={compatibility.Version}, depot={id}, manifest={manifestId}");
            var key = await session.Apps.GetDepotDecryptionKey(id, SteamSession.AppId).ToTask().WaitAsync(token).ConfigureAwait(false);
            if (key.Result != EResult.OK) throw new ServiceException("CONTENT_ACCESS_DENIED", "Steam denied access to Wallpaper Engine files.");
            var code = await session.Content.GetManifestRequestCode(id, SteamSession.AppId, manifestId, compatibility.Branch).WaitAsync(token).ConfigureAwait(false);
            if (code == 0) throw new ServiceException("EDITOR_SNAPSHOT_UNAVAILABLE", "Steam denied access to the pinned editor content snapshot.");
            DepotManifest? manifest = null;
            for (var attempt = 0; attempt < 4; attempt++)
            {
                var server = await session.GetDownloadServerAsync(id, attempt, token).ConfigureAwait(false);
                try
                {
                    manifest = await cdn.DownloadManifestAsync(id, manifestId, code, server.Server, key.DepotKey, cdnAuthToken: server.Token).WaitAsync(token).ConfigureAwait(false);
                    break;
                }
                catch (Exception) when (!token.IsCancellationRequested && attempt < 3)
                {
                    session.ReportDownloadServerFailure(id, server.Server.Host);
                    await Task.Delay(500 * (attempt + 1), token).ConfigureAwait(false);
                }
            }
            if (manifest?.Files == null || manifest.DepotID != id || manifest.ManifestGID != manifestId)
                throw new ServiceException("EMPTY_MANIFEST", "Steam did not return the pinned Wallpaper Engine manifest.");
            var depot = new Depot(id, manifestId, key.DepotKey);
            foreach (var file in manifest.Files)
            {
                if (file.Flags.HasFlag(EDepotFileFlag.Symlink)) throw new ServiceException("UNSAFE_PATH", "A Steam file is a symbolic link.");
                if (file.Flags.HasFlag(EDepotFileFlag.Directory)) continue;
                var name = InstallPath(file.FileName);
                if (!files.ContainsKey(name) || file.FileName.Replace('\\', '/').StartsWith("distribution/", StringComparison.OrdinalIgnoreCase))
                    files[name] = new Entry(depot, file, name);
            }
        }
        if (compatibility.SourceHashes.Keys.Any(path => !files.ContainsKey(path)))
        {
            var related = files.Keys.Where(path => path.Contains("wallpaperui", StringComparison.OrdinalIgnoreCase) || path.Contains("scripts", StringComparison.OrdinalIgnoreCase)).Take(15);
            Console.Error.WriteLine($"Editor manifest layout: {files.Count} files; candidates: {string.Join(", ", related)}; depot keys: {string.Join(", ", app.KeyValues["depots"].Children.Select(item => item.Name))}");
            throw new ServiceException("EDITOR_LAYOUT_UNSUPPORTED", "Steam did not return the expected editor file paths.");
        }
        session.EnsureEditorAccount(steamId, epoch);
        var entries = files.OrderBy(pair => compatibility.SourceHashes.ContainsKey(pair.Key) ? 0 : 1)
            .ThenBy(pair => pair.Key, StringComparer.Ordinal).Select(pair => pair.Value).ToArray();
        var plan = new Plan(Guid.NewGuid().ToString("N"), steamId, epoch, DateTime.UtcNow, compatibility, entries,
            entries.Sum(item => item.File.Chunks.Sum(chunk => (long)chunk.CompressedLength)),
            entries.Sum(item => checked((long)item.File.TotalSize)));
        prepared = plan;
        return new { planId = plan.Id, steamId, version = compatibility.Version, plan.DownloadBytes, plan.InstalledBytes,
            depots = entries.Select(item => new { depotId = item.Depot.Id, manifestId = item.Depot.ManifestId.ToString() }).Distinct().ToArray() };
    }

    public async Task<WorkshopDownloader.DownloadResult> DownloadAsync(string taskId, string planId, string outputRoot, CancellationToken token)
    {
        var plan = prepared;
        if (plan == null || plan.Id != planId || DateTime.UtcNow - plan.Created > TimeSpan.FromMinutes(30))
            throw new ServiceException("EDITOR_PLAN_EXPIRED", "Please check the editor installation size again.");
        session.EnsureEditorAccount(plan.SteamId, plan.Epoch);
        var root = Path.GetFullPath(outputRoot);
        Directory.CreateDirectory(root);
        WorkshopDownloader.ValidateNoLinks(root, token);
        var targets = plan.Files.Select(item => (Entry: item, Path: WorkshopDownloader.ResolveContainedPath(root, item.InstallPath))).ToArray();
        using var cdn = new Client(session.Client);
        using var cancellation = token.Register(cdn.Dispose);
        using var progress = new DownloadProgressTracker(writer, taskId);
        writer.DownloadState(taskId, "validating", totalBytes: plan.DownloadBytes);
        var files = targets.Select(target => new EditorDownloadFile(target.Entry.Depot.Id, target.Entry.Depot.Key,
            target.Entry.File, target.Entry.InstallPath, target.Path,
            plan.Compatibility.SourceHashes.GetValueOrDefault(target.Entry.InstallPath))).ToArray();
        var queue = new EditorDownloadQueue(progress,
            (file, chunk, ct) => DownloadChunkAsync(plan, cdn, progress, file, chunk, ct));
        await queue.RunAsync(files, token).ConfigureAwait(false);
        progress.Stop();
        session.EnsureEditorAccount(plan.SteamId, plan.Epoch);
        WorkshopDownloader.ValidateNoLinks(root, token);
        var allowed = targets.Select(item => item.Path).ToHashSet(StringComparer.Ordinal);
        foreach (var path in Directory.EnumerateFiles(root, "*", SearchOption.AllDirectories))
        {
            token.ThrowIfCancellationRequested();
            if (!allowed.Contains(path)) File.Delete(path);
        }
        return new WorkshopDownloader.DownloadResult(plan.DownloadBytes, root);
    }

    private async Task DownloadChunkAsync(Plan plan, Client cdn, DownloadProgressTracker progress,
        EditorDownloadFile file, DepotManifest.ChunkData chunk, CancellationToken token)
    {
        for (var attempt = 0; ; attempt++)
        {
            token.ThrowIfCancellationRequested();
            session.EnsureEditorAccount(plan.SteamId, plan.Epoch);
            var server = await session.GetDownloadServerAsync(file.DepotId, attempt, token).ConfigureAwait(false);
            using var transfer = progress.BeginTransfer(chunk.CompressedLength, file.InstallPath);
            DownloadContext.Current.Value = transfer;
            try
            {
                var buffer = new byte[chunk.UncompressedLength];
                var count = await cdn.DownloadDepotChunkAsync(file.DepotId, chunk, server.Server, buffer, file.DepotKey, cdnAuthToken: server.Token).WaitAsync(token).ConfigureAwait(false);
                if (count != buffer.Length || DepotChunk.AdlerHash(buffer) != chunk.Checksum)
                    throw new IOException("Steam chunk validation failed.");
                using var handle = File.OpenHandle(file.Path, FileMode.Open, FileAccess.Write, FileShare.ReadWrite, FileOptions.Asynchronous | FileOptions.RandomAccess);
                await RandomAccess.WriteAsync(handle, buffer, checked((long)chunk.Offset), token).ConfigureAwait(false);
                transfer.Complete();
                session.ReportDownloadServerSuccess(server.Server.Host);
                break;
            }
            catch (Exception) when (!token.IsCancellationRequested && attempt < 3)
            {
                session.ReportDownloadServerFailure(file.DepotId, server.Server.Host);
                await Task.Delay(500 * (attempt + 1), token).ConfigureAwait(false);
            }
            finally { DownloadContext.Current.Value = null; }
        }
    }
}

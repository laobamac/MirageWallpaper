//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

using System.Collections.Concurrent;
using System.Diagnostics.CodeAnalysis;
using System.Runtime.InteropServices;
using System.Runtime.Loader;
using System.Text.Json;
using MirageSteamService;
using ProtoBuf;
using SteamKit2;
using SteamKit2.Authentication;
using SteamKit2.Internal;
using SteamKit2.WebUI.Internal;

if (args.Length >= 1 && args[0] == "--self-check")
{
    RunSelfCheck();
    Environment.Exit(0);
}

ParentWatch.Start();

if (args.Length >= 2 && args[0] == "--exec-assembly")
{
    var assembly = AssemblyLoadContext.Default.LoadFromAssemblyPath(Path.GetFullPath(args[1]));
    var entryPoint = assembly.EntryPoint ?? throw new InvalidOperationException("Assembly has no entry point.");
    var result = entryPoint.Invoke(null, entryPoint.GetParameters().Length == 0 ? null : new object[] { args[2..] });
    var exitCode = Environment.ExitCode;
    if (result is Task<int> taskInt) exitCode = await taskInt.ConfigureAwait(false);
    else if (result is Task task) { await task.ConfigureAwait(false); exitCode = Environment.ExitCode; }
    else if (result is int code) exitCode = code;
    Environment.Exit(exitCode);
}

var writer = new ProtocolWriter();
await using var session = new SteamSession(writer);
var downloader = new WorkshopDownloader(session, writer);
var editor = new EditorContentService(session, writer);
var downloads = new ConcurrentDictionary<string, DownloadOperation>();
CancellationTokenSource? authenticationCancellation = null;
Task? authenticationTask = null;
Task? editorRequestTask = null;
CancellationTokenSource? editorRequestCancellation = null;
var jsonOptions = new JsonSerializerOptions { PropertyNameCaseInsensitive = true };
var running = true;

while (running)
{
    var line = await Console.In.ReadLineAsync().ConfigureAwait(false);
    if (line == null) break;
    ServiceCommand? command;
    try
    {
        command = JsonSerializer.Deserialize<ServiceCommand>(line, jsonOptions);
    }
    catch (Exception error)
    {
        writer.Response(null, false, error.Message);
        continue;
    }
    if (command == null || string.IsNullOrWhiteSpace(command.Command))
    {
        writer.Response(command?.RequestId, false, "Invalid command.", "INVALID_COMMAND");
        continue;
    }

    switch (command.Command)
    {
        case "hello":
            writer.Send(new { type = "hello", requestId = command.RequestId, version = "1.0.0", maxConcurrentDownloads = 3 });
            break;
        case "ping":
            writer.Send(new { type = "pong", requestId = command.RequestId });
            break;
        case "restoreSession":
            if (string.IsNullOrWhiteSpace(command.Username) || string.IsNullOrWhiteSpace(command.RefreshToken))
            {
                writer.AuthState("loggedOut");
                writer.Response(command.RequestId, false, "No persisted Steam session was provided.", "NO_SAVED_SESSION");
                break;
            }
            await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
            authenticationCancellation = new CancellationTokenSource();
            var restoreCancellation = authenticationCancellation;
            writer.Response(command.RequestId, true);
            authenticationTask = RunAuthenticationAsync(
                () => session.LoginWithRefreshTokenAsync(command.Username, command.RefreshToken, command.LoginId.GetValueOrDefault(), restoreCancellation.Token),
                writer,
                restoreCancellation.Token);
            break;
        case "loginPassword":
            if (string.IsNullOrWhiteSpace(command.Username) || string.IsNullOrWhiteSpace(command.Password))
            {
                writer.Response(command.RequestId, false, "Steam username and password are required.", "MISSING_CREDENTIALS");
                break;
            }
            await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
            authenticationCancellation = new CancellationTokenSource();
            var passwordCancellation = authenticationCancellation;
            writer.Response(command.RequestId, true);
            authenticationTask = RunAuthenticationAsync(
                () => session.LoginWithPasswordAsync(command.Username, command.Password, command.GuardData, command.LoginId.GetValueOrDefault(), passwordCancellation.Token),
                writer,
                passwordCancellation.Token);
            break;
        case "loginQr":
            await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
            authenticationCancellation = new CancellationTokenSource();
            var qrCancellation = authenticationCancellation;
            writer.Response(command.RequestId, true);
            authenticationTask = RunAuthenticationAsync(
                () => session.LoginWithQrAsync(command.LoginId.GetValueOrDefault(), qrCancellation.Token),
                writer,
                qrCancellation.Token);
            break;
        case "useGuardCode":
            writer.Response(command.RequestId, session.UseGuardCode());
            break;
        case "submitChallenge":
            writer.Response(command.RequestId, !string.IsNullOrWhiteSpace(command.Code) && session.SubmitChallenge(command.Code), "No authentication challenge is waiting for a code.", "NO_AUTH_CHALLENGE");
            break;
        case "cancelLogin":
            await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
            authenticationCancellation = null;
            authenticationTask = null;
            writer.AuthState(session.IsLoggedIn ? "loggedIn" : "loggedOut", session.IsLoggedIn ? session.AccountName : null, steamId: session.IsLoggedIn ? session.SteamId : null);
            writer.Response(command.RequestId, true);
            break;
        case "listSubscriptions":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            var subscriptionStart = Math.Max(0, command.StartIndex ?? 0);
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                var page = await session.GetSubscriptionsAsync(subscriptionStart, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new
                {
                    total = page.TotalResults,
                    startIndex = page.StartIndex,
                    items = page.Files.Select(file => new
                    {
                        workshopId = file.PublishedFileId.ToString(),
                        subscribedAt = file.SubscribedAt,
                        updatedAt = file.UpdatedAt,
                        contentHash = file.ContentHash.ToString(),
                        fileSize = file.FileSize,
                        appId = file.AppId
                    })
                });
            }).ConfigureAwait(false);
            break;
        case "listFavorites":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            var favoritesStart = Math.Max(0, command.StartIndex ?? 0);
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                var page = await session.GetFavoritesAsync(favoritesStart, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new
                {
                    total = page.TotalResults,
                    startIndex = page.StartIndex,
                    nextStartIndex = page.NextStartIndex,
                    workshopIds = page.PublishedFileIds.Select(id => id.ToString())
                });
            }).ConfigureAwait(false);
            break;
        case "favorite":
        case "unfavorite":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (!TryWorkshopId(command.WorkshopId, out var favoriteId))
            {
                writer.Response(command.RequestId, false, "The workshop identifier is invalid.", "INVALID_WORKSHOP_ID");
                break;
            }
            var favorite = command.Command == "favorite";
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                await session.SetFavoriteAsync(favoriteId, favorite, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new
                {
                    workshopId = favoriteId.ToString(),
                    favorited = favorite
                });
            }).ConfigureAwait(false);
            break;
        case "checkSubscriptionStates":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            var subscriptionIds = ParseWorkshopIds(command.WorkshopIds);
            if (subscriptionIds.Count == 0 && command.WorkshopIds?.Count > 0)
            {
                writer.Response(command.RequestId, false, "Subscription identifiers are invalid.", "INVALID_WORKSHOP_ID");
                break;
            }
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                var states = await session.GetSubscriptionStatesAsync(subscriptionIds, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new
                {
                    items = subscriptionIds.Select(workshopId => new
                    {
                        workshopId = workshopId.ToString(),
                        subscribed = states.TryGetValue(workshopId, out var subscribed) && subscribed
                    })
                });
            }).ConfigureAwait(false);
            break;
        case "subscribe":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (!TryWorkshopId(command.WorkshopId, out var subscribeId))
            {
                writer.Response(command.RequestId, false, "The workshop identifier is invalid.", "INVALID_WORKSHOP_ID");
                break;
            }
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                await session.SubscribeAsync(subscribeId, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new { workshopId = subscribeId.ToString(), subscribed = true });
            }).ConfigureAwait(false);
            break;
        case "unsubscribe":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (!TryWorkshopId(command.WorkshopId, out var unsubscribeId))
            {
                writer.Response(command.RequestId, false, "The workshop identifier is invalid.", "INVALID_WORKSHOP_ID");
                break;
            }
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                await session.UnsubscribeAsync(unsubscribeId, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new { workshopId = unsubscribeId.ToString(), subscribed = false });
            }).ConfigureAwait(false);
            break;
        case "getComments":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (!TryWorkshopId(command.WorkshopId, out var commentWorkshopId) || !TryWorkshopId(command.CreatorSteamId, out var commentCreatorSteamId))
            {
                writer.Response(command.RequestId, false, "Comment parameters are invalid.", "INVALID_COMMENT_REQUEST");
                break;
            }
            var commentStart = Math.Max(0, command.StartIndex ?? 0);
            var commentCount = Math.Clamp(command.Count ?? 30, 1, 50);
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                var page = await session.GetCommentsAsync(commentWorkshopId, commentCreatorSteamId, commentStart, commentCount, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new
                {
                    total = page.TotalCount,
                    canPost = page.CanPost,
                    startIndex = commentStart,
                    nextStartIndex = page.NextStartIndex,
                    items = page.Comments.Select(comment => new
                    {
                        commentId = comment.CommentId.ToString(),
                        authorSteamId = comment.AuthorSteamId.ToString(),
                        timestamp = comment.Timestamp,
                        text = comment.Text,
                        upvotes = comment.Upvotes,
                        hidden = comment.Hidden
                    })
                });
            }).ConfigureAwait(false);
            break;
        case "postComment":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (!TryWorkshopId(command.WorkshopId, out var postWorkshopId) || !TryWorkshopId(command.CreatorSteamId, out var postCreatorSteamId) || string.IsNullOrWhiteSpace(command.Text))
            {
                writer.Response(command.RequestId, false, "Comment parameters are invalid.", "INVALID_COMMENT_REQUEST");
                break;
            }
            await RunRequestAsync(command.RequestId, writer, async cancellationToken =>
            {
                var commentId = await session.PostCommentAsync(postWorkshopId, postCreatorSteamId, command.Text, cancellationToken).ConfigureAwait(false);
                writer.Response(command.RequestId, true, data: new { commentId = commentId.ToString() });
            }).ConfigureAwait(false);
            break;
        case "editorOwnership":
        case "editorPlan":
            if (editorRequestTask is { IsCompleted: false })
            {
                writer.Response(command.RequestId, false, "An editor request is already running.", "EDITOR_REQUEST_BUSY");
                break;
            }
            editorRequestCancellation?.Dispose();
            editorRequestCancellation = new CancellationTokenSource();
            editorRequestTask = RunRequestAsync(command.RequestId, writer, async token =>
            {
                if (command.Command == "editorOwnership")
                {
                    var steamId = await session.RequireEditorOwnershipAsync(token).ConfigureAwait(false);
                    writer.Response(command.RequestId, true, data: new { steamId, owned = true });
                }
                else
                {
                    if (command.EditorCompatibility == null) throw new ServiceException("INVALID_EDITOR_CATALOG", "Editor catalog is missing.");
                    var plan = await editor.PrepareAsync(command.EditorCompatibility, token).ConfigureAwait(false);
                    writer.Response(command.RequestId, true, data: plan);
                }
            }, editorRequestCancellation.Token);
            break;
        case "cancelEditorRequest":
            editorRequestCancellation?.Cancel();
            writer.Response(command.RequestId, true);
            break;
        case "editorDownload":
            if (string.IsNullOrWhiteSpace(command.TaskId) || string.IsNullOrWhiteSpace(command.PlanId) || string.IsNullOrWhiteSpace(command.OutputRoot) || downloads.ContainsKey("editor"))
            {
                writer.Response(command.RequestId, false, "Editor download is busy or invalid.", "INVALID_DOWNLOAD");
                break;
            }
            var editorOperation = new DownloadOperation(new CancellationTokenSource());
            downloads["editor"] = editorOperation;
            writer.Response(command.RequestId, true);
            editorOperation.Task = RunEditorDownloadAsync(command.TaskId, command.PlanId, command.OutputRoot, editorOperation, downloads, editor, writer);
            break;
        case "cancelEditorDownload":
            if (downloads.TryGetValue("editor", out var activeEditor)) activeEditor.Cancel();
            writer.Response(command.RequestId, true);
            break;
        case "download":
            if (!session.IsLoggedIn)
            {
                writer.Response(command.RequestId, false, "The Steam session is not authenticated.", "NOT_AUTHENTICATED");
                break;
            }
            if (string.IsNullOrWhiteSpace(command.TaskId) || string.IsNullOrWhiteSpace(command.WorkshopId) || string.IsNullOrWhiteSpace(command.OutputRoot) || !ulong.TryParse(command.WorkshopId, out var workshopId))
            {
                writer.Response(command.RequestId, false, "Download parameters are invalid.", "INVALID_DOWNLOAD");
                break;
            }
            if (downloads.ContainsKey(command.TaskId))
            {
                writer.Response(command.RequestId, false, "The download task already exists.", "DUPLICATE_DOWNLOAD");
                break;
            }
            var downloadCancellation = new CancellationTokenSource();
            var downloadOperation = new DownloadOperation(downloadCancellation);
            if (!downloads.TryAdd(command.TaskId, downloadOperation))
            {
                downloadOperation.Dispose();
                writer.Response(command.RequestId, false, "The download task could not be created.", "DOWNLOAD_CREATE_FAILED");
                break;
            }
            writer.Response(command.RequestId, true);
            downloadOperation.Task = RunDownloadAsync(command.TaskId, workshopId, command.OutputRoot, downloadOperation, downloads, downloader, writer);
            break;
        case "cancelDownload":
            if (!string.IsNullOrWhiteSpace(command.TaskId) && downloads.TryGetValue(command.TaskId, out var download))
            {
                download.Cancel();
                writer.Response(command.RequestId, true);
            }
            else
            {
                writer.Response(command.RequestId, false, "The download task does not exist.", "DOWNLOAD_NOT_FOUND");
            }
            break;
        case "logout":
            editorRequestCancellation?.Cancel();
            await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
            authenticationCancellation = null;
            authenticationTask = null;
            await StopDownloadsAsync(downloads).ConfigureAwait(false);
            session.Logout();
            writer.Response(command.RequestId, true);
            break;
        case "shutdown":
            writer.Response(command.RequestId, true);
            running = false;
            break;
        default:
            writer.Response(command.RequestId, false, "Unsupported command.", "UNSUPPORTED_COMMAND");
            break;
    }
}

ParentWatch.ExitAfter(TimeSpan.FromSeconds(5));
editorRequestCancellation?.Cancel();
if (editorRequestTask != null)
{
    try { await editorRequestTask.ConfigureAwait(false); } catch { }
}
editorRequestCancellation?.Dispose();
await StopAuthenticationAsync(session, authenticationCancellation, authenticationTask).ConfigureAwait(false);
await StopDownloadsAsync(downloads).ConfigureAwait(false);

static async Task RunAuthenticationAsync(Func<Task> action, ProtocolWriter writer, CancellationToken cancellationToken)
{
    try
    {
        await action().ConfigureAwait(false);
    }
    catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
    {
        writer.AuthState("loggedOut", message: "Authentication was cancelled.", errorCode: "AUTH_CANCELLED");
    }
    catch (OperationCanceledException error)
    {
        writer.AuthState("failed", message: UserMessage(error), errorCode: "AUTH_SERVICE_TEMPORARY");
    }
    catch (AsyncJobFailedException)
    {
        writer.AuthState("failed", message: "Steam authentication service did not complete the request.", errorCode: "AUTH_SERVICE_TEMPORARY");
    }
    catch (AuthenticationException error)
    {
        writer.AuthState("failed", message: $"{error.Message}: {error.Result}", errorCode: "AUTH_FAILED");
    }
    catch (Exception error)
    {
        writer.AuthState("failed", message: UserMessage(error), errorCode: ErrorCode(error));
    }
}

static async Task RunEditorDownloadAsync(string taskId, string planId, string outputRoot, DownloadOperation operation,
    ConcurrentDictionary<string, DownloadOperation> downloads, EditorContentService editor, ProtocolWriter writer)
{
    try
    {
        var result = await editor.DownloadAsync(taskId, planId, outputRoot, operation.Token).ConfigureAwait(false);
        writer.DownloadState(taskId, "completed", result.TotalBytes, result.TotalBytes, outputPath: result.OutputPath);
    }
    catch (OperationCanceledException) when (operation.Token.IsCancellationRequested)
    {
        writer.DownloadState(taskId, "cancelled", errorCode: "DOWNLOAD_CANCELLED");
    }
    catch (Exception error)
    {
        writer.DownloadState(taskId, "failed", message: UserMessage(error), errorCode: ErrorCode(error));
    }
    finally
    {
        downloads.TryRemove("editor", out _);
        operation.Dispose();
    }
}

static async Task RunDownloadAsync(string taskId, ulong workshopId, string outputRoot, DownloadOperation operation, ConcurrentDictionary<string, DownloadOperation> downloads, WorkshopDownloader downloader, ProtocolWriter writer)
{
    try
    {
        var result = await downloader.DownloadAsync(taskId, workshopId, outputRoot, operation.Token).ConfigureAwait(false);
        writer.DownloadState(taskId, "completed", result.TotalBytes, result.TotalBytes, outputPath: result.OutputPath);
    }
    catch (OperationCanceledException) when (operation.Token.IsCancellationRequested)
    {
        writer.DownloadState(taskId, "cancelled", message: "Download was cancelled.", errorCode: "DOWNLOAD_CANCELLED");
    }
    catch (OperationCanceledException error)
    {
        writer.DownloadState(taskId, "failed", message: UserMessage(error), errorCode: "DOWNLOAD_INTERRUPTED");
    }
    catch (Exception error)
    {
        writer.DownloadState(taskId, "failed", message: UserMessage(error), errorCode: ErrorCode(error));
    }
    finally
    {
        downloads.TryRemove(taskId, out _);
        operation.Dispose();
    }
}

static async Task StopAuthenticationAsync(SteamSession session, CancellationTokenSource? cancellation, Task? task)
{
    var wasRunning = task is { IsCompleted: false };
    session.CancelAuthentication();
    try { cancellation?.Cancel(); } catch (AggregateException) { }
    if (task != null)
    {
        try { await task.ConfigureAwait(false); } catch { }
    }
    if (wasRunning && !session.IsLoggedIn)
    {
        try { await session.ResetConnectionAsync().ConfigureAwait(false); } catch { }
    }
    cancellation?.Dispose();
}

static async Task StopDownloadsAsync(ConcurrentDictionary<string, DownloadOperation> downloads)
{
    var active = downloads.Values.ToArray();
    foreach (var operation in active) operation.Cancel();
    if (active.Length == 0) return;
    try { await Task.WhenAll(active.Select(operation => operation.Task)).ConfigureAwait(false); } catch { }
}

static async Task RunRequestAsync(string? requestId, ProtocolWriter writer, Func<CancellationToken, Task> action, CancellationToken externalCancellation = default)
{
    using var cancellation = CancellationTokenSource.CreateLinkedTokenSource(externalCancellation);
    cancellation.CancelAfter(TimeSpan.FromSeconds(60));
    try
    {
        await action(cancellation.Token).ConfigureAwait(false);
    }
    catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
    {
        writer.Response(requestId, false, "Steam request timed out.", "STEAM_REQUEST_FAILED");
    }
    catch (AsyncJobFailedException)
    {
        writer.Response(requestId, false, "Steam did not complete the request.", "STEAM_REQUEST_FAILED");
    }
    catch (Exception error)
    {
        writer.Response(requestId, false, UserMessage(error), ErrorCode(error));
    }
}

static bool TryWorkshopId(string? value, out ulong workshopId)
{
    return ulong.TryParse(value, out workshopId) && workshopId > 0;
}

static List<ulong> ParseWorkshopIds(IEnumerable<string>? values)
{
    if (values == null) return [];
    return values
        .Select(value => ulong.TryParse(value, out var workshopId) ? workshopId : 0)
        .Where(workshopId => workshopId > 0)
        .Distinct()
        .ToList();
}

static string UserMessage(Exception error)
{
    var current = error;
    while (current.InnerException != null && current is AggregateException or IOException) current = current.InnerException;
    return current.Message;
}

static string ErrorCode(Exception error)
{
    var current = error;
    while (current.InnerException != null && current is AggregateException or IOException) current = current.InnerException;
    return current is ServiceException failure ? failure.Code : "UNEXPECTED_ERROR";
}

static void RunSelfCheck()
{
    static void RoundTrip<[DynamicallyAccessedMembers(DynamicallyAccessedMemberTypes.All)] T>(T value) where T : class
    {
        using var stream = new MemoryStream();
        Serializer.Serialize(stream, value);
        stream.Position = 0;
        if (Serializer.Deserialize<T>(stream) == null)
        {
            throw new InvalidOperationException($"Protobuf self-check failed for {typeof(T).Name}.");
        }
    }

    RoundTrip(new SteamKit2.Internal.CMsgProtoBufHeader { steamid = 1, client_sessionid = 1 });
    RoundTrip(new CAuthentication_BeginAuthSessionViaQR_Request { device_friendly_name = "Mirage for macOS" });
    RoundTrip(new CPublishedFile_GetUserFiles_Request { steamid = 1, appid = SteamSession.AppId, page = 1, numperpage = 1, type = "mysubscriptions" });
    RoundTrip(new CPublishedFile_Subscribe_Request { publishedfileid = 1, list_type = 1, appid = (int)SteamSession.AppId, notify_client = true });
    RoundTrip(new CCommunity_GetCommentThread_Request { steamid = 1, comment_thread_type = 1, gidfeature = 1, start = 0, count = 1 });
    RoundTrip(new ContentManifestPayload());
    ParentWatch.Verify();
}

internal sealed class DownloadOperation : IDisposable
{
    private readonly CancellationTokenSource cancellation;
    private readonly object gate = new();
    private bool disposed;

    public DownloadOperation(CancellationTokenSource cancellation)
    {
        this.cancellation = cancellation;
    }

    public CancellationToken Token => cancellation.Token;
    public Task Task { get; set; } = Task.CompletedTask;

    public void Cancel()
    {
        lock (gate)
        {
            if (!disposed)
            {
                try { cancellation.Cancel(); } catch (AggregateException) { }
            }
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            cancellation.Dispose();
        }
    }
}

internal static class ParentWatch
{
    private const string LibSystem = "/usr/lib/libSystem.B.dylib";
    private const short EvfiltProc = -5;
    private const ushort EvAdd = 0x0001;
    private const ushort EvEnable = 0x0004;
    private const ushort EvOneshot = 0x0010;
    private const uint NoteExit = 0x80000000u;
    private const int Eintr = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct Kevent64
    {
        public ulong Ident;
        public short Filter;
        public ushort Flags;
        public uint Fflags;
        public long Data;
        public ulong Udata;
        public ulong Ext0;
        public ulong Ext1;
    }

    [DllImport(LibSystem, EntryPoint = "getppid")]
    private static extern int GetPpid();

    [DllImport(LibSystem, EntryPoint = "kqueue")]
    private static extern int Kqueue();

    [DllImport(LibSystem, EntryPoint = "kevent64", SetLastError = true)]
    private static extern int Kevent64Register(int kq, ref Kevent64 changelist, int nchanges, IntPtr eventlist, int nevents, uint flags, IntPtr timeout);

    [DllImport(LibSystem, EntryPoint = "kevent64", SetLastError = true)]
    private static extern int Kevent64Wait(int kq, IntPtr changelist, int nchanges, ref Kevent64 eventlist, int nevents, uint flags, IntPtr timeout);

    [DllImport(LibSystem, EntryPoint = "close")]
    private static extern int Close(int fd);

    [DllImport(LibSystem, EntryPoint = "_exit")]
    private static extern void NativeExit(int status);

    public static void Start()
    {
        if (!OperatingSystem.IsMacOS()) return;
        var parent = GetPpid();
        if (parent <= 1) return;
        new Thread(() =>
        {
            WaitForParentExit(parent);
            ExitNow();
        }) { IsBackground = true, Name = "parent-watch" }.Start();
    }

    public static void ExitAfter(TimeSpan grace)
    {
        new Thread(() =>
        {
            Thread.Sleep(grace);
            ExitNow();
        }) { IsBackground = true, Name = "exit-deadline" }.Start();
    }

    public static void Verify()
    {
        if (!OperatingSystem.IsMacOS()) return;
        if (GetPpid() <= 0) throw new InvalidOperationException("ParentWatch self-check failed: invalid parent pid.");
        var kq = Kqueue();
        if (kq < 0) throw new InvalidOperationException("ParentWatch self-check failed: kqueue failed.");
        var closed = false;
        try
        {
            var change = new Kevent64
            {
                Ident = (ulong)Environment.ProcessId,
                Filter = EvfiltProc,
                Flags = EvAdd | EvEnable | EvOneshot,
                Fflags = NoteExit
            };
            if (Kevent64Register(kq, ref change, 1, IntPtr.Zero, 0, 0, IntPtr.Zero) != 0)
            {
                throw new InvalidOperationException($"ParentWatch self-check failed: kevent64 failed ({Marshal.GetLastPInvokeError()}).");
            }
            if (Close(kq) != 0) throw new InvalidOperationException("ParentWatch self-check failed: close failed.");
            closed = true;
        }
        finally
        {
            if (!closed) Close(kq);
        }
    }

    private static void WaitForParentExit(int parent)
    {
        var kq = Kqueue();
        if (kq >= 0)
        {
            try
            {
                var change = new Kevent64
                {
                    Ident = (ulong)parent,
                    Filter = EvfiltProc,
                    Flags = EvAdd | EvEnable | EvOneshot,
                    Fflags = NoteExit
                };
                if (Kevent64Register(kq, ref change, 1, IntPtr.Zero, 0, 0, IntPtr.Zero) == 0)
                {
                    if (GetPpid() != parent) return;
                    Kevent64 ev = default;
                    while (true)
                    {
                        var n = Kevent64Wait(kq, IntPtr.Zero, 0, ref ev, 1, 0, IntPtr.Zero);
                        if (n > 0) return;
                        if (n < 0 && Marshal.GetLastPInvokeError() == Eintr) continue;
                        break;
                    }
                }
            }
            finally
            {
                Close(kq);
            }
        }
        while (GetPpid() == parent) Thread.Sleep(500);
    }

    private static void ExitNow()
    {
        if (OperatingSystem.IsMacOS()) NativeExit(0);
        else Environment.Exit(0);
    }
}

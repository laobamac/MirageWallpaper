//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

using SteamKit2.Authentication;

namespace MirageSteamService;

internal sealed class InteractiveAuthenticator : IAuthenticator
{
    private readonly ProtocolWriter writer;
    private readonly CancellationTokenSource mobileWait;
    private readonly object gate = new();
    private TaskCompletionSource<string>? pendingCode;
    private bool cancelled;
    private volatile bool waitingForDeviceConfirmation;

    public bool IsWaitingForDeviceConfirmation => waitingForDeviceConfirmation;
    public CancellationToken MobileWaitToken => mobileWait.Token;
    public bool CodeUnavailable { get; set; }

    public InteractiveAuthenticator(ProtocolWriter writer, CancellationTokenSource mobileWait)
    {
        this.writer = writer;
        this.mobileWait = mobileWait;
    }

    public Task<string> GetDeviceCodeAsync(bool previousCodeWasIncorrect)
    {
        waitingForDeviceConfirmation = false;
        return WaitForCode("mobileCode", previousCodeWasIncorrect ? "Previous mobile authenticator code was rejected." : null);
    }

    public Task<string> GetEmailCodeAsync(string email, bool previousCodeWasIncorrect)
    {
        waitingForDeviceConfirmation = false;
        return WaitForCode("emailCode", previousCodeWasIncorrect ? "Previous email authentication code was rejected." : email);
    }

    public Task<bool> AcceptDeviceConfirmationAsync()
    {
        if (mobileWait.IsCancellationRequested && !CodeUnavailable) return Task.FromResult(false);
        waitingForDeviceConfirmation = true;
        writer.AuthState("waitingMobile", errorCode: CodeUnavailable ? "GUARD_CODE_UNAVAILABLE" : null);
        return Task.FromResult(true);
    }

    public bool UseGuardCode()
    {
        if (!waitingForDeviceConfirmation || mobileWait.IsCancellationRequested) return false;
        try { mobileWait.Cancel(); }
        catch (ObjectDisposedException) { return false; }
        return true;
    }

    public bool Submit(string code)
    {
        TaskCompletionSource<string>? source;
        lock (gate)
        {
            source = pendingCode;
            pendingCode = null;
        }
        return source?.TrySetResult(code) == true;
    }

    public void Cancel()
    {
        waitingForDeviceConfirmation = false;
        TaskCompletionSource<string>? source;
        lock (gate)
        {
            cancelled = true;
            source = pendingCode;
            pendingCode = null;
        }
        source?.TrySetCanceled();
    }

    private Task<string> WaitForCode(string state, string? message)
    {
        var source = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (gate)
        {
            if (cancelled) return Task.FromCanceled<string>(new CancellationToken(canceled: true));
            pendingCode = source;
        }
        writer.AuthState(state, message: message);
        return source.Task;
    }
}

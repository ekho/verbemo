using System.IO;
namespace Verbemo.App;

internal sealed class SessionDeletionController(Func<string, IDisposable?> reserve, Action<string> recycle,
    Func<CancellationToken, Task>? delay = null, Func<string, Task>? beforeRecycle = null) : IDisposable
{
    private sealed record Pending(Guid Id, IDisposable Reservation, CancellationTokenSource Cancellation);
    private readonly Dictionary<string, Pending> pending = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<Task> work = [];
    private readonly Lock gate = new();
    private bool disposed;
    public event EventHandler? Changed;
    public event EventHandler<Exception>? Failed;
    public Task WhenIdle { get { lock(gate) return Task.WhenAll(work.ToArray()); } }
    public bool IsPending(string directory) { lock(gate) return pending.ContainsKey(directory); }

    public void Schedule(string directory) => ScheduleTracked(directory);

    internal Guid? ScheduleTracked(string directory)
    {
        var id = Guid.NewGuid();
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            if (pending.ContainsKey(directory)) return null;
            var reservation = reserve(directory) ?? throw new InvalidOperationException("This meeting is being processed.");
            var entry = new Pending(id, reservation, new CancellationTokenSource());
            pending.Add(directory, entry);
            work.Add(CompleteAsync(directory, entry));
        }
        Changed?.Invoke(this, EventArgs.Empty);
        return id;
    }

    public void Undo(string directory) => TryUndo(directory);

    internal bool TryUndo(string directory, Guid? id = null)
    {
        lock(gate)
        {
            if (!pending.TryGetValue(directory, out var entry) || id != null && id != entry.Id) return false;
            pending.Remove(directory);
            entry.Cancellation.Cancel();
            entry.Reservation.Dispose();
        }
        Changed?.Invoke(this, EventArgs.Empty);
        return true;
    }

    private async Task CompleteAsync(string directory, Pending entry)
    {
        try
        {
            await (delay?.Invoke(entry.Cancellation.Token) ?? Task.Delay(TimeSpan.FromSeconds(6.5), entry.Cancellation.Token)).ConfigureAwait(false);
            lock (gate)
            {
                if (entry.Cancellation.IsCancellationRequested || !pending.Remove(directory)) return;
            }
            try
            {
                if (beforeRecycle is not null) await beforeRecycle(directory).ConfigureAwait(false);
                recycle(directory);
            }
            finally { entry.Reservation.Dispose(); }
        }
        catch (OperationCanceledException) when (entry.Cancellation.IsCancellationRequested) { }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException)
        { Failed?.Invoke(this, error); }
        finally { entry.Cancellation.Dispose(); Changed?.Invoke(this, EventArgs.Empty); }
    }

    public void Dispose()
    {
        lock(gate)
        {
            if (disposed) return;
            disposed = true;
            foreach (var key in pending.Keys.ToArray()) Undo(key);
        }
    }
}

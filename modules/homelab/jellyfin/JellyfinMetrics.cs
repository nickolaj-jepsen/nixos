using System;
using System.IO;
using System.Linq;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Controller.Session;
using MediaBrowser.Model.Session;
using Prometheus;

// Collect at scrape time, without an API key or any user, device or title labels.
public sealed class JellyfinMetrics : BasePlugin
{
    public override string Name => "Playback Metrics";
    public override Guid Id => new("5051fae2-d949-43f7-baa6-46d50470bead");

    public JellyfinMetrics(ISessionManager sessions)
    {
        // Unlike BasePlugin<TConfiguration>, BasePlugin doesn't set Version.
        var assembly = GetType().Assembly;
        SetAttributes(assembly.Location, Path.GetDirectoryName(assembly.Location), assembly.GetName().Version);

        var streams = Metrics.CreateGauge("homelab_jellyfin_streams",
            "Current playback sessions by delivery method and state.", "method", "state");
        Metrics.DefaultRegistry.AddBeforeCollectCallback(() =>
        {
            var active = sessions.Sessions
                .Where(s => s.IsActive && s.NowPlayingItem != null)
                .Select(s => (s.PlayState.PlayMethod, s.PlayState.IsPaused))
                .ToArray();
            // Publish zeros as sessions end, including for previously unused methods.
            PlayMethod?[] methods = [PlayMethod.DirectPlay, PlayMethod.DirectStream, PlayMethod.Transcode, null];
            foreach (var method in methods)
            {
                var label = method?.ToString() ?? "Unknown";
                streams.WithLabels(label, "playing").Set(active.Count(s => s == (method, false)));
                streams.WithLabels(label, "paused").Set(active.Count(s => s == (method, true)));
            }
        });
    }
}

using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace MauiTechInterview;

/// <summary>One benchmark run. Model is a file name in AppDataDirectory or an absolute path.</summary>
public sealed record BenchRun(
    string Id, string Experiment, string Model, int Threads,
    string PromptLabel, string Prompt, int MaxTokens, int Repeat);

public sealed record BenchConfig(List<BenchRun> Runs);

public sealed class BenchResult
{
    public string Id { get; set; } = "";
    public string Experiment { get; set; } = "";
    public string Model { get; set; } = "";
    public int Threads { get; set; }
    public string PromptLabel { get; set; } = "";
    public int MaxTokens { get; set; }
    public int Repeat { get; set; }
    public DateTime StartedUtc { get; set; }

    public long? LoadMs { get; set; }
    public double? TtftMs { get; set; }
    public double? TokPerSec { get; set; }
    public int? Tokens { get; set; }
    public int? PromptTokens { get; set; }
    public long? WorkingSetDeltaMb { get; set; }
    public long? PssMb { get; set; }
    public double? BatteryTempC { get; set; }
    public string? Output { get; set; }
    public string? Error { get; set; }
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, PropertyNameCaseInsensitive = true)]
[JsonSerializable(typeof(BenchConfig))]
[JsonSerializable(typeof(BenchResult))]
internal partial class BenchJson : JsonSerializerContext;

/// <summary>
/// Runs benchmarks. Shared by the manual "Run benchmark" button and the auto-run mode used by scripts/bench.sh.
/// Auto-run contract (all files in FileSystem.AppDataDirectory):
///   bench_config.json   written by the script; read and deleted at startup
///   bench_results.jsonl one BenchResult per line, appended after every run
///   bench_done          written when all runs finished (contents: summary line)
/// </summary>
public static class BenchRunner
{
    static string Dir => FileSystem.AppDataDirectory;
    public static string ConfigPath => Path.Combine(Dir, "bench_config.json");
    public static string ResultsPath => Path.Combine(Dir, "bench_results.jsonl");
    public static string DonePath => Path.Combine(Dir, "bench_done");

    public static bool HasPendingConfig => File.Exists(ConfigPath);

    /// <summary>Blocking: call from a background thread.</summary>
    public static BenchResult Run(BenchRun run, Action<string>? onText = null)
    {
        var res = new BenchResult
        {
            Id = run.Id, Experiment = run.Experiment, Model = run.Model, Threads = run.Threads,
            PromptLabel = run.PromptLabel, MaxTokens = run.MaxTokens, Repeat = run.Repeat,
            StartedUtc = DateTime.UtcNow,
        };
        try
        {
            var proc = Process.GetCurrentProcess();
            long memBefore = proc.WorkingSet64;

            var loadSw = Stopwatch.StartNew();
            using var engine = new LlamaEngine();
            engine.Load(Path.Combine(Dir, run.Model), nCtx: 2048, nThreads: run.Threads);
            loadSw.Stop();

            var chat = $"<|im_start|>user\n{run.Prompt}<|im_end|>\n<|im_start|>assistant\n";
            var sw = Stopwatch.StartNew();
            double ttftMs = 0; int pieces = 0;
            var sb = new StringBuilder();

            foreach (var piece in engine.Generate(chat, run.MaxTokens))
            {
                if (pieces == 0) ttftMs = sw.Elapsed.TotalMilliseconds;
                pieces++;
                sb.Append(piece);
                onText?.Invoke(sb.ToString());
            }
            sw.Stop();
            proc.Refresh();

            var genSec = (sw.Elapsed.TotalMilliseconds - ttftMs) / 1000.0;
            res.LoadMs = loadSw.ElapsedMilliseconds;
            res.TtftMs = Math.Round(ttftMs, 1);
            res.Tokens = pieces;
            res.PromptTokens = engine.LastPromptTokens;
            res.TokPerSec = pieces > 1 && genSec > 0 ? Math.Round((pieces - 1) / genSec, 2) : null;
            res.WorkingSetDeltaMb = (proc.WorkingSet64 - memBefore) / 1_048_576;
            res.PssMb = ReadPssMb();                       // engine still loaded here
            res.Output = sb.ToString();
        }
        catch (Exception ex) { res.Error = ex.GetType().Name + ": " + ex.Message; }

        res.BatteryTempC = ReadBatteryTempC();
        return res;
    }

    /// <summary>Runs every entry of bench_config.json. Returns a summary line.</summary>
    public static async Task<string> AutoRunAsync(Action<string> progress, Action<string> onText)
    {
        string summary;
        try
        {
            var json = await File.ReadAllTextAsync(ConfigPath);
            File.Delete(ConfigPath);                       // never re-run the same config on a later launch
            var config = JsonSerializer.Deserialize(json, BenchJson.Default.BenchConfig)
                         ?? throw new InvalidDataException("Empty bench config");

            int ok = 0, n = config.Runs.Count;
            for (int i = 0; i < n; i++)
            {
                var r = config.Runs[i];
                var label = $"Auto-run {i + 1}/{n}: {r.Experiment} {r.PromptLabel} threads={r.Threads} {r.Model}";
                progress(label);
                Console.WriteLine("BENCH " + label);

                var result = await Task.Run(() => Run(r, onText));
                if (result.Error is null) ok++;
                var line = JsonSerializer.Serialize(result, BenchJson.Default.BenchResult);
                await File.AppendAllTextAsync(ResultsPath, line + "\n");
                Console.WriteLine($"BENCH done {r.Id}: ttft={result.TtftMs} tok/s={result.TokPerSec} err={result.Error}");
            }
            summary = $"ok {ok}/{n}";
        }
        catch (Exception ex) { summary = "error " + ex.GetType().Name + ": " + ex.Message; }

        await File.WriteAllTextAsync(DonePath, summary + "\n");
        Console.WriteLine("BENCH finished: " + summary);
        return summary;
    }

    static long? ReadPssMb()
    {
#if ANDROID
        try { return Android.OS.Debug.Pss / 1024; } catch { return null; }
#else
        return null;
#endif
    }

    static double? ReadBatteryTempC()
    {
#if ANDROID
        try
        {
            using var filter = new Android.Content.IntentFilter(Android.Content.Intent.ActionBatteryChanged);
            using var intent = Android.App.Application.Context.RegisterReceiver(null, filter);
            int t = intent?.GetIntExtra(Android.OS.BatteryManager.ExtraTemperature, int.MinValue) ?? int.MinValue;
            return t == int.MinValue ? null : t / 10.0;
        }
        catch { return null; }
#else
        return null;
#endif
    }
}

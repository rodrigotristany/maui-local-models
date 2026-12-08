using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace MauiTechInterview;

public partial class BenchViewModel : ObservableObject
{
    [ObservableProperty] public partial string ModelPath { get; set; }
    [ObservableProperty] public partial string Prompt { get; set; }
    [ObservableProperty] public partial string Output { get; set; }
    [ObservableProperty] public partial string Metrics { get; set; }
    [ObservableProperty] public partial bool IsBusy { get; set; }

    [RelayCommand]
    async Task RunAsync()
    {
        if (IsBusy) return;
        IsBusy = true; Output = ""; Metrics = "Loading model…";
        try
        {
            var run = new BenchRun("manual", "manual", ModelPath, Threads: 4,
                PromptLabel: "custom", Prompt, MaxTokens: 128, Repeat: 1);
            // native work OFF the UI thread; each text update is marshalled back to it
            var r = await Task.Run(() => BenchRunner.Run(run, SetOutputOnMainThread));
            Metrics = r.Error is not null
                ? "Error: " + r.Error
                : $"Load:   {r.LoadMs} ms\n" +
                  $"TTFT:   {r.TtftMs:F0} ms ({r.PromptTokens} prompt tokens)\n" +
                  $"Speed:  {r.TokPerSec:F1} tok/s ({r.Tokens} tokens)\n" +
                  $"Memory: +{r.WorkingSetDeltaMb} MB working set" + (r.PssMb is { } pss ? $", PSS {pss} MB" : "");
        }
        finally { IsBusy = false; }
    }

    /// <summary>Called once at startup. Runs scripts/bench.sh's config if one was pushed.</summary>
    public async Task AutoRunIfConfiguredAsync()
    {
        if (IsBusy || !BenchRunner.HasPendingConfig) return;
        IsBusy = true;
        DeviceDisplay.Current.KeepScreenOn = true;      // long experiments (E5) must not be interrupted by sleep
        try
        {
            var summary = await BenchRunner.AutoRunAsync(
                progress: p => MainThread.BeginInvokeOnMainThread(() => { Metrics = p; Output = ""; }),
                onText: SetOutputOnMainThread);
            Metrics = "Auto-run finished: " + summary;
        }
        finally
        {
            DeviceDisplay.Current.KeepScreenOn = false;
            IsBusy = false;
        }
    }

    void SetOutputOnMainThread(string text) => MainThread.BeginInvokeOnMainThread(() => Output = text);

    public BenchViewModel()
    {
        ModelPath = Path.Combine(FileSystem.AppDataDirectory, "qwen2.5-0.5b-instruct-q4_k_m.gguf");
        Prompt = "Summarize in one sentence: The pump at site 4 leaked twice this week. " +
                 "The technician replaced the seal and pressure is normal now.";
        Output = "";
        Metrics = "";
    }
}

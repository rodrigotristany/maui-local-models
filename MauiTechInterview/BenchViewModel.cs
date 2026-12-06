using System.Diagnostics;
using System.Text;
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
        IsBusy = true; Output = ""; Metrics = "Loading model…";
        try
        {
            var m = await Task.Run(() =>                       // native work OFF the UI thread
            {
                var proc = Process.GetCurrentProcess();
                long memBefore = proc.WorkingSet64;

                var loadSw = Stopwatch.StartNew();
                using var engine = new LlamaEngine();
                engine.Load(ModelPath, nCtx: 2048, nThreads: 4);
                loadSw.Stop();

                var chat = $"<|im_start|>user\n{Prompt}<|im_end|>\n<|im_start|>assistant\n";
                var sw = Stopwatch.StartNew();
                double ttftMs = 0; int pieces = 0;
                var sb = new StringBuilder();

                foreach (var piece in engine.Generate(chat, maxTokens: 128))
                {
                    if (pieces == 0) ttftMs = sw.Elapsed.TotalMilliseconds;
                    pieces++;
                    sb.Append(piece);
                    var text = sb.ToString();
                    MainThread.BeginInvokeOnMainThread(() => Output = text);
                }
                sw.Stop();
                proc.Refresh();

                var genSec = (sw.Elapsed.TotalMilliseconds - ttftMs) / 1000.0;
                return $"Load:   {loadSw.ElapsedMilliseconds} ms\n" +
                       $"TTFT:   {ttftMs:F0} ms\n" +
                       $"Speed:  {(pieces - 1) / genSec:F1} tok/s ({pieces} tokens)\n" +
                       $"Memory: +{(proc.WorkingSet64 - memBefore) / 1_048_576} MB";
            });
            Metrics = m;
        }
        catch (Exception ex) { Metrics = "Error: " + ex.Message; }
        finally { IsBusy = false; }
    }

    public BenchViewModel()
    {
        ModelPath = Path.Combine(FileSystem.AppDataDirectory, "qwen2.5-0.5b-instruct-q4_k_m.gguf");
        Prompt = "Summarize in one sentence: The pump at site 4 leaked twice this week. " +
                 "The technician replaced the seal and pressure is normal now.";
        Output = "";
        Metrics = "";
    }
}
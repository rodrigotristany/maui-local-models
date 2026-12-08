namespace MauiTechInterview;

public partial class MainPage : ContentPage
{
    bool _autoRunChecked;

    public MainPage()
    {
        InitializeComponent();
        BindingContext = new BenchViewModel();
    }

    protected override async void OnAppearing()
    {
        base.OnAppearing();
        if (_autoRunChecked) return;
        _autoRunChecked = true;
        try { await ((BenchViewModel)BindingContext).AutoRunIfConfiguredAsync(); }
        catch (Exception ex) { Console.WriteLine("BENCH auto-run crashed: " + ex); }
    }
}

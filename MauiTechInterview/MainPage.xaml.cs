namespace MauiTechInterview;

public partial class MainPage : ContentPage
{
    public MainPage()
    {
        InitializeComponent();
        BindingContext = new BenchViewModel();
    }
}
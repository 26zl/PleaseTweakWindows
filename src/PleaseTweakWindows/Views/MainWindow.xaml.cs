using System.ComponentModel;
using System.Windows;
using System.Windows.Input;
using PleaseTweakWindows.ViewModels;

namespace PleaseTweakWindows.Views;

public partial class MainWindow : Window
{
    public MainWindow()
    {
        InitializeComponent();
    }

    private void OnMinimizeClick(object sender, RoutedEventArgs e)
    {
        WindowState = WindowState.Minimized;
    }

    private void OnMaximizeClick(object sender, RoutedEventArgs e)
    {
        WindowState = WindowState == WindowState.Maximized
            ? WindowState.Normal
            : WindowState.Maximized;
    }

    private async void OnCloseClick(object sender, RoutedEventArgs e)
    {
        if (DataContext is MainWindowViewModel vm)
        {
            await vm.HandleCloseCommand.ExecuteAsync(null);
        }
        else
        {
            Close();
        }
    }

    protected override async void OnClosing(CancelEventArgs e)
    {
        if (DataContext is MainWindowViewModel vm)
        {
            // Route closing through the view model while operations are active.
            var executor = App.Services?.GetService(typeof(Services.IScriptExecutor)) as Services.IScriptExecutor;
            if (!vm.CloseConfirmed && (vm.IsScriptsRunning || executor?.HasActiveOperations == true))
            {
                e.Cancel = true;
                await vm.HandleCloseCommand.ExecuteAsync(null);
                return;
            }
        }
        base.OnClosing(e);
    }
}

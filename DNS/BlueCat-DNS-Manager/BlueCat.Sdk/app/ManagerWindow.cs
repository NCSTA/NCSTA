using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using BlueCat.Sdk;

namespace BlueCat.ReadOnly;

internal static class ManagerWindow
{
    public static Window Create(bool mock)
    {
        var window = (Window)Application.LoadComponent(new Uri("/BlueCat.ReadOnly;component/ManagerLayout.xaml", UriKind.Relative));
        var model = new BrowserModel(mock);
        T Control<T>(string name) where T : FrameworkElement => (T)window.FindName(name);
        var config = Control<ComboBox>("cboConfig");
        var view = Control<ComboBox>("cboView");
        var zone = Control<ComboBox>("cboZone");
        var server = Control<TextBox>("txtServer");
        var status = Control<TextBlock>("statusText");
        var connect = Control<Button>("btnConnect");
        var records = Control<DataGrid>("dgRecords");
        var deployments = Control<DataGrid>("dgDeployments");
        var detail = Control<TextBox>("txtDeployResult");
        var id = Control<TextBox>("txtCheckDeployId");
        bool connected = false;
        bool busy = false;
        foreach (var picker in new[] { config, view, zone })
        {
            picker.DisplayMemberPath = nameof(Resource.Name);
            picker.IsEditable = false;
        }
        if (mock)
        {
            window.Title += " — Mock BAM";
            server.Text = "https://bam.example.test";
            server.IsReadOnly = true;
            id.Text = "42";
        }
        var tabs = Control<TabControl>("mainTabs");
        foreach (var tab in tabs.Items.OfType<TabItem>().Where(t => (string)t.Header is "Delete Record" or "Logs"))
            tab.IsEnabled = false;
        foreach (string name in new[] { "btnNewRecord", "btnRecordHelp", "btnCreateRecord", "btnModifyRecord",
            "btnSelectiveDeploy", "btnQuickDeploy", "chkDeployNow", "chkReverse", "cboRecordType",
            "txtTTL", "txtRecordName", "txtRecordValue", "txtComment", "txtDeployEntityId" })
            Control<FrameworkElement>(name).IsEnabled = false;

        async Task RunAsync(Func<Task> action)
        {
            if (busy) return;
            busy = true;
            ((UIElement)window.Content).IsEnabled = false;
            status.Text = "Working…";
            try
            {
                await action();
                status.Text = connected ? "Connected · Read only" : "Disconnected";
            }
            catch (Exception error) { status.Text = error.Message; }
            finally
            {
                ((UIElement)window.Content).IsEnabled = true;
                busy = false;
            }
        }

        void SelectFirst(ComboBox picker, IReadOnlyList<Resource> items)
        {
            picker.ItemsSource = items;
            picker.SelectedIndex = items.Count > 0 ? 0 : -1;
        }

        async Task LoadZonesAsync()
        {
            records.ItemsSource = null;
            zone.ItemsSource = null;
            if (view.SelectedItem is not Resource selected) return;
            var all = new List<Resource>();
            var seen = new HashSet<long>();
            var pending = new Queue<Resource>(await model.ZonesAsync(selected.Id));
            while (pending.TryDequeue(out var item))
            {
                if (!seen.Add(item.Id)) continue;
                all.Add(item with { Name = item.AbsoluteName ?? item.Name });
                foreach (var child in await model.SubzonesAsync(item.Id)) pending.Enqueue(child);
            }
            SelectFirst(zone, all);
        }

        async Task LoadViewsAsync()
        {
            view.ItemsSource = null;
            if (config.SelectedItem is Resource selected)
                SelectFirst(view, await model.ViewsAsync(selected.Id));
            await LoadZonesAsync();
        }

        connect.Click += async (_, _) =>
        {
            var credentials = !mock && !connected ? Prompt(window) : ("", "");
            if (credentials is not { } login) return;
            await RunAsync(async () =>
            {
                if (connected)
                {
                    try { await model.DisconnectAsync(); }
                    finally
                    {
                        connected = false;
                        connect.Content = "Connect";
                        config.ItemsSource = view.ItemsSource = zone.ItemsSource = records.ItemsSource = deployments.ItemsSource = null;
                        detail.Clear();
                    }
                    return;
                }
                SelectFirst(config, await model.ConnectAsync(server.Text.Trim(), login.Item1, login.Item2));
                connected = true;
                connect.Content = "Disconnect";
                Control<StackPanel>("pnlConfig").Visibility = Control<StackPanel>("pnlView").Visibility = Visibility.Visible;
                await LoadViewsAsync();
            });
        };
        config.SelectionChanged += async (_, _) => await RunAsync(LoadViewsAsync);
        view.SelectionChanged += async (_, _) => await RunAsync(LoadZonesAsync);
        zone.SelectionChanged += (_, _) => records.ItemsSource = null;
        Control<Button>("btnSearchRecords").Click += async (_, _) => await RunAsync(async () =>
        {
            if (zone.SelectedItem is not Resource selected) throw new InvalidOperationException("Select a zone.");
            var search = Control<TextBox>("txtSearchRecords").Text.Trim();
            records.ItemsSource = (await model.RecordsAsync(selected.Id))
                .Where(r => (r.AbsoluteName ?? r.Name ?? "").Contains(search, StringComparison.OrdinalIgnoreCase))
                .Select(r => new { id = r.Id, type = r.Type, absoluteName = r.AbsoluteName ?? r.Name,
                    rdata = r.AdditionalData is { } fields && fields.TryGetValue("rdata", out var data) ? data.ToString() : "",
                    ttl = r.Ttl }).ToList();
        });
        Control<Button>("btnCheckDeploy").Click += async (_, _) => await RunAsync(async () =>
        {
            deployments.ItemsSource = null;
            detail.Clear();
            if (!long.TryParse(id.Text, out var key) || key <= 0) throw new ArgumentException("Enter a positive deployment ID.");
            var result = await model.DeploymentAsync(key);
            string Value(string name) => result.TryGetProperty(name, out var field) ? field.ToString() : "";
            deployments.ItemsSource = new[] { new { id = key, time = Value("completionDateTime"),
                category = Value("type"), name = result.TryGetProperty("serverScope", out var scope) ? NestedName(scope) : "",
                action = $"{Value("method")} {Value("service")}".Trim(), state = Value("state"), status = Value("status"),
                deployedBy = result.TryGetProperty("user", out var user) ? NestedName(user) : "", message = Value("message") } };
            detail.Text = JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true });
        });
        window.Closed += (_, _) => model.Dispose();
        return window;
    }

    private static string NestedName(JsonElement item) =>
        item.ValueKind == JsonValueKind.Object && item.TryGetProperty("name", out var name) ? name.ToString() : "";

    private static (string, string)? Prompt(Window owner)
    {
        var panel = new StackPanel { Margin = new Thickness(16) };
        var username = new TextBox();
        var password = new PasswordBox();
        var dialog = new Window { Owner = owner, Title = "BlueCat credentials", Width = 360,
            SizeToContent = SizeToContent.Height, WindowStartupLocation = WindowStartupLocation.CenterOwner, Content = panel };
        panel.Children.Add(new TextBlock { Text = "Username" });
        panel.Children.Add(username);
        panel.Children.Add(new TextBlock { Text = "Password" });
        panel.Children.Add(password);
        var submit = new Button { Content = "Connect", IsDefault = true, Margin = new Thickness(0, 12, 0, 0) };
        submit.Click += (_, _) => dialog.DialogResult = true;
        panel.Children.Add(submit);
        return dialog.ShowDialog() == true ? (username.Text, password.Password) : null;
    }
}
